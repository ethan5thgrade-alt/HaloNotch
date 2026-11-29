# Up Next — agenda from texts

HaloNotch's **Up Next** module shows upcoming plans pulled from your iMessages,
already reconciled for reschedules and cancellations. The reasoning is done
on-demand by Claude (free, nothing leaves the machine); the app just renders a
local JSON file.

## How it works

```
You: "refresh my agenda"
  │
  ├─ scripts/scan_texts.py        reads ~/Library/Messages/chat.db (read-only),
  │                               decodes attributedBody, filters to threads
  │                               with scheduling signals → /tmp/imsg_candidates.txt
  │
  ├─ Claude reads that transcript, reconciles each thread to its CURRENT state
  │  (drops "Red Rock → I don't want to go", tracks "today → Monday", etc.)
  │
  └─ writes ~/.halonotch/agenda.json
        │
        └─ AgendaService polls the file → "Up Next" updates live in the notch
```

## Refreshing

Just ask Claude: **"refresh my agenda"** (or "scan my texts for events"). Claude runs:

```sh
python3 scripts/scan_texts.py 7        # last 7 days
```

then reasons over `/tmp/imsg_candidates.txt` and rewrites `~/.halonotch/agenda.json`.

## Requirements

- **Full Disk Access** for the terminal running the script (to read `chat.db`).
- No network, no API spend, no plan-usage daemon — it only runs when you ask.

## agenda.json schema

```json
{
  "generatedAt": "2026-06-19T12:35:00-07:00",
  "events": [
    {
      "id": "siena-monday",            // stable id
      "title": "Hang with Siena",
      "date": "2026-06-22",            // "yyyy-MM-dd", omit for undated/tentative
      "time": "15:00",                 // optional "HH:mm"
      "person": "Siena",               // optional
      "status": "tentative",           // "confirmed" | "tentative"
      "needsAction": "RSVP",           // optional CTA → shows ⚠️
      "note": "moved from today → Monday",  // optional one-line context
      "whenText": "next week"          // optional fallback when no date
    }
  ]
}
```

Past-dated events are filtered out by the app automatically; undated tentative
plans sort to the bottom.
