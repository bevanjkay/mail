"""How a server turns a shared calendar read-only. rights.py stalwart|cyrus"""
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


OWN = next(c["id"] for c in jmap(0, "Calendar/get", ids=None)["list"])
PEOPLE = [s["primaryAccounts"].get("urn:ietf:params:jmap:principals") for s in SESSIONS]
who = json.loads(http(0, "POST", SESSIONS[0]["apiUrl"], json.dumps({"using": USING, "methodCalls": [["Principal/get", {"accountId": PEOPLE[0], "ids": None}, "0"]]}), Content_Type="application/json")[1])["methodResponses"][0][1]
print("people:", json.dumps([[p.get("id"), p.get("name"), p.get("email")] for p in who.get("list", [])]))
other = next(p["id"] for p in who["list"] if (p.get("name") or "").split("@")[0] in ("bob", "user2") or p["id"] == "user2")
ALL = ["mayReadFreeBusy", "mayReadItems", "mayWriteAll", "mayWriteOwn", "mayUpdatePrivate", "mayRSVP"]
event = {"@type": "Event", "version": "2.0", "uid": "shared@probe.test", "calendarIds": {OWN: True}, "title": "Shared", "start": "2027-04-01T10:00:00", "timeZone": "Europe/Madrid", "duration": "PT1H", "recurrenceRule": {"@type": "RecurrenceRule", "frequency": "weekly", "count": 3}}
print("event:", json.dumps(jmap(0, "CalendarEvent/set", create={"n": event}, sendSchedulingMessages=False))[:300])


def as_other(method, **arguments):
    status, text = http(1, "POST", SESSIONS[1]["apiUrl"], json.dumps({"using": USING, "methodCalls": [[method, {"accountId": ACCOUNT[0], **arguments}, "0"]]}), Content_Type="application/json")
    return json.loads(text)["methodResponses"][0][1] if status == 200 else {"status": status, "text": text[:300]}


for label, rights in (("may write", {r: True for r in ALL}), ("read only", {r: r in ("mayReadFreeBusy", "mayReadItems") for r in ALL})):
    print("==", label)
    answer = jmap(0, "Calendar/set", update={OWN: {"shareWith": {other: rights}}})
    print("   share:", json.dumps(answer.get("notUpdated") or "taken")[:300])
    SESSIONS[1] = json.loads(http(1, "GET", "/jmap/session" if KIND == "stalwart" else "/jmap")[1])
    for c in as_other("Calendar/get", ids=None).get("list", []):
        print("   myRights:", json.dumps(c.get("myRights")))
    seen = as_other("CalendarEvent/get", ids=None).get("list", [])
    for one in seen:
        patch = {"recurrenceOverrides": {"2027-04-08T10:00:00": {"title": label}}}
        done = as_other("CalendarEvent/set", update={one["id"]: patch}, sendSchedulingMessages=False)
        print("   a date changed:", json.dumps(done.get("notUpdated") or done.get("updated") or done)[:400])
