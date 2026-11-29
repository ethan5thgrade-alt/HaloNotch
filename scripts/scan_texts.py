#!/usr/bin/env python3
"""
scan_texts.py — dump recent iMessages as scheduling-relevant conversation
threads for Claude to reason over.

This script does NOT decide what's an event. It only extracts and decodes the
raw messages (including the ~40% whose text lives in `attributedBody`) and
filters to conversations that contain a scheduling signal. Claude then reads
the output, reconciles reschedules/cancellations, and writes the result to
~/.halonotch/agenda.json — which HaloNotch's "Up Next" module renders.

Usage:  python3 scan_texts.py [days]   (default 7)
Output: /tmp/imsg_candidates.txt
Needs:  Full Disk Access for the terminal running it (reads ~/Library/Messages/chat.db, read-only).
"""
import sqlite3, os, sys, re, datetime

DB = os.path.expanduser("~/Library/Messages/chat.db")
DAYS = int(sys.argv[1]) if len(sys.argv) > 1 else 7
APPLE_EPOCH = 978307200  # 2001-01-01 in unix seconds
OUT = "/tmp/imsg_candidates.txt"

SIGNAL = re.compile(
    r"\b(mon|tue|wed|thu|fri|sat|sun|today|tonight|tomorrow|tmrw|this\s+(week|weekend|morning|"
    r"afternoon|evening)|next\s+week|weekend|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|"
    r"meet|dinner|lunch|brunch|breakfast|coffee|drinks|party|hang|come\s+over|stop\s+by|"
    r"appointment|appt|reservation|pick\s*up|drop\s*off|flight|train|game|show|concert|gym|"
    r"practice|reschedul|another\s+(day|time)|push|move\s+(it|to)|can'?t\s+(make|do|today|tonight)|"
    r"what\s+time|see\s+you|\d{1,2}\s*(am|pm)|\d{1,2}:\d{2})", re.I)


def decode_attributed_body(blob):
    """Parse a streamtyped NSAttributedString blob -> message text (heuristic)."""
    if not blob or b"NSString" not in blob:
        return None
    try:
        seg = blob.split(b"NSString", 1)[1]
        i = seg.find(b"\x2b")          # '+' char-array type tag
        if i == -1:
            return None
        j = i + 1
        n = seg[j]; j += 1
        if n == 0x81:                  # 2-byte length follows
            n = int.from_bytes(seg[j:j+2], "little"); j += 2
        elif n == 0x82:                # 4-byte length follows
            n = int.from_bytes(seg[j:j+4], "little"); j += 4
        return seg[j:j+n].decode("utf-8", errors="replace")
    except Exception:
        return None


def ts(d):
    return datetime.datetime.fromtimestamp(d / 1e9 + APPLE_EPOCH).strftime("%Y-%m-%d %H:%M")


con = sqlite3.connect(f"file:{DB}?mode=ro&immutable=1", uri=True)
cutoff = f"(message.date/1000000000 + {APPLE_EPOCH}) > CAST(strftime('%s','now','-{DAYS} day') AS INTEGER)"
rows = con.execute(f"""
SELECT chat.ROWID,
       COALESCE(NULLIF(chat.display_name,''), chat.chat_identifier),
       message.date, message.is_from_me, handle.id, message.text, message.attributedBody
FROM message
JOIN chat_message_join cmj ON cmj.message_id = message.ROWID
JOIN chat ON chat.ROWID = cmj.chat_id
LEFT JOIN handle ON handle.ROWID = message.handle_id
WHERE {cutoff}
ORDER BY chat.ROWID, message.date
""").fetchall()

threads = {}
for cid, name, d, me, sender, text, body in rows:
    t = text if (text and text.strip()) else decode_attributed_body(body)
    if not t or not t.strip():
        continue
    threads.setdefault((cid, name), []).append(
        (ts(d), "ME" if me else (sender or "?"), t.strip().replace("￼", "").strip()))

cand = [(k, v) for k, v in threads.items() if any(SIGNAL.search(m[2]) for m in v)]
cand.sort(key=lambda kv: -len(kv[1]))

with open(OUT, "w") as f:
    for (cid, name), msgs in cand:
        f.write(f"\n\n===== CHAT: {name or 'chat'+str(cid)}  ({len(msgs)} msgs) =====\n")
        for tm, who, txt in msgs:
            if txt:
                f.write(f"[{tm}] {who}: {txt}\n")

print(f"{len(cand)} scheduling-relevant chats of {len(threads)} active in last {DAYS}d")
print(f"wrote {OUT}")
