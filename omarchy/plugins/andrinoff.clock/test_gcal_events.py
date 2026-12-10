"""Run: python3 test_gcal_events.py"""
import io
import json
import sys
from contextlib import redirect_stdout
from zoneinfo import ZoneInfo

import gcal_events as g

FEED = """BEGIN:VCALENDAR
BEGIN:VEVENT
UID:weekly
DTSTART;TZID=America/New_York:20261201T090000
DTEND;TZID=America/New_York:20261201T100000
RRULE:FREQ=WEEKLY;UNTIL=20261222T140000Z
EXDATE;TZID=America/New_York:20261208T090000
SUMMARY:Standup\\, weekly
END:VEVENT
BEGIN:VEVENT
UID:weekly
RECURRENCE-ID;TZID=America/New_York:20261215T090000
DTSTART;TZID=America/New_York:20261216T090000
DTEND;TZID=America/New_York:20261216T100000
SUMMARY:Moved standup
END:VEVENT
BEGIN:VEVENT
UID:gone
DTSTART:20261210T120000Z
DTEND:20261210T130000Z
STATUS:CANCELLED
SUMMARY:Cancelled
END:VEVENT
BEGIN:VEVENT
UID:trip
DTSTART;VALUE=DATE:20261230
DTEND;VALUE=DATE:20270102
SUMMARY:Trip
END:VEVENT
END:VCALENDAR
"""

g.LOCAL = ZoneInfo("Asia/Tbilisi")
g.load_config = lambda: ([
    {"name": "T", "color": "", "url": "https://x", "account": ""},
    {"name": "W", "color": "", "url": "", "account": "me@work", "calendarId": "primary"},
], 15)
g.fetch = lambda url, age: FEED
g.api_items = lambda cal, first, end, age: [
    {"summary": "Review", "start": {"dateTime": "2026-12-04T08:00:00Z"}, "end": {"dateTime": "2026-12-04T09:00:00Z"}},
    {"summary": "Offsite", "start": {"date": "2026-12-07"}, "end": {"date": "2026-12-09"}},
    {"summary": "Declined", "start": {"dateTime": "2026-12-04T10:00:00Z"}, "end": {"dateTime": "2026-12-04T11:00:00Z"},
     "attendees": [{"self": True, "responseStatus": "declined"}]},
    {"summary": "Gone", "status": "cancelled", "start": {"date": "2026-12-05"}, "end": {"date": "2026-12-06"}},
]
sys.argv = ["x", "2026-11-30", "2027-01-10"]
buf = io.StringIO()
with redirect_stdout(buf):
    g.main()
events = json.loads(buf.getvalue())["events"]
got = [(e["title"], e["start"]) for e in events]

assert ("Standup, weekly", "2026-12-01T18:00") in got, got  # 09:00 NY = 18:00 Tbilisi
assert not any(s.startswith("2026-12-08") for _, s in got), got  # EXDATE
assert not any(t == "Standup, weekly" and s.startswith("2026-12-15") for t, s in got), got  # overridden
assert ("Moved standup", "2026-12-16T18:00") in got, got
assert ("Standup, weekly", "2026-12-22T18:00") in got, got  # UNTIL inclusive
assert not any(t == "Cancelled" for t, _ in got), got
trip = next(e for e in events if e["title"] == "Trip")
assert trip["days"] == ["2026-12-30", "2026-12-31", "2027-01-01"], trip
assert ("Review", "2026-12-04T12:00") in got, got
offsite = next(e for e in events if e["title"] == "Offsite")
assert offsite["days"] == ["2026-12-07", "2026-12-08"], offsite
assert not any(t in ("Declined", "Gone") for t, _ in got), got
print("ok")
