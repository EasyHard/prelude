# Todo Sidebar Redesign — Design

## Goal

Replace the current 3-block (Refile / Todos / Hold) ORG Todo sidebar with an
11-section view that surfaces items by their dated urgency, while preserving
the existing parent-as-context indented format.

## Sections (visual top-to-bottom)

| # | Header                                  | Items                                                                |
|---|-----------------------------------------|----------------------------------------------------------------------|
| 1 | Refile                                  | Active TODOs tagged `REFILE`. Exclusive: never appear elsewhere.     |
| 2 | Scheduled today                         | Active TODOs whose SCHEDULED date is today.                          |
| 3 | Overdue                                 | DEADLINE in past, or SCHEDULED in past.                              |
| 4 | Todos                                   | No SCHEDULED and no DEADLINE.                                        |
| 5 | Deadline this week                      | DEADLINE in 1..7 days.                                               |
| 6 | Deadline this month                     | DEADLINE in 8..28 days.                                              |
| 7 | Scheduled this week                     | SCHEDULED in 1..7 days.                                              |
| 8 | Scheduled this month                    | SCHEDULED in 8..28 days.                                             |
| 9 | Deadline/Scheduled in next 3 months     | Otherwise, min nonneg of (DEADLINE−today, SCHEDULED−today) ≤ 90.     |
| 10| Far future                              | Has DEADLINE or SCHEDULED but none of the above sections matches.    |
| 11| Hold                                    | TODO state == `HOLD`. Exclusive: never appear elsewhere.             |

DONE / CANCELLED items never appear. Refile and Hold are exclusive (categorical
state-or-tag classification). Sections 2–10 use strict first-match in the order
listed below — so a TODO scheduled today with an overdue deadline lands in
"Scheduled today", not "Overdue".

## Classifier (single source of truth)

`lzy/sidebar-classify (kw tags sched dead today)` is a pure function — takes
scalars, no buffer reads. It returns one section key. Rules evaluated top to
bottom; first match wins:

1. `kw` not in active TODO keywords → `:none` (skip).
2. `"REFILE"` ∈ tags → `:refile`.
3. `kw == "HOLD"` → `:hold`.
4. `sched` non-nil and `sched == today` → `:today`.
5. `dead` non-nil and `dead < today` → `:overdue-deadline`.
6. `sched` non-nil and `sched < today` → `:overdue-sched`.
7. `dead` nil and `sched` nil → `:todos`.
8. `dead` non-nil and `0 < (dead − today) ≤ 7` → `:deadline-week`.
9. `dead` non-nil and `7 < (dead − today) ≤ 28` → `:deadline-month`.
10. `sched` non-nil and `0 < (sched − today) ≤ 7` → `:sched-week`.
11. `sched` non-nil and `7 < (sched − today) ≤ 28` → `:sched-month`.
12. min nonneg of `(dead − today)`, `(sched − today)` (whichever exists) ≤ 90
    → `:next-3mo`.
13. Either `dead` or `sched` non-nil → `:far-future`.
14. Otherwise → `:none`.

`today` = `(time-to-days nil)` (absolute integer day). All times parsed via
`org-time-string-to-absolute` so comparisons are integers.

Two adapters:

- `lzy/sidebar--classify-at-point` — at a heading, reads kw/tags via
  `org-get-todo-state` / `org-get-tags`, and SCHEDULED/DEADLINE via
  `org-entry-get`, parses to absolute days, then calls
  `lzy/sidebar-classify`. Returns the section key.
- `lzy/sidebar--scheduled-time-at-point` — at a heading, returns `(HH . MM)`
  if SCHEDULED has a time component, else nil. Used for the `[HH:MM]` prefix
  on `:today` items.

## Agenda blocks

The `"i"` entry in `org-agenda-custom-commands` becomes 11 `(tags "LEVEL>0"
…)` blocks in section order. Each block sets:

- `org-agenda-overriding-header` → visible section title.
- `org-tags-match-list-sublevels` → `t` (so we visit non-TODO parents too).
- `org-agenda-sorting-strategy` → `'(category-keep)` (preserve outline order).
- `org-agenda-prefix-format` → `'((tags . "%(lzy/sidebar-prefix)"))`.
- `org-agenda-skip-function` →
  `(lambda () (lzy/keep-todo-or-ancestor-for-section <keyset>))`.

The Overdue block takes the keyset `'(:overdue-deadline :overdue-sched)`;
every other block takes a single-element list. Generalizing on a keyset
(rather than a single key) cleanly handles the visual-section / classifier-key
mismatch for Overdue.

## Keep-or-ancestor predicate

`lzy/keep-todo-or-ancestor-for-section (keyset)`:

Generalized form of the current `lzy/keep-todo-or-ancestor`. Same shape:

1. Read classification at point. If it is in `keyset`, keep.
2. Else scan descendants until a heading classifies into `keyset`; if found,
   keep (this heading becomes a parent-context line).
3. Else return `subtree-end` to skip the whole subtree.

The existing `lzy/keep-todo-or-ancestor` is left alone (or removed if no
remaining users — `"i"` is its only caller today).

## Prefix function

`lzy/sidebar-prefix` is consulted per agenda line. It runs at point on the
underlying heading. Behavior:

1. Compute the heading's own classification.
2. If classification matches the *current* block's keyset, this is a leaf;
   emit a label:
   - `:refile`, `:todos`, `:hold` → `""` (no label).
   - `:today` → `[HH:MM]` if SCHEDULED has a time, else `""`.
   - `:overdue-deadline` → `[d]`.
   - `:overdue-sched` → `[s]`.
   - `:deadline-week`, `:deadline-month`, `:sched-week`, `:sched-month`
     → `[Nd]` where N is the day-distance to the qualifying date.
   - `:next-3mo`, `:far-future` → `[MM-DD]` of the qualifying date
     (deadline if both, else whichever exists).
3. Else (parent-context line) → `""`.
4. Prepend `lzy/agenda-level-indent` *before* the label. Final shape:
   `"<indent><label> "` for leaves, `"<indent>"` for parent-context lines.

No padding; widths vary. The indent comes first; the label (if any) sits
between the indent and the heading text.

The "current block's keyset" is communicated via a dynamic variable
`lzy/sidebar--current-keyset` bound by each block's skip-function (so the
prefix function can match against it). Cheap, local to a single
`org-agenda-redo-all` pass.

## Empty-section pruning

`lzy/org-todo-sidebar--hide-empty-blocks` already iterates every structural
header and deletes blocks with empty bodies. Today it only deletes Refile and
Hold via a `targets` whitelist; Todos is never pruned. We drop that whitelist
and prune *every* empty block. With 11 sections and most days only a few
populated, this keeps the sidebar tight.

## Refresh / hooks

Unchanged. `lzy/org-todo-sidebar-refresh`, the after-save hook, and
clock-in/clock-out advice all call `org-agenda-redo-all`, which re-runs the
`"i"` command and re-evaluates all skip-functions against the current date.

## Edge cases

- **Both overdue deadline and overdue scheduled** → classifier picks
  `:overdue-deadline` (rule 5 before rule 6), so the line shows `[d]`. Section
  is still Overdue (which accepts both keys).
- **Scheduled today with overdue deadline** → `:today` (rule 4 before rule 5).
  Visually under "Scheduled today" with the `[HH:MM]` prefix if a time is set.
- **Both deadline and scheduled in week** → `:deadline-week` wins (rule 8
  before rule 10). Section is "Deadline this week". Distance reflects the
  deadline.
- **Parent project with children in multiple sections** → the parent appears
  as a context line in each section that has a qualifying descendant. Parent
  lines never carry a prefix label.
- **Far-future bucket** — catches items with very-distant scheduled or
  deadline dates so they remain visible (just compactly) instead of vanishing.
- **DONE/CANCELLED** never qualify (classifier rule 1).

## Out of scope

- No change to capture templates, refresh hooks, sidebar window placement
  (left side, 60 cols), or agenda keybindings.
- No new keybindings.
- No sorting changes — preserved outline order remains the contract.
