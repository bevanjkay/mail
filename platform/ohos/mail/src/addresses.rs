//! Which addresses name a file that another app hands over.
//!
//! The system gives a file to an app as `file://<owner>/<path>`, where the
//! owner is the bundle name of the app that has the file, `docs` for the
//! Files app or `media` for the gallery. The path is percent-encoded.

/// The Files app's folders, as its addresses name them.
const FILES_ROOT: &[u8] = b"storage";

/// Whether `address` names a file that another app, Files or the gallery
/// hands over. `own_bundle` is the bundle name of this app.
pub(crate) fn names_a_handed_over_file(address: &str, own_bundle: &str) -> bool {
    let Some(rest) = address.strip_prefix("file://") else {
        return false;
    };
    let Some((owner, path)) = rest.split_once('/') else {
        return false;
    };
    if owner.is_empty()
        || !owner
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"._+-".contains(&byte))
    {
        return false;
    }
    // A second copy of an app has a number in front, as in `+clone-1+name`.
    let bundle = owner.rsplit('+').next().unwrap_or(owner);
    if own_bundle.is_empty()
        || matches!(bundle, "" | "." | "..")
        || bundle.eq_ignore_ascii_case(own_bundle)
    {
        return false;
    }
    let path = path.split(['?', '#']).next().unwrap_or(path);
    let Some(path) = decoded(path) else {
        return false;
    };
    if path.iter().any(u8::is_ascii_control) {
        return false;
    }
    let parts: Vec<&[u8]> = path
        .split(|byte| *byte == b'/')
        .filter(|part| !part.is_empty())
        .collect();
    if parts.is_empty() || parts.iter().any(|part| matches!(*part, b"." | b"..")) {
        return false;
    }
    // `storage/Users/<user>/appdata` holds the apps' own folders, which Files
    // doesn't offer.
    owner != "docs"
        || (parts[0] == FILES_ROOT
            && !parts
                .get(3)
                .is_some_and(|part| parts[1] == b"Users" && part.eq_ignore_ascii_case(b"appdata")))
}

/// `text` without its percent encoding, or `None` where that is broken.
fn decoded(text: &str) -> Option<Vec<u8>> {
    let mut bytes = text.bytes();
    let mut out = Vec::with_capacity(text.len());
    while let Some(byte) = bytes.next() {
        if byte == b'%' {
            let mut digit = || char::from(bytes.next()?).to_digit(16);
            let (high, low) = (digit()?, digit()?);
            out.push(u8::try_from(high * 16 + low).ok()?);
        } else {
            out.push(byte);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::names_a_handed_over_file;

    const OWN: &str = "com.flectar.mail";

    fn accepted(address: &str) -> bool {
        names_a_handed_over_file(address, OWN)
    }

    #[test]
    fn files_the_gallery_and_other_apps_hand_over_files() {
        for address in [
            "file://docs/storage/Users/currentUser/Documents/Report%20%231.pdf",
            "file://docs/storage/External/stick/r%C3%A9sum%C3%A9..old.pdf",
            "file://docs/storage/Users/currentUser/Download/a.pdf?networkid=1f2e",
            "file://media/Photo/12/IMG_1/IMG_1.jpg",
            "file://com.example.notes/data/storage/el2/base/haps/entry/files/a.txt",
            "file://+clone-1+com.example.notes/data/storage/el2/base/files/a.txt",
        ] {
            assert!(accepted(address), "{address}");
        }
    }

    #[test]
    fn a_path_or_another_scheme_is_no_address_of_a_file() {
        for address in [
            "",
            "/data/storage/el2/base/files/a.txt",
            "data/storage/el2/base/files/a.txt",
            "file:/data/storage/el2/base/files/a.txt",
            "file:///data/storage/el2/base/files/a.txt",
            "FILE://docs/storage/Users/currentUser/a.txt",
            "https://example.com/a.txt",
            "content://media/a.txt",
        ] {
            assert!(!accepted(address), "{address}");
        }
    }

    #[test]
    fn the_app_itself_is_not_another_app() {
        for address in [
            "file://com.flectar.mail/data/storage/el2/base/files/a.txt",
            "file://COM.flectar.mail/data/storage/el2/base/files/a.txt",
            "file://+clone-1+com.flectar.mail/data/storage/el2/base/files/a.txt",
            "file://docs/storage/Users/currentUser/appdata/el2/base/com.flectar.mail/a.txt",
        ] {
            assert!(!accepted(address), "{address}");
        }
        assert!(!names_a_handed_over_file("file://media/Photo/1/a.jpg", ""));
    }

    #[test]
    fn an_address_of_files_stays_in_its_folders() {
        for address in [
            "file://docs/data/storage/el2/base/files/a.txt",
            "file://docs/%64ata/storage/el2/base/files/a.txt",
            "file://docs/storage/../data/storage/el2/base/files/a.txt",
            "file://docs/storage/%2e%2E/data/a.txt",
            "file://docs/storage/Users%2F..%2F..%2Fdata/a.txt",
            "file://docs/",
            "file://docs",
            "file://docs?/storage/a.txt",
        ] {
            assert!(!accepted(address), "{address}");
        }
    }

    #[test]
    fn a_broken_address_names_nothing() {
        for address in [
            "file://com.example.notes/files/a%2",
            "file://com.example.notes/files/a%zz.txt",
            "file://com.example.notes/files/a%00.txt",
            "file://com.example.notes\\files/a.txt",
            "file://./files/a.txt",
            "file://../files/a.txt",
            "file://+clone-1+../files/a.txt",
            "file://user@com.example.notes/files/a.txt",
            "file://com.example.notes/files/%2E%2E/a.txt",
        ] {
            assert!(!accepted(address), "{address}");
        }
    }
}
