#!/usr/bin/env python3
"""Print the events of the configured calendars between two local dates as JSON.

Usage: gcal_events.py FIRST_DAY LAST_DAY   (both YYYY-MM-DD, inclusive)
       gcal_events.py login ACCOUNT        (one-time Google sign-in)
       gcal_events.py calendars ACCOUNT    (print config entries for every
                                            calendar on the account)

Calendars come from ~/.config/omarchy/calendars.json. An entry with "url" is
an iCal feed (Google's private "secret address"); an entry with "account" is
read through the Google Calendar API after `login`. "enabled": false hides an
entry without deleting it. Results are cached under
~/.cache/omarchy-calendar for refreshMinutes; a failed fetch falls back to
the cached copy.
"""

import hashlib
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from dateutil.rrule import rruleset, rrulestr

CONFIG = os.path.expanduser("~/.config/omarchy/calendars.json")
CACHE_DIR = os.path.expanduser("~/.cache/omarchy-calendar")
MAX_FEED_BYTES = 20 * 1024 * 1024
MAX_EVENTS = 3000
MAX_TEXT = 300
LOCAL = datetime.now().astimezone().tzinfo


def load_config():
    with open(CONFIG, encoding="utf-8") as f:
        data = json.load(f)
    calendars = []
    for i, cal in enumerate(data.get("calendars") or []):
        if cal.get("enabled") is False:
            continue
        url = str(cal.get("url") or "").strip()
        account = str(cal.get("account") or "").strip()
        if not url.startswith("https://") and not account:
            continue
        color = str(cal.get("color") or "")
        if not re.fullmatch(r"#[0-9a-fA-F]{6}", color):
            color = ""
        calendars.append({
            "name": str(cal.get("name") or f"Calendar {i + 1}")[:60],
            "color": color,
            "url": url,
            "account": account,
            "calendarId": str(cal.get("calendarId") or "primary"),
        })
    minutes = data.get("refreshMinutes", 15)
    minutes = minutes if isinstance(minutes, (int, float)) and minutes > 0 else 15
    return calendars, minutes


def fetch(url, max_age):
    os.makedirs(CACHE_DIR, mode=0o700, exist_ok=True)
    path = os.path.join(CACHE_DIR, hashlib.sha256(url.encode()).hexdigest() + ".ics")
    fresh = os.path.exists(path) and time.time() - os.path.getmtime(path) < max_age
    if not fresh:
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "omarchy-calendar/1.0"})
            with urllib.request.urlopen(req, timeout=15) as resp:
                body = resp.read(MAX_FEED_BYTES + 1)
            if len(body) <= MAX_FEED_BYTES and b"BEGIN:VCALENDAR" in body[:200]:
                tmp = path + ".tmp"
                fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                with os.fdopen(fd, "wb") as f:
                    f.write(body)
                os.replace(tmp, path)
        except Exception:
            pass  # keep whatever is cached
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def unfold(text):
    return re.sub(r"\r?\n[ \t]", "", text).splitlines()


def parse_line(line):
    head, _, value = line.partition(":")
    parts = head.split(";")
    params = {}
    for p in parts[1:]:
        k, _, v = p.partition("=")
        params[k.upper()] = v.strip('"')
    return parts[0].upper(), params, value


def unescape(value):
    return re.sub(r"\\([\\;,nN])", lambda m: "\n" if m.group(1) in "nN" else m.group(1), value)[:MAX_TEXT]


def parse_time(value, params):
    """Return (datetime, all_day). All-day values are naive midnight datetimes."""
    value = value.strip()
    if params.get("VALUE") == "DATE" or re.fullmatch(r"\d{8}", value):
        return datetime.strptime(value[:8], "%Y%m%d"), True
    dt = datetime.strptime(value[:15], "%Y%m%dT%H%M%S")
    if value.endswith("Z"):
        return dt.replace(tzinfo=timezone.utc), False
    tzid = params.get("TZID")
    try:
        return dt.replace(tzinfo=ZoneInfo(tzid) if tzid else LOCAL), False
    except Exception:
        return dt.replace(tzinfo=LOCAL), False


def parse_duration(value):
    m = re.fullmatch(r"([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?", value.strip())
    if not m:
        return None
    sign = -1 if m.group(1) == "-" else 1
    w, d, h, mi, s = (int(g or 0) for g in m.groups()[1:])
    return sign * timedelta(weeks=w, days=d, hours=h, minutes=mi, seconds=s)


def events_from(text):
    events, current = [], None
    for line in unfold(text):
        if line == "BEGIN:VEVENT":
            current = {"exdates": []}
        elif line == "END:VEVENT":
            if current is not None and "start" in current:
                events.append(current)
            current = None
        elif current is not None:
            name, params, value = parse_line(line)
            try:
                if name == "DTSTART":
                    current["start"], current["allDay"] = parse_time(value, params)
                elif name == "DTEND":
                    current["end"], _ = parse_time(value, params)
                elif name == "DURATION":
                    current["duration"] = parse_duration(value)
                elif name == "RRULE":
                    current["rrule"] = value
                elif name == "EXDATE":
                    current["exdates"] += [parse_time(v, params)[0] for v in value.split(",") if v]
                elif name == "RECURRENCE-ID":
                    current["recurrenceId"], _ = parse_time(value, params)
                elif name in ("SUMMARY", "LOCATION", "UID", "STATUS"):
                    current[name.lower()] = unescape(value)
            except ValueError:
                pass
    return events


def instance_key(uid, dt):
    if dt.tzinfo is not None:
        return uid, dt.astimezone(timezone.utc).replace(tzinfo=None)
    return uid, dt


def fix_until(rule, aware):
    def repl(m):
        v = m.group(1)
        if aware:
            if len(v) == 8:
                v += "T235959"
            return "UNTIL=" + (v if v.endswith("Z") else v + "Z")
        return "UNTIL=" + v.rstrip("Z")
    return re.sub(r"UNTIL=([0-9TZ]+)", repl, rule)


def occurrences(ev, window_start, window_end, overridden):
    start = ev["start"]
    aware = start.tzinfo is not None
    if "end" in ev:
        length = ev["end"] - start
    elif ev.get("duration") is not None:
        length = ev["duration"]
    else:
        length = timedelta(days=1) if ev["allDay"] else timedelta(0)
    if length < timedelta(0):
        length = timedelta(0)

    if "rrule" not in ev:
        yield start, start + length
        return

    rs = rruleset()
    try:
        rs.rrule(rrulestr(fix_until(ev["rrule"], aware), dtstart=start))
    except Exception:
        yield start, start + length
        return
    for ex in ev["exdates"]:
        if aware and ex.tzinfo is None:
            ex = ex.replace(tzinfo=start.tzinfo)
        elif not aware and ex.tzinfo is not None:
            ex = ex.replace(tzinfo=None)
        rs.exdate(ex)

    lo, hi = window_start - length - timedelta(days=1), window_end + timedelta(days=1)
    if aware:
        lo, hi = lo.replace(tzinfo=LOCAL), hi.replace(tzinfo=LOCAL)
    for occ in rs.between(lo, hi, inc=True):
        if instance_key(ev.get("uid", ""), occ) in overridden:
            continue
        yield occ, occ + length


def ics_events(cal, first, window_end, max_age):
    """Yield (title, location, all_day, start, end) for an iCal feed."""
    text = fetch(cal["url"], max_age)
    if text is None:
        raise RuntimeError("fetch failed")
    evs = events_from(text)
    overridden = {instance_key(e.get("uid", ""), e["recurrenceId"]) for e in evs if "recurrenceId" in e}
    for ev in evs:
        if ev.get("status", "").upper() == "CANCELLED":
            continue
        for s, e in occurrences(ev, first, window_end, overridden):
            yield ev.get("summary"), ev.get("location", ""), ev["allDay"], s, e


# ---- Google Calendar API, for accounts whose admin hides the secret iCal
#      address. `gcal_events.py login ACCOUNT` signs in once in the browser;
#      the refresh token it stores keeps working after that.

CLIENT_FILE = os.path.expanduser("~/.config/omarchy/google-calendar-client.json")
TOKEN_FILE = os.path.expanduser("~/.config/omarchy/google-calendar-tokens.json")
SCOPE = "https://www.googleapis.com/auth/calendar.readonly"


def client_config():
    with open(CLIENT_FILE, encoding="utf-8") as f:
        data = json.load(f)
    data = data.get("installed") or data.get("web") or data
    return data["client_id"], data.get("client_secret", "")


def write_private(path, data):
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, path)


def read_tokens():
    try:
        with open(TOKEN_FILE, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def post_form(url, fields):
    body = urllib.parse.urlencode(fields).encode()
    with urllib.request.urlopen(urllib.request.Request(url, data=body), timeout=15) as resp:
        return json.loads(resp.read(1024 * 1024))


def login(account):
    import base64
    import http.server
    import secrets
    import subprocess

    client_id, client_secret = client_config()
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(16)
    result = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            if query.get("state", [""])[0] == state:
                result.update({k: v[0] for k, v in query.items()})
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write("Signed in. You can close this tab.".encode() if "code" in result else b"Sign-in failed.")

        def log_message(self, *args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    redirect = f"http://127.0.0.1:{server.server_port}"
    url = "https://accounts.google.com/o/oauth2/v2/auth?" + urllib.parse.urlencode({
        "client_id": client_id,
        "redirect_uri": redirect,
        "response_type": "code",
        "scope": SCOPE,
        "access_type": "offline",
        "prompt": "consent",
        "login_hint": account,
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    })
    print("Opening the browser to sign in. If it does not open, visit:\n" + url, file=sys.stderr)
    subprocess.Popen(["xdg-open", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    server.timeout = 300
    while "code" not in result and "error" not in result:
        server.handle_request()
    if "code" not in result:
        sys.exit("Sign-in failed: " + result.get("error", "no code"))

    token = post_form("https://oauth2.googleapis.com/token", {
        "code": result["code"],
        "client_id": client_id,
        "client_secret": client_secret,
        "redirect_uri": redirect,
        "grant_type": "authorization_code",
        "code_verifier": verifier,
    })
    if "refresh_token" not in token:
        sys.exit("Google did not return a refresh token.")
    tokens = read_tokens()
    tokens[account] = {"refresh_token": token["refresh_token"]}
    write_private(TOKEN_FILE, tokens)
    print(f"Signed in as {account}.", file=sys.stderr)


def access_token(account):
    refresh = read_tokens().get(account, {}).get("refresh_token")
    if not refresh:
        raise RuntimeError("not signed in")
    client_id, client_secret = client_config()
    return post_form("https://oauth2.googleapis.com/token", {
        "client_id": client_id,
        "client_secret": client_secret,
        "refresh_token": refresh,
        "grant_type": "refresh_token",
    })["access_token"]


def api_items(cal, first, window_end, max_age):
    """Expanded events for the window, cached like the iCal feeds."""
    key = f"{cal['account']}|{cal['calendarId']}|{first.date()}|{window_end.date()}"
    os.makedirs(CACHE_DIR, mode=0o700, exist_ok=True)
    path = os.path.join(CACHE_DIR, hashlib.sha256(key.encode()).hexdigest() + ".json")
    if os.path.exists(path) and time.time() - os.path.getmtime(path) < max_age:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    try:
        token = access_token(cal["account"])
        items, page = [], None
        base = "https://www.googleapis.com/calendar/v3/calendars/" + urllib.parse.quote(cal["calendarId"], safe="") + "/events?"
        while len(items) < MAX_EVENTS:
            params = {
                "timeMin": first.replace(tzinfo=LOCAL).isoformat(),
                "timeMax": window_end.replace(tzinfo=LOCAL).isoformat(),
                "singleEvents": "true",
                "maxResults": "2500",
            }
            if page:
                params["pageToken"] = page
            req = urllib.request.Request(base + urllib.parse.urlencode(params), headers={"Authorization": "Bearer " + token})
            with urllib.request.urlopen(req, timeout=15) as resp:
                data = json.loads(resp.read(MAX_FEED_BYTES))
            items += data.get("items") or []
            page = data.get("nextPageToken")
            if not page:
                break
        write_private(path, items)
        return items
    except Exception:
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                return json.load(f)
        raise


def api_time(value):
    if "dateTime" in value:
        return datetime.fromisoformat(value["dateTime"].replace("Z", "+00:00")), False
    return datetime.strptime(value["date"], "%Y-%m-%d"), True


def google_events(cal, first, window_end, max_age):
    for item in api_items(cal, first, window_end, max_age):
        if item.get("status") == "cancelled" or "start" not in item:
            continue
        if any(a.get("self") and a.get("responseStatus") == "declined" for a in item.get("attendees") or []):
            continue
        start, all_day = api_time(item["start"])
        end, _ = api_time(item.get("end") or item["start"])
        yield str(item.get("summary") or "")[:MAX_TEXT], str(item.get("location") or "")[:MAX_TEXT], all_day, start, end


def list_calendars(account):
    token = access_token(account)
    req = urllib.request.Request(
        "https://www.googleapis.com/calendar/v3/users/me/calendarList?maxResults=250",
        headers={"Authorization": "Bearer " + token},
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        items = json.loads(resp.read(MAX_FEED_BYTES)).get("items") or []
    entries = [{
        "name": item.get("summaryOverride") or item.get("summary") or item["id"],
        "color": item.get("backgroundColor", ""),
        "account": account,
        "calendarId": item["id"],
        "enabled": bool(item.get("selected")),
    } for item in items]
    print(json.dumps(entries, indent=2, ensure_ascii=False))


def main():
    first = datetime.strptime(sys.argv[1], "%Y-%m-%d")
    last = datetime.strptime(sys.argv[2], "%Y-%m-%d")
    window_end = last + timedelta(days=1)
    calendars, minutes = load_config()

    out, errors = [], []
    for cal in calendars:
        source = google_events if cal["account"] else ics_events
        try:
            found = list(source(cal, first, window_end, minutes * 60))
        except Exception:
            errors.append(cal["name"])
            continue
        for title, location, all_day, s, e in found:
            if all_day:
                ls, le = s.replace(tzinfo=None), e.replace(tzinfo=None)
                if le <= ls:
                    le = ls + timedelta(days=1)
            else:
                ls = s.astimezone(LOCAL).replace(tzinfo=None)
                le = e.astimezone(LOCAL).replace(tzinfo=None)
            if le <= first or ls >= window_end:
                if not (ls == le and first <= ls < window_end):
                    continue
            # Days the event touches, clipped to the window. An event
            # ending exactly at midnight does not spill into that day.
            day = max(ls, first).date()
            stop = min(le, window_end)
            days = []
            while datetime.combine(day, datetime.min.time()) < stop or not days:
                days.append(day.isoformat())
                day += timedelta(days=1)
            out.append({
                "calendar": cal["name"],
                "color": cal["color"],
                "title": title or "(No title)",
                "location": location,
                "allDay": all_day,
                "start": ls.isoformat(timespec="minutes"),
                "end": le.isoformat(timespec="minutes"),
                "days": days,
            })

    out.sort(key=lambda e: (not e["allDay"], e["start"], e["title"]))
    json.dump({"events": out[:MAX_EVENTS], "errors": errors}, sys.stdout)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "login":
        login(sys.argv[2])
        sys.exit(0)
    if len(sys.argv) == 3 and sys.argv[1] == "calendars":
        list_calendars(sys.argv[2])
        sys.exit(0)
    try:
        main()
    except Exception as exc:
        json.dump({"events": [], "errors": [type(exc).__name__]}, sys.stdout)
