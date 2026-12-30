//! Where a new account's JMAP server is, from its email address: the entry
//! in the provider's configuration file, then the domain's `_jmap._tcp` SRV
//! record, then the domain's own well-known address (RFC 8620 section 2.2).
//! After those the mail server the file names is asked, since many files
//! leave JMAP out and a domain's website is often on another server.
//!
//! They are looked up beside the file, so the other servers never wait for
//! this one, and an address the domain vouches for counts only once a JMAP
//! server has answered there. A server that could be anyone's isn't
//! contacted before the person confirms it, as for calendars and contacts
//! (RFC 6764 section 8), and is checked then. No question carries the email
//! address or a password.

use std::{future::Future, time::Duration};

use futures::{FutureExt, StreamExt, stream::FuturesOrdered};
use reqwest::{StatusCode, header};
use url::Url;

use super::dav::{DavSource, MAX_REDIRECTS, PROBE_TIMEOUT, Pending, in_domain, registrable};
use super::{Discovery, Source, split_address};
use crate::jmap::client::normalize_base_url;
use crate::net::dns;

/// How long one place may take to answer, with all its redirects.
const PLACE_TIMEOUT: Duration = Duration::from_secs(10);
/// How many of the servers a domain's records name are tried.
const MAX_SERVERS: usize = 3;
/// More than a Session lists for hundreds of shared accounts.
const MAX_SESSION_BYTES: usize = 1024 * 1024;

/// The JMAP server found for an address.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct JmapDiscovery {
    /// The address to connect to, on the host that takes the password.
    pub url: String,
    /// The sign-in name, when a configuration file gives one.
    pub username: Option<String>,
    pub source: DavSource,
    /// False when the address could have been altered on the way and points
    /// to a server the domain's certificates don't vouch for, so the person
    /// confirms it before connecting.
    pub trusted: bool,
    /// The registrable domain of the server, when it's outside the
    /// address's domain: the mail host for `Config(Source::MailHost)`, or
    /// the SRV record's target.
    pub host: Option<String>,
    /// Whether a JMAP server answered at `url`. One that isn't trusted is
    /// asked by [`check_jmap`] once the person has confirmed it.
    pub checked: bool,
    /// The addresses [`check_jmap`] asks for this server, in order.
    pub bases: Vec<Url>,
}

/// What an address answers to somebody who hasn't signed in.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Answer {
    /// It asks to sign in, or gives a Session.
    Jmap,
    /// A redirect to this `Location`.
    Moved(String),
    /// Anything else, such as a website's page.
    Other,
}

/// The questions this lookup asks, apart for tests.
pub(crate) struct Questions<'a> {
    /// The servers a domain's SRV records name, in the order to try them.
    pub services: Box<dyn Fn(String) -> Pending<'a, Vec<dns::Service>> + Send + Sync + 'a>,
    /// What an HTTPS address answers, or `None` when nothing does.
    pub ask: Box<dyn Fn(Url) -> Pending<'a, Answer> + Send + Sync + 'a>,
}

/// Looks up the servers for `address`. The mail servers go to `servers` as
/// soon as they are known, and the JMAP server is returned.
pub async fn discover_account(
    address: &str,
    servers: impl FnOnce(Option<&Discovery>) + Send,
) -> Option<JmapDiscovery> {
    let config = async {
        let found = super::discover(address).await;
        servers(found.as_ref());
        found
    };
    discover_jmap_with(address, config, &questions()).await
}

fn questions() -> Questions<'static> {
    let client = super::dav::probe_client().ok();
    Questions {
        services: Box::new(|domain| {
            Box::pin(async move {
                if !super::dns_allowed(&domain) {
                    return None;
                }
                dns::services_in_order("_jmap._tcp", &domain).await
            })
        }),
        ask: Box::new(move |url| {
            let client = client.clone();
            Box::pin(async move { ask(&client?, url).await })
        }),
    }
}

/// The first place in order at which a JMAP server answers. All that can name
/// one are asked at once, and a result counts once every place above it has
/// failed. The mail server is asked after them.
pub(crate) async fn discover_jmap_with(
    address: &str,
    config: impl Future<Output = Option<Discovery>> + Send,
    questions: &Questions<'_>,
) -> Option<JmapDiscovery> {
    let Some((_, domain)) = split_address(address) else {
        config.await;
        return None;
    };
    let config = config.shared();
    let file = config.clone();
    let mut places = FuturesOrdered::new();
    places.push_back(async move { from_config(&file.await?, questions).await }.boxed());
    places.push_back(from_dns(&domain, questions).boxed());
    places.push_back(from_website(&domain, questions).boxed());
    while let Some(found) = places.next().await {
        if found.is_some() {
            return found;
        }
    }
    from_mail_server(&config.await?, &domain, questions).await
}

/// Asks the server the person confirmed whether it is a JMAP server. What
/// comes back names the host that takes the password, which can be another
/// one after a redirect. The person confirms that one too when its
/// registrable domain differs.
pub async fn check_jmap(found: &JmapDiscovery) -> Option<JmapDiscovery> {
    check_jmap_with(found, &questions()).await
}

pub(crate) async fn check_jmap_with(
    found: &JmapDiscovery,
    questions: &Questions<'_>,
) -> Option<JmapDiscovery> {
    let url = first_answering(&found.bases, questions).await?;
    Some(JmapDiscovery {
        host: server_domain(&url),
        url,
        checked: true,
        ..found.clone()
    })
}

/// The server of another domain to which the domain's own address led while
/// connecting ([`crate::error::CoreError::JmapElsewhere`]). It has answered,
/// and the person confirms it.
pub fn jmap_elsewhere(url: &str) -> JmapDiscovery {
    JmapDiscovery {
        url: url.to_owned(),
        username: None,
        source: DavSource::WellKnown,
        trusted: false,
        host: server_domain(url),
        checked: true,
        bases: Vec::new(),
    }
}

/// The registrable domain of the server at `url`.
fn server_domain(url: &str) -> Option<String> {
    Url::parse(url).ok()?.host_str().map(registrable)
}

/// Whether both addresses are on servers of one registrable domain.
pub fn same_server_domain(one: &str, other: &str) -> bool {
    server_domain(one).is_some_and(|domain| Some(domain) == server_domain(other))
}

/// A server at `bases`, asked now if it's trusted.
async fn server(
    bases: Vec<Url>,
    source: DavSource,
    trusted: bool,
    questions: &Questions<'_>,
) -> Option<JmapDiscovery> {
    let url = if trusted {
        first_answering(&bases, questions).await?
    } else {
        shown(bases.first()?)
    };
    Some(JmapDiscovery {
        url,
        username: None,
        source,
        trusted,
        host: None,
        checked: trusted,
        bases,
    })
}

async fn from_config(discovery: &Discovery, questions: &Questions<'_>) -> Option<JmapDiscovery> {
    let entry = discovery.jmap.as_ref()?;
    let source = DavSource::Config(discovery.source);
    let bases = entry_bases(&entry.url)?;
    Some(JmapDiscovery {
        username: entry.username.clone(),
        host: discovery.mail_host.clone(),
        ..server(bases, source, discovery.trusted, questions).await?
    })
}

/// The first server in the records' order that answers, or that has to be
/// confirmed before it is asked.
async fn from_dns(domain: &str, questions: &Questions<'_>) -> Option<JmapDiscovery> {
    let services = (questions.services)(domain.to_owned()).await?;
    for service in services.into_iter().take(MAX_SERVERS) {
        let Ok(base) = Url::parse(&format!("https://{}:{}", service.target, service.port)) else {
            continue;
        };
        // A server in the queried domain proves itself with that domain's
        // certificate. One elsewhere could be anyone's.
        let inside = in_domain(&service.target, domain);
        if let Some(found) = server(vec![base], DavSource::Dns, inside, questions).await {
            return Some(JmapDiscovery {
                host: (!inside).then(|| registrable(&service.target)),
                ..found
            });
        }
    }
    None
}

async fn from_website(domain: &str, questions: &Questions<'_>) -> Option<JmapDiscovery> {
    let base = Url::parse(&format!("https://{domain}")).ok()?;
    server(vec![base], DavSource::WellKnown, true, questions).await
}

/// The file's mail server, when JMAP answers there too. Nothing says that it
/// has JMAP, so it is asked only where its address needs no confirming, and
/// never shown unasked.
async fn from_mail_server(
    discovery: &Discovery,
    domain: &str,
    questions: &Questions<'_>,
) -> Option<JmapDiscovery> {
    let mail = discovery.imap.as_ref().or(discovery.pop3.as_ref())?;
    // A server in the domain proves itself with that domain's certificate,
    // also when the file could have been altered on the way.
    let own = discovery.source == Source::Provider && in_domain(&mail.host, domain);
    if mail.host == domain || !(discovery.trusted || own) {
        return None;
    }
    let base = Url::parse(&format!("https://{}", mail.host)).ok()?;
    let source = DavSource::Config(discovery.source);
    Some(JmapDiscovery {
        username: mail.username.clone(),
        ..server(vec![base], source, true, questions).await?
    })
}

/// The addresses to connect to that a file's entry can mean. It names the
/// well-known address or the Session itself, which the server's own
/// well-known address leads to.
fn entry_bases(entry: &str) -> Option<Vec<Url>> {
    let named = Url::parse(entry).ok()?;
    let base = Url::parse(&normalize_base_url(entry, "").ok()?).ok()?;
    if base.path().trim_end_matches('/') != named.path().trim_end_matches('/') {
        return Some(vec![base]);
    }
    let mut bases = vec![origin(&base), base];
    bases.dedup();
    Some(bases)
}

/// The address to connect to for the first of `bases` at which a JMAP server
/// answers.
async fn first_answering(bases: &[Url], questions: &Questions<'_>) -> Option<String> {
    let asked = async {
        for base in bases {
            if let Some(url) = answering(base, questions).await {
                return Some(shown(&url));
            }
        }
        None
    };
    tokio::time::timeout(PLACE_TIMEOUT, asked).await.ok()?
}

/// The address as the form shows it.
fn shown(url: &Url) -> String {
    url.as_str().trim_end_matches('/').to_owned()
}

/// Where connecting to `base` signs in, when a JMAP server answers there.
/// As when connecting, another host counts only if its own well-known
/// address leads to the same Session.
async fn answering(base: &Url, questions: &Questions<'_>) -> Option<Url> {
    let found = session(base, questions).await?;
    if found.origin() == base.origin() {
        return Some(base.clone());
    }
    let target = origin(&found);
    (session(&target, questions).await? == found).then_some(target)
}

/// The Session address the well-known address under `base` leads to.
async fn session(base: &Url, questions: &Questions<'_>) -> Option<Url> {
    let path = base.path().trim_end_matches('/');
    let mut current = base.join(&format!("{path}/.well-known/jmap")).ok()?;
    for _ in 0..=MAX_REDIRECTS {
        let location = match (questions.ask)(current.clone()).await? {
            Answer::Jmap => return Some(current),
            Answer::Moved(location) => location,
            Answer::Other => return None,
        };
        current = current.join(&location).ok()?;
        if current.scheme() != "https"
            || !current.username().is_empty()
            || current.password().is_some()
            || current.fragment().is_some()
        {
            return None;
        }
    }
    None
}

fn origin(url: &Url) -> Url {
    let mut origin = url.clone();
    origin.set_path("");
    origin.set_query(None);
    origin.set_fragment(None);
    origin
}

async fn ask(client: &reqwest::Client, url: Url) -> Option<Answer> {
    let response = client
        .get(url)
        .header(header::ACCEPT, "application/json")
        .timeout(PROBE_TIMEOUT)
        .send()
        .await
        .ok()?;
    let status = response.status();
    if status.is_redirection() {
        let location = response.headers().get(header::LOCATION)?;
        return Some(Answer::Moved(location.to_str().ok()?.to_owned()));
    }
    if status != StatusCode::OK {
        return Some(answered(status, &[]));
    }
    let mut body = Vec::new();
    let mut stream = response.bytes_stream();
    while let Some(chunk) = stream.next().await {
        body.extend_from_slice(&chunk.ok()?);
        if body.len() > MAX_SESSION_BYTES {
            return Some(Answer::Other);
        }
    }
    Some(answered(status, &body))
}

/// Whether an answer without a redirect is a JMAP server's. Many websites
/// answer every address with a page, so a 200 counts only with a Session
/// (RFC 8620 section 2).
pub(crate) fn answered(status: StatusCode, body: &[u8]) -> Answer {
    let session = || {
        serde_json::from_slice::<serde_json::Value>(body).is_ok_and(|session| {
            session["capabilities"]["urn:ietf:params:jmap:core"].is_object()
                && session["apiUrl"].is_string()
        })
    };
    if status == StatusCode::UNAUTHORIZED || (status == StatusCode::OK && session()) {
        Answer::Jmap
    } else {
        Answer::Other
    }
}
