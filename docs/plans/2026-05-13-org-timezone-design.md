# Org schedule/deadline timezone support — Design

## Goal

When the user schedules or deadlines an org item, accept an optional timezone
token in the input string (e.g. `tomorrow 3pm PT`, `PT tomorrow 3pm`,
`UTC+8 2026-06-01 09:00`). Strip the token before org parses the timestamp,
preserve the live mini-buffer preview, and persist the timezone on the item
as a property.

## Scope guard

A single master toggle controls the entire feature:

```elisp
(defvar lzy/org-tz-feature-enabled t)
```

When `nil`, all advice short-circuits to the original behavior and no
properties are written.

## File layout

New module: `modules/lzy-org-timezone.el`. Loaded from the org init path the
same way other `lzy-org-*` modules are.

All code, variables, advice, and tests live in this single file.

## Configuration variables

```elisp
(defvar lzy/org-tz-feature-enabled t
  "Master toggle for the timezone feature.")

(defvar lzy/org-tz-alist
  '(("PT"  . "America/Los_Angeles") ("PST" . "America/Los_Angeles") ("PDT" . "America/Los_Angeles")
    ("MT"  . "America/Denver")      ("MST" . "America/Denver")      ("MDT" . "America/Denver")
    ("CT"  . "America/Chicago")     ("CST" . "America/Chicago")     ("CDT" . "America/Chicago")
    ("ET"  . "America/New_York")    ("EST" . "America/New_York")    ("EDT" . "America/New_York")
    ("UTC" . "UTC") ("GMT" . "UTC"))
  "Abbreviation -> canonical IANA TZ name. Extend to add JST, CET, etc.")

(defvar lzy/org-tz-default-preference '("PT" "MT" "CT" "ET")
  "Preferred short-form tokens for the local TZ when no token is supplied.
Searched in order; first whose canonical name matches the system local TZ wins.
Falls back to a computed UTC+N token if no preference matches.")
```

## Parser

Pure function — no side effects.

```elisp
(defun lzy/org-tz--strip (str)
  "Return cons (CLEAN-STR . TZ-TOKEN-or-nil).
Recognizes a TZ token at the START or END of STR, separated from the rest by
whitespace. Tokens:
  - UTC[+-]N[:MM]
  - GMT[+-]N[:MM]
  - Any car of `lzy/org-tz-alist`
Abbreviations are matched longest-first (PST before PT). If both ends match,
the prefix wins and the suffix is left untouched.")
```

Regex is built at load time from `lzy/org-tz-alist` so user-added entries are
picked up at the next reload.

## Capture state

Two dynamic variables scope the parser advice:

```elisp
(defvar lzy/org-tz--capture-active nil
  "Non-nil only while inside the schedule/deadline advice.")
(defvar lzy/org-tz--captured nil
  "TZ token captured during the current schedule/deadline call.")
```

## Parser advice

`:filter-args` advice on `org-read-date-analyze`:

- If `lzy/org-tz--capture-active` is `nil`, pass arguments through unchanged.
  This leaves `org-time-stamp`, `org-capture`, and other unrelated callers
  alone.
- Otherwise: strip the TZ token off the `ans` argument, store the token in
  `lzy/org-tz--captured`, and return the cleaned argument list.

Because `org-read-date-analyze` is invoked both by the live preview hook
(`org-read-date-display`) and by the final submission, the mini-buffer
preview reflects the cleaned text automatically — no extra work required.

## Schedule/deadline wrapper

`:around` advice on both `org-schedule` and `org-deadline`:

1. If `lzy/org-tz-feature-enabled` is `nil`, call the original and return.
2. Bind `lzy/org-tz--capture-active = t`, `lzy/org-tz--captured = nil`.
3. Call the original.
4. If the call was a remove (prefix arg `'(4)`), delete the relevant
   property (`SCHEDULED_TZ` or `DEADLINE_TZ`) and return.
5. Otherwise write the property:
   - Value: `lzy/org-tz--captured` if non-nil, else the local-default token
     computed from `lzy/org-tz-default-preference`.

Two separate properties are used (`SCHEDULED_TZ` and `DEADLINE_TZ`) so that
an item with both a schedule and a deadline in different zones preserves
each independently.

Re-scheduling without a TZ token overwrites the property with the local
default — the property always reflects the latest scheduling action.

## Local default resolution

```elisp
(defun lzy/org-tz--local-default-token ()
  "Return preferred short-form token for the system local TZ, or a UTC+N
fallback if no entry in `lzy/org-tz-default-preference` matches.")
```

Resolved at property-write time, not cached, so the user can travel and
still get correct defaults.

## Edge cases

| Case | Behavior |
|---|---|
| `C-u org-schedule` (remove) | Delete `SCHEDULED_TZ` |
| String arg path (e.g. `zy/org-schedule-from-previous`) | Same parser advice fires; no caller changes |
| Time range `10:00-11:00 PT` | Token at end of full input; org range parsing untouched |
| Repeater `+1d` / `.+1w` | Lives inside `<...>`, doesn't collide; property is not rewritten on repeat advance |
| Both prefix and suffix TZ tokens present | Prefix wins; suffix left alone |
| Feature disabled mid-flow | Advice no-ops; existing properties untouched |

## Testing

ERT unit tests for `lzy/org-tz--strip`:

- suffix-only match
- prefix-only match
- both prefix and suffix (prefix wins)
- no match (passthrough)
- longest-match: `PST` matches as `PST`, not `PT`
- `UTC+8`, `UTC+8:30`, `UTC-5`
- whitespace tolerance at both ends
- non-matching trailing word (e.g. `tomorrow PM`) untouched

Manual integration smoke test:

- `M-x org-schedule` → type `tomorrow 3pm PT` → verify preview shows the
  date parsed correctly, scheduled timestamp inserted without `PT`, and
  `SCHEDULED_TZ` property set to `PT`.
- `C-u M-x org-schedule` → verify `SCHEDULED_TZ` removed.
- `M-x org-deadline` with no TZ → verify `DEADLINE_TZ` set to local default.

## Non-goals

- No agenda-time conversion or display reformatting. Timestamps are stored
  literally; the property is informational.
- No iCalendar export changes — `org-icalendar-timezone` already covers the
  default export TZ.
- No retroactive backfill of properties on existing items.
