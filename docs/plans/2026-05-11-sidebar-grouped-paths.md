# Sidebar Grouped Parent Paths Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** In the ORG Todo sidebar's 11 sections, replace per-ancestor indented context lines with a single `Parent1/Parent2/...` path-header line per group of consecutive leaves sharing an ancestor chain. Depth-1 leaves render flush (no header, no indent).

**Architecture:** Drop the "keep parent as context" branch from the skip-function so the agenda emits only qualifying leaves. A new post-pass on `org-agenda-finalize-hook` walks each section, computes ancestor titles for each leaf via its `org-hd-marker`, and rewrites consecutive same-path leaves under one path-header line. Header lines carry the LCA's marker so RET still jumps.

**Tech Stack:** Emacs Lisp, Org mode, Org agenda, ERT.

**Design doc:** [`docs/plans/2026-05-11-sidebar-grouped-paths-design.md`](2026-05-11-sidebar-grouped-paths-design.md).

---

## Repo orientation (read first)

- `modules/lzy-org-sidebar.el` — classifier adapter, skip predicate, prefix function. **This is where most logic lives.**
- `modules/lzy-org-sidebar-classify.el` — pure classifier. Untouched by this plan.
- `modules/lzy-org.el` — agenda block declarations (`"i"` custom command), sidebar buffer wiring, `org-agenda-finalize-hook` hookups including `--hide-empty-blocks`. Lines 463–565 hold the block definitions; lines 596–636 hold the pruning pass.
- `test/lzy-org/test-sidebar-keep-or-ancestor.el` — predicate tests. Rewritten in this plan.
- `test/lzy-org/test-sidebar-prefix.el` — prefix tests. Trimmed in this plan.
- `test/lzy-org/test-sidebar-e2e.el` — end-to-end agenda fixture. Extended with new fixtures.

Sidebar buffer is named `"*ORG Todo Sidebar*"` via let-bound `org-agenda-buffer-name` in `lzy/org-todo-sidebar-show` (line 750). All finalize-hook gating uses `(equal (buffer-name) lzy/org-todo-sidebar-buffer-name)` — match that pattern.

Hook order matters: the grouping pass must run **before** `--hide-empty-blocks` so the pruner sees rewritten bodies. Use the DEPTH arg of `add-hook` (numeric, lower = earlier) — pass `-50` for the grouping pass.

---

## Task 1: Add `lzy/sidebar-path-face`

**Files:**
- Modify: `modules/lzy-org-sidebar.el` (append to end, before `(provide …)`)

**Step 1: Add the face**

In `modules/lzy-org-sidebar.el`, just before `(provide 'lzy-org-sidebar)`, insert:

```elisp
(defface lzy/sidebar-path-face
  '((t (:inherit shadow)))
  "Face for path-header lines in the ORG Todo sidebar.
At load time we try to inherit from `org-agenda-structure-secondary'
if available, falling back to `shadow' on older Org versions.")

(when (facep 'org-agenda-structure-secondary)
  (set-face-attribute 'lzy/sidebar-path-face nil
                      :inherit 'org-agenda-structure-secondary))
```

**Step 2: Byte-compile & sanity-check**

Run: `emacs -Q --batch -L modules -f batch-byte-compile modules/lzy-org-sidebar.el`
Expected: no errors, no new warnings beyond what's already there.

**Step 3: Commit**

```bash
git add modules/lzy-org-sidebar.el
git commit -m "lzy-org-sidebar: add lzy/sidebar-path-face for grouped-path headers"
```

---

## Task 2: Simplify and rename the skip predicate

**Files:**
- Modify: `modules/lzy-org-sidebar.el` (function `lzy/keep-todo-or-ancestor-for-section`)
- Modify: `modules/lzy-org.el:469` (caller in `lzy/sidebar--block-skip`)
- Modify: `test/lzy-org/test-sidebar-e2e.el:20` (local copy of `lzy/sidebar--block-skip`)
- Modify: `test/lzy-org/test-sidebar-keep-or-ancestor.el` (rewrite cases)

**Step 1: Rewrite the failing tests first**

Replace the body of `test/lzy-org/test-sidebar-keep-or-ancestor.el` after the `setq org-todo-keywords` block with:

```elisp
(defun t/skip-result (org-text headline-search keyset)
  "Position point at heading matching HEADLINE-SEARCH in ORG-TEXT,
call the skip-function with KEYSET. Returns nil (keep) or a position
(skip-end). We just care about nil-vs-non-nil."
  (with-temp-buffer
    (setq-local org-todo-keywords
                '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|"
                            "DONE(d)" "CANCELLED(c)")))
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward headline-search)
    (org-back-to-heading t)
    (let ((today (time-to-days nil)))
      (lzy/keep-leaf-for-section keyset today))))

(ert-deftest keep-when-self-matches ()
  (should (null (t/skip-result
                 "* TODO Foo :REFILE:\n"
                 "Foo" '(:refile)))))

(ert-deftest skip-when-self-does-not-match ()
  ;; "* TODO Foo" classifies as :todos. Asking for :refile -> skip.
  (should (t/skip-result
           "* TODO Foo\n"
           "Foo" '(:refile))))

(ert-deftest skip-parent-even-when-descendant-matches ()
  ;; New contract: the keep-leaf predicate ONLY keeps qualifying leaves.
  ;; A non-qualifying parent is skipped even if a descendant qualifies --
  ;; the grouping pass reconstructs the parent path on rendered leaves.
  (should (t/skip-result
           (concat "* Project\n"
                   "** TODO Sub :REFILE:\n")
           "Project" '(:refile))))

(ert-deftest overdue-keyset-keeps-either-flavor ()
  (let* ((yesterday (format-time-string "%Y-%m-%d"
                                        (time-subtract nil (days-to-time 1)))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nDEADLINE: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nSCHEDULED: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))))

(ert-deftest skip-done-self ()
  ;; A DONE heading never qualifies, even if it matches via tags/keys.
  (should (t/skip-result
           "* DONE Old :REFILE:\n"
           "Old" '(:refile))))
```

The old tests `skip-done-parent-of-refile-child` and
`skip-when-only-qualifying-descendant-is-under-done` are deleted: they
asserted descendant-walk behavior that no longer exists.

**Step 2: Run the tests to confirm they fail with the current code**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-keep-or-ancestor.el -f ert-run-tests-batch-and-exit`

Expected: failures referencing `lzy/keep-leaf-for-section` (void function) or contract mismatches on `skip-parent-even-when-descendant-matches`.

**Step 3: Rewrite the predicate**

In `modules/lzy-org-sidebar.el`, replace the entire `lzy/keep-todo-or-ancestor-for-section` defun with:

```elisp
(defun lzy/keep-leaf-for-section (keyset today)
  "Agenda skip-function: keep heading only if it itself classifies
into KEYSET. TODAY is `(time-to-days nil)'.

DONE/CANCELLED headings never qualify. Returns nil to keep, or
`subtree-end' to skip the whole subtree (the standard skip-function
contract)."
  (let ((subtree-end (save-excursion (org-end-of-subtree t))))
    (cond
     ((member (org-get-todo-state) lzy/sidebar--done-kws)
      subtree-end)
     ((memq (lzy/sidebar--classify-at-point today) keyset)
      nil)
     (t subtree-end))))
```

**Step 4: Update the caller in `modules/lzy-org.el:469`**

Change:

```elisp
  (lzy/keep-todo-or-ancestor-for-section keyset lzy/sidebar--current-today))
```

to:

```elisp
  (lzy/keep-leaf-for-section keyset lzy/sidebar--current-today))
```

**Step 5: Update the local copy in `test/lzy-org/test-sidebar-e2e.el:20`**

Change:

```elisp
    (lzy/keep-todo-or-ancestor-for-section keyset lzy/sidebar--current-today)))
```

to:

```elisp
    (lzy/keep-leaf-for-section keyset lzy/sidebar--current-today)))
```

**Step 6: Run the predicate tests, expect green**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-keep-or-ancestor.el -f ert-run-tests-batch-and-exit`

Expected: 5 passed, 0 failed.

**Step 7: Run the full sidebar test suite — e2e is expected to FAIL here**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-classify.el -l test-sidebar-at-point.el -l test-sidebar-prefix.el -l test-sidebar-keep-or-ancestor.el -l test-sidebar-e2e.el -f ert-run-tests-batch-and-exit`

Expected: classify, at-point, prefix, keep-or-ancestor all green. The e2e test stays green for its existing 12 fixtures (all depth-1, all unaffected — depth-1 leaves render flush in both old and new world).

If the e2e test fails on its existing fixtures: stop and investigate before continuing. The old descendant-walk only contributed extra parent-context lines for nested fixtures, and the current fixtures have no nesting, so removing it must not regress.

**Step 8: Commit**

```bash
git add modules/lzy-org-sidebar.el modules/lzy-org.el test/lzy-org/test-sidebar-e2e.el test/lzy-org/test-sidebar-keep-or-ancestor.el
git commit -m "lzy-org-sidebar: keep only qualifying leaves; grouping pass owns parent context"
```

---

## Task 3: Remove the dead parent-context branch in `lzy/sidebar-prefix`

**Files:**
- Modify: `modules/lzy-org-sidebar.el` (function `lzy/sidebar-prefix`)
- Modify: `test/lzy-org/test-sidebar-prefix.el` (drop the parent-context case)

**Step 1: Identify and delete the parent-context test**

Open `test/lzy-org/test-sidebar-prefix.el` and locate any test that exercises a heading whose `classify-at-point` returns a key **not** in `lzy/sidebar--current-keyset` (a parent-context line). Such a heading no longer reaches the prefix in production. Delete that test (one defun) and any helper used only by it.

If unclear which tests match, run: `grep -n "context\|nil" test/lzy-org/test-sidebar-prefix.el` and inspect.

**Step 2: Run prefix tests, expect green**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-prefix.el -f ert-run-tests-batch-and-exit`

Expected: all remaining tests pass.

**Step 3: Simplify `lzy/sidebar-prefix`**

In `modules/lzy-org-sidebar.el`, in the existing `lzy/sidebar-prefix`, the `(and (memq key lzy/sidebar--current-keyset) ...)` guard is no longer needed — every line is a guaranteed leaf in the current section. Replace the function body with:

```elisp
(defun lzy/sidebar-prefix ()
  "Prefix string for the sidebar agenda line at point.
Every line that reaches this function is a qualifying leaf in the
current section (parent-context lines are reconstructed later by the
grouping pass). Shape: \"<indent><label> \" if a label exists,
\"<indent>\" otherwise. The grouping pass strips the leading indent
and re-adds 2 spaces under a path-header line when applicable."
  (let* ((today (or lzy/sidebar--current-today (time-to-days nil)))
         (key   (lzy/sidebar--classify-at-point today))
         (indent (lzy/agenda-level-indent))
         (label
          (pcase key
            (:refile "")
            (:todos  "")
            (:hold   "")
            (:today
             (let ((hm (lzy/sidebar--scheduled-time-at-point)))
               (if hm (format "[%02d:%02d]" (car hm) (cdr hm)) "")))
            (:overdue-deadline "[d]")
            (:overdue-sched    "[s]")
            ((or :deadline-week :deadline-month
                 :sched-week :sched-month)
             (let ((d (lzy/sidebar--qualifying-date key)))
               (format "[%dd]" (- d today))))
            ((or :next-3mo :far-future)
             (let* ((d (lzy/sidebar--qualifying-date key))
                    (tm (org-time-from-absolute d)))
               (format-time-string "[%m-%d]" tm)))
            (_ ""))))
    (if (string-empty-p label)
        indent
      (concat indent label " "))))
```

**Step 4: Run prefix + at-point tests**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-prefix.el -l test-sidebar-at-point.el -f ert-run-tests-batch-and-exit`

Expected: all green.

**Step 5: Commit**

```bash
git add modules/lzy-org-sidebar.el test/lzy-org/test-sidebar-prefix.el
git commit -m "lzy-org-sidebar: drop parent-context branch from prefix; every line is a leaf"
```

---

## Task 4: Pure helper for ancestor titles at a marker

**Files:**
- Modify: `modules/lzy-org-sidebar.el` (add new helper)
- Create: `test/lzy-org/test-sidebar-ancestor-titles.el`

**Step 1: Write the failing tests**

Create `test/lzy-org/test-sidebar-ancestor-titles.el`:

```elisp
;;; test/lzy-org/test-sidebar-ancestor-titles.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar)

(setq org-todo-keywords
      '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|" "DONE(d)" "CANCELLED(c)")))

(defun t/ancestor-titles (org-text headline-search)
  "Visit the heading matching HEADLINE-SEARCH in ORG-TEXT and return
its ancestor titles (root-first, parent at end of list)."
  (with-temp-buffer
    (setq-local org-todo-keywords
                '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|"
                            "DONE(d)" "CANCELLED(c)")))
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward headline-search)
    (org-back-to-heading t)
    (lzy/sidebar--ancestor-titles-here)))

(ert-deftest ancestor-titles-depth-1 ()
  (should (equal (t/ancestor-titles "* TODO Foo\n" "Foo") nil)))

(ert-deftest ancestor-titles-depth-2 ()
  (should (equal (t/ancestor-titles
                  (concat "* Project Alpha\n"
                          "** TODO Sub :REFILE:\n")
                  "Sub")
                 '("Project Alpha"))))

(ert-deftest ancestor-titles-depth-3 ()
  (should (equal (t/ancestor-titles
                  (concat "* Root\n"
                          "** Middle\n"
                          "*** TODO Leaf :REFILE:\n")
                  "Leaf")
                 '("Root" "Middle"))))

(ert-deftest ancestor-titles-strips-todo-tags-priority ()
  ;; Parent has TODO state, priority cookie, and tags. The path should
  ;; contain only the bare title text.
  (should (equal (t/ancestor-titles
                  (concat "* TODO [#A] Phase one :WORK:\n"
                          "** TODO Child :REFILE:\n")
                  "Child")
                 '("Phase one"))))

(provide 'test-sidebar-ancestor-titles)
```

**Step 2: Run the tests, expect failure**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-ancestor-titles.el -f ert-run-tests-batch-and-exit`

Expected: 4 failures referencing `lzy/sidebar--ancestor-titles-here` (void function).

**Step 3: Add the helper**

In `modules/lzy-org-sidebar.el`, before `lzy/sidebar-prefix`, add:

```elisp
(defun lzy/sidebar--ancestor-titles-here ()
  "Return ancestor titles for the heading at point, root-first.
Parent of point is the last element. Returns nil at depth 1.
Titles have TODO state, tags, priority cookie, and comment marker
stripped via `org-get-heading'."
  (save-excursion
    (let (titles)
      (while (org-up-heading-safe)
        (push (org-get-heading t t t t) titles))
      titles)))
```

**Step 4: Run tests again, expect green**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-ancestor-titles.el -f ert-run-tests-batch-and-exit`

Expected: 4 passed, 0 failed.

**Step 5: Commit**

```bash
git add modules/lzy-org-sidebar.el test/lzy-org/test-sidebar-ancestor-titles.el
git commit -m "lzy-org-sidebar: add lzy/sidebar--ancestor-titles-here helper"
```

---

## Task 5: Grouping post-pass + hook registration

**Files:**
- Modify: `modules/lzy-org-sidebar.el` (add new defun)
- Modify: `modules/lzy-org.el` (register hook with depth `-50`)

**Step 1: Add the grouping pass**

In `modules/lzy-org-sidebar.el`, just before `(provide 'lzy-org-sidebar)` (after the face block from Task 1), add:

```elisp
(defun lzy/sidebar--section-bounds-list ()
  "Return ((HDR-START . NEXT-START) ...) for every section block in the
current agenda buffer. NEXT-START is `point-max' for the last section.
Sections are detected by the `org-agenda-structural-header' text
property -- same mechanism as `--hide-empty-blocks'."
  (let (heads)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when (get-text-property (point) 'org-agenda-structural-header)
          (push (point) heads))
        (forward-line 1)))
    (setq heads (nreverse heads))
    (when heads
      (let ((next (append (cdr heads) (list (point-max))))
            pairs)
        (while heads
          (push (cons (car heads) (car next)) pairs)
          (setq heads (cdr heads)
                next  (cdr next)))
        (nreverse pairs)))))

(defun lzy/sidebar--line-leaf-marker ()
  "Return `org-hd-marker' for the line at point, or nil for non-leaf lines."
  (get-text-property (line-beginning-position) 'org-hd-marker))

(defun lzy/sidebar--ancestor-titles-at-marker (m)
  "Visit marker M in its source buffer and return ancestor titles
root-first. Caller must ensure M is a live marker with a live buffer."
  (when (and (markerp m) (marker-buffer m))
    (with-current-buffer (marker-buffer m)
      (save-excursion
        (goto-char m)
        (lzy/sidebar--ancestor-titles-here)))))

(defun lzy/sidebar--parent-marker-at-marker (m)
  "Return a marker for the immediate parent of M in its source buffer,
or nil if M is at depth 1."
  (when (and (markerp m) (marker-buffer m))
    (with-current-buffer (marker-buffer m)
      (save-excursion
        (goto-char m)
        (when (org-up-heading-safe)
          (point-marker))))))

(defun lzy/sidebar--rewrite-section-grouping (body-start body-end)
  "Within BODY-START..BODY-END, group consecutive leaf lines sharing an
ancestor path under a single path-header line. Leaf lines under a
header get a 2-space indent prepended; depth-1 leaves are left flush."
  (save-excursion
    (let ((prev-path 'unset)
          (end-marker (copy-marker body-end t)))
      (goto-char body-start)
      (while (< (point) end-marker)
        (let* ((m (lzy/sidebar--line-leaf-marker))
               (path (and m (lzy/sidebar--ancestor-titles-at-marker m))))
          (cond
           ;; Non-leaf line (separator, blank, etc.): leave as-is, reset prev.
           ((null m)
            (setq prev-path 'unset))
           ;; Depth-1 leaf: no header, no indent. Reset prev so a later same-path
           ;; group still emits a header.
           ((null path)
            (setq prev-path 'unset))
           ;; Leaf with non-empty path. If it differs from prev, emit a header.
           ((not (equal path prev-path))
            (let* ((parent-marker (lzy/sidebar--parent-marker-at-marker m))
                   (header-text (mapconcat #'identity path "/"))
                   (line-start (line-beginning-position)))
              (save-excursion
                (goto-char line-start)
                (insert (propertize header-text
                                    'face 'lzy/sidebar-path-face
                                    'org-hd-marker parent-marker
                                    'lzy/sidebar-path-header t)
                        "\n"))
              ;; Indent the leaf line itself.
              (goto-char (line-beginning-position))
              (insert "  ")
              (setq prev-path path))
           ;; Leaf with same path as prev: just indent.
           (t
            (insert "  ")
            (setq prev-path path))))
        (forward-line 1))
      (set-marker end-marker nil))))

(defun lzy/org-todo-sidebar--group-by-ancestor-path ()
  "Post-process the sidebar agenda buffer: group leaves by ancestor path.
Hooked to `org-agenda-finalize-hook' with depth -50 so it runs before
`--hide-empty-blocks'."
  (when (equal (buffer-name) lzy/org-todo-sidebar-buffer-name)
    (let ((inhibit-read-only t))
      (dolist (bounds (lzy/sidebar--section-bounds-list))
        (let* ((hdr-start (car bounds))
               (next-start (cdr bounds))
               (body-start (save-excursion
                             (goto-char hdr-start)
                             (line-beginning-position 2))))
          (lzy/sidebar--rewrite-section-grouping body-start next-start))))))
```

Note: `lzy/org-todo-sidebar--group-by-ancestor-path` references
`lzy/org-todo-sidebar-buffer-name`, which is defined in `lzy-org.el`.
The reference is by symbol and only resolved at call time (from the
hook), so the module load order (lzy-org-sidebar before lzy-org) is
fine. If you want belt-and-braces, add
`(defvar lzy/org-todo-sidebar-buffer-name)` near the top of
`lzy-org-sidebar.el` to silence byte-compiler warnings.

**Step 2: Register the hook in `modules/lzy-org.el`**

Find line 636:

```elisp
(add-hook 'org-agenda-finalize-hook #'lzy/org-todo-sidebar--hide-empty-blocks)
```

Insert immediately before it:

```elisp
(add-hook 'org-agenda-finalize-hook
          #'lzy/org-todo-sidebar--group-by-ancestor-path
          -50)
```

The `-50` depth ensures grouping runs before the (default-depth) pruning hook. Verify by inspecting `org-agenda-finalize-hook` after load if in doubt:

Run: `emacs -Q --batch -L modules -l lzy-org-sidebar -l lzy-org -eval '(message "%S" org-agenda-finalize-hook)'`
Expected: the grouping function appears before the pruning function in the list.

(`lzy-org.el` may not load cleanly in `-Q` because it pulls in other deps. If so, skip the hook-order verification and rely on the e2e test in Task 6 to catch ordering bugs.)

**Step 3: Byte-compile**

Run: `emacs -Q --batch -L modules -f batch-byte-compile modules/lzy-org-sidebar.el`
Expected: no new warnings.

**Step 4: Commit**

```bash
git add modules/lzy-org-sidebar.el modules/lzy-org.el
git commit -m "lzy-org-sidebar: group leaves by ancestor path in finalize hook"
```

---

## Task 6: E2E tests for the grouped-path rendering

**Files:**
- Modify: `test/lzy-org/test-sidebar-e2e.el`

**Step 1: Add a second fixture builder + grouped-path test**

Append to `test/lzy-org/test-sidebar-e2e.el`, **before** the trailing `(provide 'test-sidebar-e2e)`:

```elisp
(defun t/e2e-make-grouped-fixture-file ()
  "Write a temp org file exercising the grouped-path rendering."
  (let ((tmp (make-temp-file "sidebar-e2e-grouped-" nil ".org")))
    (with-temp-file tmp
      (insert
       (concat
        ;; Depth-1 leaf -- no path-header, no indent.
        "* TODO Top-only :REFILE:\n"
        ;; Two siblings under one parent -- one path-header, two indented leaves.
        "* Project Alpha\n"
        "** TODO Alpha-1 :REFILE:\n"
        "** TODO Alpha-2 :REFILE:\n"
        ;; Depth-3 -- path-header is two segments.
        "* Project Beta\n"
        "** Phase one\n"
        "*** TODO Beta-1-1 :REFILE:\n"
        ;; Parent that is itself a qualifying TODO with a qualifying child.
        ;; Parent shows under its own path (depth-1, no header); child shows
        ;; under a path that includes the parent's title.
        "* TODO Gamma :REFILE:\n"
        "** TODO Gamma-child :REFILE:\n")))
    tmp))

(defun t/e2e-section-lines (section-header)
  "Return the list of lines (as plain strings, no properties) inside
SECTION-HEADER's body, in buffer order."
  (let ((bounds (t/e2e-section-bounds section-header)))
    (when bounds
      (save-excursion
        (goto-char (car bounds))
        (let (lines)
          (while (< (point) (cdr bounds))
            (push (buffer-substring-no-properties
                   (line-beginning-position) (line-end-position))
                  lines)
            (forward-line 1))
          (nreverse lines))))))

(ert-deftest e2e-grouped-paths-rendering ()
  (let ((tmp (t/e2e-make-grouped-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer org-agenda-buffer-name)
            (let ((lines (t/e2e-section-lines "Refile")))
              (should lines)
              ;; The depth-1 leaves "Top-only" and "Gamma" appear flush.
              ;; The depth-2 siblings appear under one "Project Alpha" header.
              ;; The depth-3 leaf appears under a "Project Beta/Phase one" header.
              ;; The grandchild appears under a "Gamma" header.
              ;; Order: depth-1 leaves and headers reflect outline order.
              (let ((flat (mapconcat (lambda (s) (concat ">" s "<\n"))
                                     lines "")))
                ;; Top-only -- flush, no leading whitespace before the label.
                (should (string-match-p "^>[^ ]*Top-only<$" flat))
                ;; Path-header for Alpha appears once.
                (should (string-match-p "^>Project Alpha<$" flat))
                ;; Two indented Alpha children, in order.
                (let ((alpha-1 (cl-position-if
                                (lambda (l) (string-match-p "Alpha-1" l)) lines))
                      (alpha-2 (cl-position-if
                                (lambda (l) (string-match-p "Alpha-2" l)) lines))
                      (alpha-h (cl-position-if
                                (lambda (l) (string-equal l "Project Alpha"))
                                lines)))
                  (should alpha-h)
                  (should alpha-1)
                  (should alpha-2)
                  (should (< alpha-h alpha-1))
                  (should (< alpha-1 alpha-2))
                  ;; Children carry a 2-space indent prefix.
                  (should (string-match-p "^  " (nth alpha-1 lines)))
                  (should (string-match-p "^  " (nth alpha-2 lines))))
                ;; Depth-3 header.
                (should (string-match-p "^>Project Beta/Phase one<$" flat))
                ;; Gamma appears both as flush leaf and as header for its child.
                (let ((gamma-leaf (cl-position-if
                                   (lambda (l)
                                     (and (string-match-p "Gamma" l)
                                          (not (string-match-p "Gamma-child" l))
                                          (not (string-equal l "Gamma"))))
                                   lines))
                      (gamma-hdr (cl-position-if
                                  (lambda (l) (string-equal l "Gamma"))
                                  lines))
                      (gamma-child (cl-position-if
                                    (lambda (l)
                                      (string-match-p "Gamma-child" l))
                                    lines)))
                  (should gamma-leaf)
                  (should gamma-hdr)
                  (should gamma-child)
                  (should (< gamma-hdr gamma-child))
                  (should (string-match-p "^  " (nth gamma-child lines))))))))
      (delete-file tmp))))

(ert-deftest e2e-grouped-path-header-has-parent-marker ()
  "RET on a path-header line must jump to the immediate parent heading
(the LCA of the grouped leaves)."
  (let ((tmp (t/e2e-make-grouped-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer org-agenda-buffer-name)
            (goto-char (point-min))
            (should (re-search-forward "^Project Alpha$" nil t))
            (forward-line 0)
            (let ((m (get-text-property (point) 'org-hd-marker)))
              (should (markerp m))
              (with-current-buffer (marker-buffer m)
                (save-excursion
                  (goto-char m)
                  (should (looking-at-p "^\\* Project Alpha")))))))
      (delete-file tmp))))
```

`cl-position-if` is from `cl-lib`; add `(require 'cl-lib)` near the
existing `(require 'ert)` if not already present in the file.

**Step 2: Run the e2e tests, expect green**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-e2e.el -f ert-run-tests-batch-and-exit`

Expected: 3 passed, 0 failed (the original `e2e-fixtures-land-in-expected-sections` plus the two new ones).

If `e2e-grouped-paths-rendering` fails because the agenda finalize hook isn't running in batch mode, ensure the test's `t/e2e-run-agenda` does not let-bind `org-agenda-buffer-name` differently — it uses the default `"*Org Agenda*"`. Update the grouping function's gating to match by adding a second acceptable buffer name, OR (preferred) update the test to let-bind `org-agenda-buffer-name` to `lzy/org-todo-sidebar-buffer-name` before calling `(org-agenda nil "i")`. Choose the test-only fix:

```elisp
;; In t/e2e-run-agenda, change the final (org-agenda nil "i") line to:
  (let ((org-agenda-buffer-name lzy/org-todo-sidebar-buffer-name))
    (org-agenda nil "i")))
```

and update the few callers in the existing test that do
`(get-buffer org-agenda-buffer-name)` to use
`lzy/org-todo-sidebar-buffer-name` instead.

**Step 3: Run the full test suite**

Run: `emacs -Q --batch -L modules -L test/lzy-org -l ert -l test-sidebar-classify.el -l test-sidebar-at-point.el -l test-sidebar-prefix.el -l test-sidebar-keep-or-ancestor.el -l test-sidebar-ancestor-titles.el -l test-sidebar-e2e.el -f ert-run-tests-batch-and-exit`

Expected: all green.

**Step 4: Commit**

```bash
git add test/lzy-org/test-sidebar-e2e.el
git commit -m "lzy-org-sidebar: e2e tests for grouped-path sidebar rendering"
```

---

## Task 7: Manual smoke test

**Step 1: Reload Emacs and open the sidebar**

In a running Emacs (or `emacs -Q -l init.el`), enable `lzy/org-todo-sidebar-mode` and run `M-x lzy/org-todo-sidebar-show`.

**Step 2: Verify visually**

Look at a section with nested TODOs (Refile or Overdue are good candidates). Confirm:
- Sibling TODOs sharing a parent appear under one `Parent/...` line.
- Depth-1 TODOs appear flush, no path-header.
- The path-header line is rendered in `shadow` (or the secondary structure face if Org provides it).
- RET on a path-header jumps to the parent heading in the source file.
- RET on a leaf still jumps to that leaf.

**Step 3: Verify refresh**

Edit and save a TODO in a source org file. Confirm the sidebar refreshes (via the existing after-save hook) and the grouping still looks right.

**Step 4: Done.** No commit; this is a manual verification step.

---

## Notes for the executor

- **No file outside `modules/` and `test/lzy-org/` should be touched.**
- If a test fails for a reason that looks like an environment issue (e.g., `org-mode` version skew on `org-get-heading` arg count), stop and surface the failure; do not paper over.
- Keep commits small and self-contained per task. If a task requires more than ~80 lines of diff, split it.
- `lzy/keep-todo-or-ancestor-for-section` is gone after Task 2. No alias kept — there's a single caller and we update it in lockstep.
