"""What a server makes of formatted descriptions. probe.py stalwart|cyrus"""
import base64, json, re, sys, time, urllib.error, urllib.request

URL = "http://127.0.0.1:8080"
KIND = sys.argv[1]
USERS = {
    "stalwart": [("alice@contacts.test", "alice-test-secret"), ("bob@contacts.test", "bob-test-secret")],
    "cyrus": [("user1", "password"), ("user2", "password")],
}[KIND]
MAIL = {"stalwart": [u for u, _ in USERS], "cyrus": ["user1@example.com", "user2@example.com"]}[KIND]
USING = ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:calendars", "urn:ietf:params:jmap:principals"]


class Keep(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return urllib.request.Request(newurl, data=req.data, headers=dict(req.header_items()), method=req.get_method())


opener = urllib.request.build_opener(Keep)


def http(user, method, path, body=None, **headers):
    auth = base64.b64encode(":".join(USERS[user]).encode()).decode()
    request = urllib.request.Request(
        path if path.startswith("http") else URL + path,
        data=body.encode() if body else None, method=method,
        headers={"Authorization": f"Basic {auth}", **{k.replace("_", "-"): v for k, v in headers.items()}},
    )
    try:
        with opener.open(request, timeout=20) as answer:
            return answer.status, answer.read().decode()
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode()


SESSIONS = [json.loads(http(u, "GET", "/jmap/session" if KIND == "stalwart" else "/jmap")[1]) for u in (0, 1)]
ACCOUNT = [s["primaryAccounts"]["urn:ietf:params:jmap:calendars"] for s in SESSIONS]


def jmap(user, method, **arguments):
    status, text = http(
        user, "POST", SESSIONS[user]["apiUrl"],
        json.dumps({"using": USING, "methodCalls": [[method, {"accountId": ACCOUNT[user], **arguments}, "0"]]}),
        Content_Type="application/json",
    )
    return json.loads(text)["methodResponses"][0][1] if status == 200 else {"status": status, "text": text[:500]}


CALENDAR = [next(c["id"] for c in jmap(u, "Calendar/get", ids=None)["list"]) for u in (0, 1)]


def props(path, user, depth, prop, ns="DAV:"):
    body = f'<?xml version="1.0"?><propfind xmlns="DAV:"><prop><x:{prop} xmlns:x="{ns}"/></prop></propfind>'
    return http(user, "PROPFIND", path, body, Depth=str(depth), Content_Type="application/xml")[1]


def hrefs(text):
    return re.findall(r"<(?:\w+:)?href[^>]*>([^<]+)</", text)


def dav_copies(user):
    principal = hrefs(props("/.well-known/caldav", user, 0, "current-user-principal"))[-1]
    home = hrefs(props(principal, user, 0, "calendar-home-set", "urn:ietf:params:xml:ns:caldav"))[-1]
    copies, todo = {}, [h for h in hrefs(props(home, user, 1, "resourcetype")) if h.rstrip("/") != home.rstrip("/")]
    for collection in todo:
        for item in hrefs(props(collection, user, 1, "getetag")):
            if item.rstrip("/") != collection.rstrip("/"):
                copies[item] = http(user, "GET", item)[1]
    return copies


def dav(user, uid):
    for path, text in dav_copies(user).items():
        flat = re.sub(r"\r?\n[ \t]", "", text)
        if uid in flat:
            lines = [l for l in flat.splitlines() if re.match(r"(BEGIN:V(EVENT|CAL)|METHOD|RECURRENCE-ID|[A-Z-]*DESC|JSPROP|SUMMARY)", l)]
            print(f"   CalDAV user{user} {path.split('/')[-2]}:", *lines, sep="\n      ")


def event(uid, **more):
    return {
        "@type": "Event", "version": "2.0", "uid": uid, "calendarIds": {CALENDAR[0]: True}, "title": uid,
        "start": "2027-04-01T10:00:00", "timeZone": "Europe/Madrid", "duration": "PT1H", **more,
    }


def create(label, tell=False, **more):
    uid = label.replace(" ", "-") + "@probe.test"
    print(f"\n== {label}")
    answer = jmap(0, "CalendarEvent/set", create={"n": event(uid, **more)}, sendSchedulingMessages=tell)
    made = (answer.get("created") or {}).get("n")
    if not made:
        print("   refused:", json.dumps(answer.get("notCreated") or answer)[:600])
        return None, uid
    show(0, made["id"])
    return made["id"], uid


def show(user, id):
    got = jmap(user, "CalendarEvent/get", ids=[id])["list"][0]
    keep = ("description", "descriptionContentType", "recurrenceOverrides", "iCalendar")
    print(f"   JMAP user{user}:", json.dumps({k: got.get(k) for k in keep if k in got}))


def update(id, label, patch):
    answer = jmap(0, "CalendarEvent/set", update={id: patch}, sendSchedulingMessages=False)
    print(f"-- {label}:", json.dumps(answer.get("notUpdated") or "taken")[:400])
    show(0, id)


HTML = {"description": "<div>Bring the <b>numbers</b></div>", "descriptionContentType": "text/html"}
id, uid = create("plain", description="Bring the numbers")
if id:
    dav(0, uid)
    update(id, "formatted now", HTML)
    dav(0, uid)
    update(id, "plain again", {"description": "Bring the numbers", "descriptionContentType": None})
    dav(0, uid)

create("not cleaned by the server", description='<b>a</b><img src="https://example.com/x.png"><u onclick="x()">b</u>', descriptionContentType="text/html")

weekly = {"recurrenceRule": {"@type": "RecurrenceRule", "frequency": "weekly", "count": 3}}
id, uid = create("series formatted with a plain date", **HTML, **weekly, recurrenceOverrides={"2027-04-08T10:00:00": {"description": "Own text", "descriptionContentType": None}})
dav(0, uid)
id, uid = create("series plain with a formatted date", description="Series", **weekly, recurrenceOverrides={"2027-04-08T10:00:00": HTML})
dav(0, uid)

id, uid = create("with a plain copy beside it", **HTML, iCalendar={"@type": "ICalComponent", "name": "vevent", "properties": [["description", {"derived": "TRUE"}, "text", "Bring the numbers"]]})
dav(0, uid)

people = {
    "a": {"@type": "Participant", "calendarAddress": "mailto:" + MAIL[0], "roles": {"owner": True, "attendee": True}, "participationStatus": "accepted"},
    "b": {"@type": "Participant", "calendarAddress": "mailto:" + MAIL[1], "roles": {"attendee": True}, "participationStatus": "needs-action", "expectReply": True},
}
id, uid = create("invitation", tell=True, **HTML, organizerCalendarAddress="mailto:" + MAIL[0], participants=people)
time.sleep(4)
dav(0, uid)
dav(1, uid)
for one in jmap(1, "CalendarEvent/get", ids=None).get("list", []):
    if one.get("uid") == uid:
        show(1, one["id"])
