# Sidebar Grouped Parent Paths — Design

## Goal

Within each of the 11 sections of the ORG Todo sidebar, replace the current
one-line-per-ancestor parent-context format with a compact form that groups
consecutive leaves sharing an ancestor chain under a single path-header line.

Before:

    Refile
    Parent1
      Parent2
        FIX-A
        FIX-B
      Parent3
        FIX-C

After:

    Refile
    Parent1/Parent2
      FIX-A
      FIX-B
    Parent1/Parent3
      FIX-C

## Visual contract

- **Path-header line**: `Title1/Title2/...` — slash, no spaces, no trailing
  slash, no label, no indent. Titles are bare heading text from
  `org-get-heading t t t t` (TODO keyword, tags, priority cookie, statistics
  cookie stripped).
- **Leaf line**: indented 2 spaces under its path-header. Carries the
  existing label (`[d]`, `[14:30]`, `[3d]`, `[MM-DD]`, …) and the heading
  text from the agenda's normal rendering.
- **Depth-1 leaves** (no ancestors): no path-header, no indent.
- **Grouping**: consecutive leaves with the byte-identical tuple of ancestor
  titles share one path-header. Outline order (preserved via
  `category-keep`) naturally clusters siblings.
- A heading that is itself a qualifying TODO **and** has qualifying
  descendants appears only as a leaf under its own ancestor path. Its
  descendants appear separately under a path that includes its title. No
  duplication.

## Navigation

The path-header line carries an `org-hd-marker` text property pointing at
the **last** title in the path — i.e., the immediate parent of the leaves
in the group, which is the lowest common ancestor. RET on the header jumps
there.

Side effect: other agenda commands (`t`, `C-c C-s`, …) on the header
operate on the parent heading via that marker. Acceptable; documented here
as known behavior. If it becomes a problem, a follow-up can install a
local keymap that allows only `org-agenda-goto`.

## Code changes

### `lzy/keep-todo-or-ancestor-for-section` → `lzy/keep-leaf-for-section`

Descendant walk goes away. New shape:

    keep ⟺ self not DONE/CANCELLED ∧ classify-at-point ∈ keyset

The function is renamed; `"i"` is the only caller and is updated in lockstep
in `lzy-org.el` and in the e2e test's local copy.

### `lzy/sidebar-prefix`

Unchanged at the call site. The parent-context branch (the `nil` label path)
becomes unreachable in production — every kept line is now a leaf. The
branch is removed and a comment notes that all calls are guaranteed-leaf.

### New: `lzy/sidebar--group-by-ancestor-path`

Hooked to `org-agenda-finalize-hook`. Gated by a sentinel set by the `"i"`
view (mirrors the gating pattern used by `--hide-empty-blocks`), so other
agenda views are untouched. Runs **before** `--hide-empty-blocks` so the
pruning pass sees the rewritten section bodies.

Per section (sections delimited by the known header strings —
`t/e2e-section-headers`):

1. Walk lines in section order. For each line with an `org-hd-marker`,
   visit the marker in the source buffer, walk `org-up-heading-safe`
   collecting heading titles into a list (root-first). Call this the leaf's
   ancestor path.
2. Maintain `prev-path` across the section. When `path ≠ prev-path` (and
   `path` is non-empty), insert a path-header line above the current leaf.
3. Set text properties on the inserted line:
   - `face` → `lzy/sidebar-path-face` (new face; default inherits from
     `org-agenda-structure-secondary`, with `shadow` as fallback for older
     Org).
   - `org-hd-marker` → marker of the last ancestor (the heading whose title
     is the last segment of `path`).
   - `mouse-face` and other standard agenda-line props as appropriate.
4. For non-depth-1 leaves, prepend 2 spaces of indent to the existing
   leaf-line text. Depth-1 leaves are left untouched.

Heading text is captured by visiting the marker once per leaf. Cost: one
extra `with-current-buffer` + `org-up-heading-safe` walk per leaf, run
inside `org-agenda-finalize-hook`. Bounded by the number of qualifying
leaves (typically < 100); acceptable.

### New face: `lzy/sidebar-path-face`

    (defface lzy/sidebar-path-face
      '((t (:inherit shadow)))
      "Face for path-header lines in the ORG Todo sidebar.")

Tries to inherit from `org-agenda-structure-secondary` if defined at load
time; otherwise falls back to `shadow`. Implemented with a `defface` plus a
post-load adjustment.

## Empty-section pruning

`lzy/org-todo-sidebar--hide-empty-blocks` runs after grouping. With the
descendant-keep gone, sections that previously survived only because a
parent matched their keyset (and the parent itself didn't qualify) are now
correctly empty and get pruned. No code change to the pruning pass.

## Tests

### Updated

- `test-sidebar-keep-or-ancestor.el` → rewritten for the leaf-only contract.
  Tests for the descendant-walk are deleted (the behavior is removed, not
  retained).
- `test-sidebar-prefix.el` → drop the parent-context-line case (returns
  `nil` heading-state in production), since it no longer occurs.
- `test-sidebar-e2e.el` → existing fixtures stay green; updated to verify
  the new shape for the existing depth-1 fixtures (no path-header, no
  indent).

### Added

A new e2e fixture file exercises:

- Two siblings sharing a depth-2 parent — assert one path-header
  `P1/P2`, two indented leaves under it, in outline order.
- A depth-3 leaf — path-header `P1/P2/P3`, one indented leaf.
- Two leaves under different parents — two separate path-headers.
- A depth-1 leaf — no path-header, no indent.
- A parent that is itself a qualifying TODO with a qualifying child —
  parent appears as a leaf under its own ancestor path; child appears under
  a path that includes the parent's title; no duplication.
- A path-header line's `org-hd-marker` resolves to the lowest-common
  ancestor heading.

## Out of scope

- Path truncation for very deep chains (full path shown).
- Per-section override of the slash separator.
- Custom keymap on path-header lines to restrict agenda commands.
- Refresh-hook changes — existing `org-agenda-redo-all` path is unaffected.
- Sidebar window placement, keybindings, capture templates.
