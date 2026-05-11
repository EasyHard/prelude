# Todo Sidebar Redesign Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Replace the 3-block (Refile/Todos/Hold) ORG Todo sidebar with an 11-section view (Refile, Today, Overdue, Todos, Deadline week/month, Sched week/month, Next-3mo, Far-future, Hold) driven by a shared classifier.

**Architecture:** A pure classifier function `lzy/sidebar-classify` is the single source of truth. A point-adapter wraps it for org headings. A generalized skip-function keeps headings that classify into a target keyset (or have a descendant that does), so each agenda block keeps its TODOs plus their parent-context lines. A prefix function emits the per-section label (`[Nd]`, `[MM-DD]`, `[HH:MM]`, `[d]`/`[s]`) on leaves, blank on parent-context lines. The 11 blocks are wired into `org-agenda-custom-commands` `"i"`; the existing sidebar window/refresh machinery is untouched.

**Tech Stack:** Emacs Lisp, ERT for unit tests, org-mode agenda.

**Reference:** Design doc at `docs/plans/2026-05-11-todo-sidebar-redesign-design.md`.

---

## Test running convention

Tests are ERT files under `test/lzy-org/`. Run a single test file from the repo root:

```bash
emacs -Q --batch \
  -L modules \
  -L test \
  -l test/lzy-org/<test-file>.el \
  -f ert-run-tests-batch-and-exit
```

Existing example: `test/lzy-org-agent/test-marker-lookup.el`. The classifier is pure (no org dependency), so its tests load only `modules/lzy-org-sidebar-classify.el` and run fast. Adapter/predicate/prefix tests use temp org files via `with-temp-buffer` / `make-temp-file`.

---

### Task 1: Pure classifier in its own module

Carve the rules into a tiny file with no org dependency so it can be unit-tested cheaply.

**Files:**
- Create: `modules/lzy-org-sidebar-classify.el`
- Create: `test/lzy-org/test-sidebar-classify.el`

**Step 1: Write the failing tests**

```elisp
;;; test/lzy-org/test-sidebar-classify.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-sidebar-classify)

;; All days are absolute integer days (as from `time-to-days`).
(defconst t-today 739000)

(ert-deftest classify-not-active-todo ()
  (should (eq :none (lzy/sidebar-classify nil  nil nil nil t-today)))
  (should (eq :none (lzy/sidebar-classify "DONE" nil nil nil t-today))))

(ert-deftest classify-refile-wins ()
  (should (eq :refile
              (lzy/sidebar-classify "TODO" '("REFILE")
                                    (1+ t-today) (1+ t-today) t-today)))
  ;; REFILE beats HOLD too.
  (should (eq :refile
              (lzy/sidebar-classify "HOLD" '("REFILE") nil nil t-today))))

(ert-deftest classify-hold-wins-over-time ()
  (should (eq :hold
              (lzy/sidebar-classify "HOLD" nil
                                    (- t-today 3) (1+ t-today) t-today))))

(ert-deftest classify-today-beats-overdue-deadline ()
  ;; SCHEDULED today + DEADLINE in past -> :today (today rule before overdue).
  (should (eq :today
              (lzy/sidebar-classify "TODO" nil
                                    (- t-today 2) t-today t-today))))

(ert-deftest classify-overdue-deadline ()
  (should (eq :overdue-deadline
              (lzy/sidebar-classify "TODO" nil
                                    (- t-today 1) nil t-today))))

(ert-deftest classify-overdue-sched ()
  (should (eq :overdue-sched
              (lzy/sidebar-classify "TODO" nil
                                    nil (- t-today 1) t-today))))

(ert-deftest classify-todos-when-no-dates ()
  (should (eq :todos
              (lzy/sidebar-classify "TODO" nil nil nil t-today))))

(ert-deftest classify-deadline-week ()
  (should (eq :deadline-week
              (lzy/sidebar-classify "TODO" nil (+ t-today 1) nil t-today)))
  (should (eq :deadline-week
              (lzy/sidebar-classify "TODO" nil (+ t-today 7) nil t-today))))

(ert-deftest classify-deadline-month ()
  (should (eq :deadline-month
              (lzy/sidebar-classify "TODO" nil (+ t-today 8) nil t-today)))
  (should (eq :deadline-month
              (lzy/sidebar-classify "TODO" nil (+ t-today 28) nil t-today))))

(ert-deftest classify-sched-week-after-deadline-not-applicable ()
  ;; No deadline, sched in week -> :sched-week.
  (should (eq :sched-week
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 3) t-today))))

(ert-deftest classify-sched-month ()
  (should (eq :sched-month
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 20) t-today))))

(ert-deftest classify-deadline-wins-over-sched-same-window ()
  ;; DEADLINE in 3d, SCHEDULED in 2d -> :deadline-week (rule order).
  (should (eq :deadline-week
              (lzy/sidebar-classify "TODO" nil (+ t-today 3) (+ t-today 2)
                                    t-today))))

(ert-deftest classify-next-3mo-by-deadline ()
  (should (eq :next-3mo
              (lzy/sidebar-classify "TODO" nil (+ t-today 60) nil t-today))))

(ert-deftest classify-next-3mo-by-sched ()
  (should (eq :next-3mo
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 60) t-today))))

(ert-deftest classify-far-future ()
  (should (eq :far-future
              (lzy/sidebar-classify "TODO" nil (+ t-today 200) nil t-today)))
  (should (eq :far-future
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 200) t-today))))
```

**Step 2: Run, expect failure**

```bash
emacs -Q --batch -L modules -L test -l test/lzy-org/test-sidebar-classify.el \
  -f ert-run-tests-batch-and-exit
```

Expected: cannot load `lzy-org-sidebar-classify`.

**Step 3: Implement the classifier**

```elisp
;;; modules/lzy-org-sidebar-classify.el -*- lexical-binding: t -*-
;; Pure classifier for the ORG Todo sidebar. No org dependency.

(defconst lzy/sidebar--active-todo-kws '("TODO" "NEXT")
  "Keywords that count as an active TODO for the sidebar.
Mirrors the active part of `org-todo-keywords' set in lzy-org.el.
Update both places if the keyword set changes.")

(defun lzy/sidebar-classify (kw tags sched dead today)
  "Classify a heading into a sidebar section key.

KW is the TODO keyword string (or nil). TAGS is a list of tag
strings. SCHED and DEAD are absolute integer days (as from
`time-to-days') or nil. TODAY is the absolute integer day for
today's date.

Returns one of :refile :hold :today :overdue-deadline :overdue-sched
:todos :deadline-week :deadline-month :sched-week :sched-month
:next-3mo :far-future :none."
  (cond
   ((not (member kw lzy/sidebar--active-todo-kws)) :none)
   ((member "REFILE" tags) :refile)
   ((equal kw "HOLD") :hold)
   ((and sched (= sched today)) :today)
   ((and dead (< dead today)) :overdue-deadline)
   ((and sched (< sched today)) :overdue-sched)
   ((and (null dead) (null sched)) :todos)
   ((and dead (<= (- dead today) 7) (> (- dead today) 0)) :deadline-week)
   ((and dead (<= (- dead today) 28) (> (- dead today) 7)) :deadline-month)
   ((and sched (<= (- sched today) 7) (> (- sched today) 0)) :sched-week)
   ((and sched (<= (- sched today) 28) (> (- sched today) 7)) :sched-month)
   ((let ((d (cond ((and dead sched) (min (- dead today) (- sched today)))
                   (dead (- dead today))
                   (sched (- sched today)))))
      (and d (>= d 0) (<= d 90)))
    :next-3mo)
   ((or dead sched) :far-future)
   (t :none)))

(provide 'lzy-org-sidebar-classify)
```

Note: HOLD is also a member of `org-todo-keywords` in this config but is not in `lzy/sidebar--active-todo-kws` — the rule order handles HOLD via the second cond clause (REFILE wins over HOLD; HOLD then matches its own clause before the "active TODO" gate would reject it). To make the cond consistent regardless of clause order, we *do* allow HOLD through the gate. Reword the first clause:

```elisp
((not (or (member kw lzy/sidebar--active-todo-kws)
          (equal kw "HOLD")
          (member "REFILE" tags)))
 :none)
```

That way `:none` is only emitted for DONE/CANCELLED/non-TODO. Make sure tests pass.

**Step 4: Run, expect pass**

```bash
emacs -Q --batch -L modules -L test -l test/lzy-org/test-sidebar-classify.el \
  -f ert-run-tests-batch-and-exit
```

Expected: all tests pass.

**Step 5: Commit**

```bash
git add modules/lzy-org-sidebar-classify.el test/lzy-org/test-sidebar-classify.el
git commit -m "lzy-org-sidebar: add pure classifier with ERT coverage"
```

---

### Task 2: `lzy/sidebar--classify-at-point` adapter

Reads kw/tags/SCHEDULED/DEADLINE at a heading and calls the pure classifier.

**Files:**
- Modify: `modules/lzy-org.el` — add new helper near `lzy/keep-todo-or-ancestor` (~line 473).
- Create: `test/lzy-org/test-sidebar-at-point.el`

**Step 1: Write the failing test**

```elisp
;;; test/lzy-org/test-sidebar-at-point.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar-classify)
;; The adapter lives in lzy-org.el. We require only the function symbol via
;; autoload; for the test we load the file directly to avoid pulling all of
;; lzy-org's transitive deps. If that proves brittle, fall back to a small
;; lzy-org-sidebar.el module that holds adapter + predicate + prefix.

(defun t/sidebar-at-point (org-text)
  "Insert ORG-TEXT in a temp buffer, position at first heading,
return classify-at-point result."
  (with-temp-buffer
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (org-back-to-heading t)
    (let ((today (time-to-days nil)))
      (lzy/sidebar--classify-at-point today))))

(ert-deftest at-point-classifies-refile ()
  (should (eq :refile
              (t/sidebar-at-point "* TODO Foo :REFILE:\n"))))

(ert-deftest at-point-classifies-todos ()
  (should (eq :todos
              (t/sidebar-at-point "* TODO Foo\n"))))

(ert-deftest at-point-classifies-today ()
  (let* ((today (format-time-string "%Y-%m-%d"))
         (text (format "* TODO Foo\nSCHEDULED: <%s>\n" today)))
    (should (eq :today (t/sidebar-at-point text)))))

(ert-deftest at-point-classifies-hold ()
  (should (eq :hold
              (t/sidebar-at-point "* HOLD Foo\n"))))

(ert-deftest at-point-rejects-done ()
  (should (eq :none
              (t/sidebar-at-point "* DONE Foo\n"))))
```

**Step 2: Run, expect failure**

```bash
emacs -Q --batch -L modules -L test -l test/lzy-org/test-sidebar-at-point.el \
  -f ert-run-tests-batch-and-exit
```

Expected: `Symbol's function definition is void: lzy/sidebar--classify-at-point`.

If the test runner fails on loading `lzy-org` (heavy deps), restructure: move the adapter into a new file `modules/lzy-org-sidebar.el` (require'd from `lzy-org.el`). Tests then `(require 'lzy-org-sidebar)` and pull only org + the classifier. Prefer this if loading is messy.

**Step 3: Implement the adapter**

Add to `modules/lzy-org.el` (or `modules/lzy-org-sidebar.el` if extracted) before the agenda custom-commands block:

```elisp
(require 'lzy-org-sidebar-classify)

(defun lzy/sidebar--parse-date (s)
  "Parse an org SCHEDULED/DEADLINE timestamp string S to absolute days.
Returns nil if S is nil."
  (when s
    (org-time-string-to-absolute s)))

(defun lzy/sidebar--scheduled-time-at-point ()
  "Return (HH . MM) if SCHEDULED at point has a time component, else nil."
  (let ((s (org-entry-get nil "SCHEDULED")))
    (when (and s (string-match "[0-9]\\{2\\}:[0-9]\\{2\\}" s))
      (let ((tm (match-string 0 s)))
        (cons (string-to-number (substring tm 0 2))
              (string-to-number (substring tm 3 5)))))))

(defun lzy/sidebar--classify-at-point (today)
  "Classify the org heading at point. TODAY is `(time-to-days nil)'."
  (let* ((kw    (org-get-todo-state))
         (tags  (org-get-tags))
         (sched (lzy/sidebar--parse-date (org-entry-get nil "SCHEDULED")))
         (dead  (lzy/sidebar--parse-date (org-entry-get nil "DEADLINE"))))
    (lzy/sidebar-classify kw tags sched dead today)))
```

**Step 4: Run, expect pass**

```bash
emacs -Q --batch -L modules -L test -l test/lzy-org/test-sidebar-at-point.el \
  -f ert-run-tests-batch-and-exit
```

Expected: all tests pass.

**Step 5: Commit**

```bash
git add modules/lzy-org.el test/lzy-org/test-sidebar-at-point.el
git commit -m "lzy-org-sidebar: add classify-at-point adapter"
```

---

### Task 3: Generalized keep-or-ancestor skip-function

`lzy/keep-todo-or-ancestor-for-section` — keeps the heading if it (or any descendant) classifies into the target keyset.

**Files:**
- Modify: `modules/lzy-org.el` — add new helper after the adapter, leave existing `lzy/keep-todo-or-ancestor` in place for now (removed in Task 6).
- Create: `test/lzy-org/test-sidebar-keep-or-ancestor.el`

**Step 1: Write the failing test**

```elisp
;;; test/lzy-org/test-sidebar-keep-or-ancestor.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar-classify)

(defun t/skip-result (org-text headline-search keyset)
  "Position point at heading matching HEADLINE-SEARCH in ORG-TEXT,
call the skip-function with KEYSET. Returns nil (keep) or a position
\(skip-end). We just care about nil-vs-non-nil."
  (with-temp-buffer
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward headline-search)
    (org-back-to-heading t)
    (let ((today (time-to-days nil)))
      (lzy/keep-todo-or-ancestor-for-section keyset today))))

(ert-deftest keep-when-self-matches ()
  (should (null (t/skip-result
                 "* TODO Foo :REFILE:\n"
                 "Foo" '(:refile)))))

(ert-deftest skip-when-no-self-or-descendant-matches ()
  (should (t/skip-result
           "* TODO Foo\n"  ; classifies as :todos
           "Foo" '(:refile))))

(ert-deftest keep-parent-when-descendant-matches ()
  ;; Parent has no REFILE; child does. Parent must be kept as context.
  (should (null (t/skip-result
                 (concat "* Project\n"
                         "** TODO Sub :REFILE:\n")
                 "Project" '(:refile)))))

(ert-deftest overdue-keyset-keeps-either-flavor ()
  (let* ((yesterday (format-time-string "%Y-%m-%d"
                                        (time-subtract nil (days-to-time 1)))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nDEADLINE: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nSCHEDULED: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))))
```

**Step 2: Run, expect failure**

Same harness as Task 2. Expect missing function.

**Step 3: Implement**

Add to `modules/lzy-org.el`:

```elisp
(defun lzy/keep-todo-or-ancestor-for-section (keyset today)
  "Skip-function builder: keep heading if it or a descendant classifies
into KEYSET. TODAY is `(time-to-days nil)'.

Returns nil to keep the heading, or `subtree-end' to skip the whole subtree
\(standard agenda skip-function contract)."
  (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
         (self-key    (lzy/sidebar--classify-at-point today))
         (matches-self (memq self-key keyset))
         (matches-descendant
          (unless matches-self
            (save-excursion
              (forward-line 1)
              (let ((found nil))
                (while (and (not found)
                            (< (point) subtree-end)
                            (re-search-forward org-heading-regexp subtree-end t))
                  (save-excursion
                    (org-back-to-heading t)
                    (when (memq (lzy/sidebar--classify-at-point today) keyset)
                      (setq found t))))
                found)))))
    (if (or matches-self matches-descendant) nil subtree-end)))
```

**Step 4: Run, expect pass**

**Step 5: Commit**

```bash
git add modules/lzy-org.el test/lzy-org/test-sidebar-keep-or-ancestor.el
git commit -m "lzy-org-sidebar: add keep-or-ancestor-for-section predicate"
```

---

### Task 4: Prefix function

`lzy/sidebar-prefix` emits the per-line label and indent.

**Files:**
- Modify: `modules/lzy-org.el` — add `lzy/sidebar-prefix` and the dynamic variable `lzy/sidebar--current-keyset`.
- Create: `test/lzy-org/test-sidebar-prefix.el`

**Step 1: Write the failing test**

```elisp
;;; test/lzy-org/test-sidebar-prefix.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar-classify)

(defun t/prefix-at (org-text headline-search keyset)
  (with-temp-buffer
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward headline-search)
    (org-back-to-heading t)
    (let ((lzy/sidebar--current-keyset keyset)
          (lzy/sidebar--current-today  (time-to-days nil)))
      (lzy/sidebar-prefix))))

(ert-deftest prefix-leaf-todos-no-label ()
  ;; "Todos" section: no label, just indent. Level-1 heading -> empty indent.
  (should (equal "" (t/prefix-at "* TODO Foo\n" "Foo" '(:todos)))))

(ert-deftest prefix-parent-context-no-label ()
  ;; Parent line in a Refile section: classification is :todos, keyset
  ;; is :refile -> parent-context -> empty (no label).
  (should (equal ""
                 (t/prefix-at
                  (concat "* Parent\n"
                          "** TODO Sub :REFILE:\n")
                  "Parent" '(:refile)))))

(ert-deftest prefix-deadline-week-shows-days ()
  (let* ((day (format-time-string "%Y-%m-%d"
                                  (time-add nil (days-to-time 3)))))
    (should (equal "[3d] "
                   (t/prefix-at
                    (format "* TODO Foo\nDEADLINE: <%s>\n" day)
                    "Foo" '(:deadline-week))))))

(ert-deftest prefix-today-with-time-shows-hhmm ()
  (let* ((day (format-time-string "%Y-%m-%d")))
    (should (equal "[14:30] "
                   (t/prefix-at
                    (format "* TODO Foo\nSCHEDULED: <%s 14:30>\n" day)
                    "Foo" '(:today))))))

(ert-deftest prefix-today-without-time-no-label ()
  (let* ((day (format-time-string "%Y-%m-%d")))
    (should (equal ""
                   (t/prefix-at
                    (format "* TODO Foo\nSCHEDULED: <%s>\n" day)
                    "Foo" '(:today))))))

(ert-deftest prefix-overdue-deadline-shows-d ()
  (let* ((day (format-time-string "%Y-%m-%d"
                                  (time-subtract nil (days-to-time 2)))))
    (should (equal "[d] "
                   (t/prefix-at
                    (format "* TODO Foo\nDEADLINE: <%s>\n" day)
                    "Foo" '(:overdue-deadline :overdue-sched))))))

(ert-deftest prefix-next-3mo-shows-mm-dd ()
  (let* ((target (time-add nil (days-to-time 60)))
         (day    (format-time-string "%Y-%m-%d" target))
         (mmdd   (format-time-string "%m-%d" target)))
    (should (equal (format "[%s] " mmdd)
                   (t/prefix-at
                    (format "* TODO Foo\nDEADLINE: <%s>\n" day)
                    "Foo" '(:next-3mo))))))
```

Note: indent is the empty string for level-1 headings (`make-string 0 ?\s`), so tests at level 1 isolate the label cleanly. The label is followed by a single space.

**Step 2: Run, expect failure**

**Step 3: Implement**

```elisp
(defvar lzy/sidebar--current-keyset nil
  "Section keyset for the agenda block currently being rendered.
Bound dynamically by each block's skip-function and read by
`lzy/sidebar-prefix' to decide leaf-vs-context for the prefix label.")

(defvar lzy/sidebar--current-today nil
  "Absolute integer day for today, bound for the duration of one
agenda-redo pass. Avoids recomputing per line.")

(defun lzy/sidebar--qualifying-date (key today)
  "Return absolute day for the date that drove classification KEY at point."
  (let ((sched (lzy/sidebar--parse-date (org-entry-get nil "SCHEDULED")))
        (dead  (lzy/sidebar--parse-date (org-entry-get nil "DEADLINE"))))
    (pcase key
      ((or :deadline-week :deadline-month) dead)
      ((or :sched-week :sched-month)        sched)
      (:next-3mo
       (cond ((and dead sched) (if (<= dead sched) dead sched))
             (dead) (sched)))
      (:far-future
       (cond ((and dead sched) (if (<= dead sched) dead sched))
             (dead) (sched)))
      (_ nil))))

(defun lzy/sidebar-prefix ()
  "Prefix string for the sidebar agenda line at point.
Shape: \"<indent><label> \" for leaves, \"<indent>\" for parent-context."
  (let* ((today (or lzy/sidebar--current-today (time-to-days nil)))
         (key   (lzy/sidebar--classify-at-point today))
         (indent (lzy/agenda-level-indent))
         (label
          (and (memq key lzy/sidebar--current-keyset)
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
                  (let ((d (lzy/sidebar--qualifying-date key today)))
                    (format "[%dd]" (- d today))))
                 ((or :next-3mo :far-future)
                  (let* ((d (lzy/sidebar--qualifying-date key today))
                         (tm (org-time-from-absolute d)))
                    (format-time-string "[%m-%d]" tm)))
                 (_ "")))))
    (if (and label (not (string-empty-p label)))
        (concat indent label " ")
      indent)))
```

**Step 4: Run, expect pass**

**Step 5: Commit**

```bash
git add modules/lzy-org.el test/lzy-org/test-sidebar-prefix.el
git commit -m "lzy-org-sidebar: add prefix function for section labels"
```

---

### Task 5: Wire 11-block `"i"` agenda command

Replace the current 3-block `"i"` entry. Bind `lzy/sidebar--current-keyset` and `lzy/sidebar--current-today` inside each block's skip-function so the prefix function sees them.

**Files:**
- Modify: `modules/lzy-org.el:502-539` — replace the `"i"` entry.

**Step 1: Replace the `"i"` agenda definition**

```elisp
("i" "TODO sidebar with 11 sections"
 ,(let ((mkblock
         (lambda (header keyset)
           `(tags "LEVEL>0"
                  ((org-agenda-overriding-header ,header)
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format
                    '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda ()
                      (let ((lzy/sidebar--current-keyset ',keyset)
                            (lzy/sidebar--current-today  (time-to-days nil)))
                        (lzy/keep-todo-or-ancestor-for-section
                         ',keyset lzy/sidebar--current-today)))))))))
    `(,(funcall mkblock "Refile"                              '(:refile))
      ,(funcall mkblock "Scheduled today"                     '(:today))
      ,(funcall mkblock "Overdue"
                '(:overdue-deadline :overdue-sched))
      ,(funcall mkblock "Todos"                               '(:todos))
      ,(funcall mkblock "Deadline this week"                  '(:deadline-week))
      ,(funcall mkblock "Deadline this month"                 '(:deadline-month))
      ,(funcall mkblock "Scheduled this week"                 '(:sched-week))
      ,(funcall mkblock "Scheduled this month"                '(:sched-month))
      ,(funcall mkblock "Deadline/Scheduled in next 3 months" '(:next-3mo))
      ,(funcall mkblock "Far future"                          '(:far-future))
      ,(funcall mkblock "Hold"                                '(:hold)))))
```

Note: `lzy/sidebar--current-keyset` is bound *inside* the skip-function lambda, then read by the prefix function via the agenda redraw pipeline. In org-agenda, both the skip-function and the prefix function are evaluated within the agenda's `org-agenda-get-tags` loop in the same dynamic scope, so the let-binding survives across calls during one block render. Verify by inspection during manual testing (Task 7); if the let-binding is too narrow, hoist the binding outside the agenda command — set it from a `:after-skip` hook or directly mutate the variable and reset in `org-agenda-finalize-hook`. This is the one place the design touches Emacs internals; budget time for a small adjustment.

**Step 2: Smoke-test manually**

Run Emacs interactively, evaluate the modified `lzy-org.el`, then `C-c a i`. Confirm:
- 11 section headers appear in order.
- Each section's TODOs land in the right section.
- Parents-of-TODOs appear as indent-only context lines.
- Labels render correctly: `[3d]`, `[14:30]`, `[06-12]`, `[d]`, `[s]`.

**Step 3: Commit**

```bash
git add modules/lzy-org.el
git commit -m "lzy-org-sidebar: 11-section i agenda view"
```

---

### Task 6: Generalize empty-section pruning + drop old helpers

Drop the `targets` whitelist in `lzy/org-todo-sidebar--hide-empty-blocks` so every empty block is pruned. Remove the old `lzy/keep-todo-or-ancestor` (no remaining callers).

**Files:**
- Modify: `modules/lzy-org.el:570-609` — `lzy/org-todo-sidebar--hide-empty-blocks`.
- Modify: `modules/lzy-org.el:473-494` — delete `lzy/keep-todo-or-ancestor` and `lzy/active-todo-p` if unused elsewhere.

**Step 1: Update prune function**

Remove the `targets` variable and the `(member header-text targets)` check; the condition becomes only `(lzy/org-todo-sidebar--block-empty-p body-start next-start)`.

**Step 2: Drop old helpers**

`grep -n "lzy/keep-todo-or-ancestor\b\|lzy/active-todo-p" modules/` — should return only the definition sites. Delete them.

**Step 3: Manually re-test**

Open the sidebar; confirm all empty sections vanish, populated ones render.

**Step 4: Commit**

```bash
git add modules/lzy-org.el
git commit -m "lzy-org-sidebar: prune all empty sections, drop old helpers"
```

---

### Task 7: End-to-end verification

**Step 1: Reload and exercise**

Restart Emacs (or `emacs-lisp-mode` re-eval each modified file). Open an org file with a mix of:
- A REFILE-tagged TODO.
- A HOLD-state heading.
- A SCHEDULED-today TODO with and without time.
- A deadline-overdue TODO.
- A scheduled-overdue TODO.
- A TODO with no dates.
- A TODO with deadline +3d.
- A TODO with deadline +20d.
- A TODO with scheduled +3d.
- A TODO with deadline +60d.
- A TODO with scheduled +200d.
- Nested project containing TODOs from multiple sections.

Toggle sidebar (`S-<f7>`), focus (`<f7>`), refresh (save the file). Verify each item lands in the expected section with the expected prefix label. Verify the parent-as-context line repeats in every section where its descendants live, with no label.

**Step 2: Run full ERT suite**

```bash
for f in test/lzy-org/test-sidebar-*.el; do
  emacs -Q --batch -L modules -L test -l "$f" -f ert-run-tests-batch-and-exit
done
```

Expected: all tests pass.

**Step 3: Final commit (if any clean-up surfaced)**

If manual verification exposes an issue, fix and commit. Otherwise no commit needed.
