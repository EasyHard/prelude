# Org schedule/deadline timezone support — Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Accept timezone tokens (PT, MT, UTC+8, etc.) in org schedule/deadline input, strip them before org parses the timestamp, and persist them as item properties — all guarded by a single toggle.

**Architecture:** New module `modules/lzy-org-timezone.el` loaded from `lzy-org.el`. Pure parser function isolated for unit tests. `:filter-args` advice on `org-read-date-analyze` strips TZ tokens during the schedule/deadline dynamic scope (preserving the mini-buffer preview). `:around` advice on `org-schedule` and `org-deadline` sets the dynamic scope and writes `SCHEDULED_TZ` / `DEADLINE_TZ` properties.

**Tech Stack:** Emacs Lisp, Org mode, ERT (built-in test framework).

**Design doc:** `docs/plans/2026-05-13-org-timezone-design.md`

---

## Task 1: Scaffold the module with the master guard and configuration

**Files:**
- Create: `modules/lzy-org-timezone.el`
- Modify: `modules/lzy-org.el` (add `(require 'lzy-org-timezone)` after `lzy-org-agent`, around line 2783)

**Step 1: Create the module skeleton**

Create `modules/lzy-org-timezone.el` with this content:

```elisp
;;; lzy-org-timezone.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; Timezone support for org schedule/deadline input.
;; Parses a TZ token (PT, MT, UTC+N, etc.) from the start or end of the
;; user's input, strips it before org parses the timestamp, and persists
;; it as SCHEDULED_TZ / DEADLINE_TZ on the item.
;;
;; Entire feature is guarded by `lzy/org-tz-feature-enabled'.
;;;;;;;;;;;;;;;;;

;;; Code:

(require 'org)

(defgroup lzy/org-tz nil
  "Timezone support for org schedule/deadline."
  :group 'org)

(defvar lzy/org-tz-feature-enabled t
  "When non-nil, parse TZ tokens from schedule/deadline input and persist
them as SCHEDULED_TZ / DEADLINE_TZ properties. When nil, all advice
short-circuits to the original org behavior.")

(defvar lzy/org-tz-alist
  '(("PT"  . "America/Los_Angeles")
    ("PST" . "America/Los_Angeles")
    ("PDT" . "America/Los_Angeles")
    ("MT"  . "America/Denver")
    ("MST" . "America/Denver")
    ("MDT" . "America/Denver")
    ("CT"  . "America/Chicago")
    ("CST" . "America/Chicago")
    ("CDT" . "America/Chicago")
    ("ET"  . "America/New_York")
    ("EST" . "America/New_York")
    ("EDT" . "America/New_York")
    ("UTC" . "UTC")
    ("GMT" . "UTC"))
  "Alist mapping TZ abbreviation to canonical IANA name.
Extend to add JST, CET, etc. Matching is case-sensitive and longest-first
so PST is preferred over PT.")

(defvar lzy/org-tz-default-preference '("PT" "MT" "CT" "ET")
  "Preferred short-form tokens when no TZ is supplied in user input.
Searched in order; first whose canonical name matches the system local TZ
wins. Falls back to a computed UTC+N token if no preference matches.")

(provide 'lzy-org-timezone)
;;; lzy-org-timezone.el ends here
```

**Step 2: Wire it into the org init path**

In `modules/lzy-org.el`, after the existing `(require 'lzy-org-agent)` on line 2783, add:

```elisp
(require 'lzy-org-timezone)
```

**Step 3: Verify byte-compile cleanly**

Run:

```bash
emacs -Q -batch \
  -L /Users/zhiyouliu/.emacs.d/modules \
  -f batch-byte-compile /Users/zhiyouliu/.emacs.d/modules/lzy-org-timezone.el
```

Expected: produces `modules/lzy-org-timezone.elc` with no errors. Warnings about unused variables are acceptable at this stage.

**Step 4: Commit**

```bash
git add modules/lzy-org-timezone.el modules/lzy-org.el
git commit -m "lzy-org-timezone: scaffold module with config vars and master guard"
```

---

## Task 2: TDD — TZ token parser

The parser is pure, so we test it in isolation before wiring any advice.

**Files:**
- Create: `tests/lzy-org-timezone-tests.el`
- Modify: `modules/lzy-org-timezone.el` (add parser)

**Step 1: Write failing tests**

Create `tests/lzy-org-timezone-tests.el`:

```elisp
;;; lzy-org-timezone-tests.el -*- lexical-binding: t -*-

(require 'ert)
(require 'lzy-org-timezone)

(ert-deftest lzy/org-tz--strip-no-token ()
  (should (equal (lzy/org-tz--strip "tomorrow 3pm")
                 '("tomorrow 3pm" . nil))))

(ert-deftest lzy/org-tz--strip-suffix ()
  (should (equal (lzy/org-tz--strip "tomorrow 3pm PT")
                 '("tomorrow 3pm" . "PT"))))

(ert-deftest lzy/org-tz--strip-prefix ()
  (should (equal (lzy/org-tz--strip "PT tomorrow 3pm")
                 '("tomorrow 3pm" . "PT"))))

(ert-deftest lzy/org-tz--strip-prefix-wins-over-suffix ()
  (should (equal (lzy/org-tz--strip "ET tomorrow 3pm PT")
                 '("tomorrow 3pm PT" . "ET"))))

(ert-deftest lzy/org-tz--strip-longest-first ()
  "PST must match as a single token, not as PT + trailing S."
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 PST")
                 '("2026-06-01 09:00" . "PST"))))

(ert-deftest lzy/org-tz--strip-utc-offset-positive ()
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 UTC+8")
                 '("2026-06-01 09:00" . "UTC+8"))))

(ert-deftest lzy/org-tz--strip-utc-offset-with-minutes ()
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 UTC+8:30")
                 '("2026-06-01 09:00" . "UTC+8:30"))))

(ert-deftest lzy/org-tz--strip-utc-offset-negative ()
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 UTC-5")
                 '("2026-06-01 09:00" . "UTC-5"))))

(ert-deftest lzy/org-tz--strip-whitespace-tolerant ()
  (should (equal (lzy/org-tz--strip "  tomorrow 3pm   PT  ")
                 '("tomorrow 3pm" . "PT"))))

(ert-deftest lzy/org-tz--strip-does-not-eat-non-token ()
  "Trailing 'PM' is not a TZ token; leave the string alone."
  (should (equal (lzy/org-tz--strip "tomorrow 3 PM")
                 '("tomorrow 3 PM" . nil))))

(ert-deftest lzy/org-tz--strip-token-must-be-whitespace-separated ()
  "A trailing PT glued to a word is not a token."
  (should (equal (lzy/org-tz--strip "appointmentPT")
                 '("appointmentPT" . nil))))

(provide 'lzy-org-timezone-tests)
```

**Step 2: Run tests to verify they all fail**

Run:

```bash
emacs -Q -batch \
  -L /Users/zhiyouliu/.emacs.d/modules \
  -L /Users/zhiyouliu/.emacs.d/tests \
  -l ert \
  -l lzy-org-timezone-tests \
  -f ert-run-tests-batch-and-exit
```

Expected: all 11 tests fail with "Symbol's function definition is void: lzy/org-tz--strip" (or similar). The exit status will be non-zero.

**Step 3: Implement the parser**

Append to `modules/lzy-org-timezone.el`, just above the `(provide ...)` line:

```elisp
(defun lzy/org-tz--abbrev-regexp ()
  "Return alternation regex of all known abbreviations, longest-first.
Built fresh each call so user extensions to `lzy/org-tz-alist' are picked up."
  (let ((abbrevs (sort (mapcar #'car lzy/org-tz-alist)
                       (lambda (a b) (> (length a) (length b))))))
    (regexp-opt abbrevs)))

(defun lzy/org-tz--token-regexp ()
  "Return regex matching a single TZ token (no anchors, no whitespace)."
  (concat "\\(?:"
          "\\(?:UTC\\|GMT\\)[+-][0-9]+\\(?::[0-9]+\\)?"
          "\\|"
          (lzy/org-tz--abbrev-regexp)
          "\\)"))

(defun lzy/org-tz--strip (str)
  "Return cons (CLEAN-STR . TZ-TOKEN-or-nil).
Recognizes a TZ token at the start or end of STR, separated from the rest by
whitespace (or anchoring the trimmed string when it stands alone at one end).
If both ends match, the prefix wins and the suffix is left in place.
Surrounding whitespace on the returned CLEAN-STR is trimmed."
  (let* ((trimmed (string-trim str))
         (tok (lzy/org-tz--token-regexp))
         (prefix-re (concat "\\`" tok "\\(?:[ \t]+\\|\\'\\)"))
         (suffix-re (concat "\\(?:[ \t]+\\|\\`\\)" tok "\\'")))
    (cond
     ((string-match prefix-re trimmed)
      (cons (string-trim (substring trimmed (match-end 0)))
            (string-trim (match-string 0 trimmed))))
     ((string-match suffix-re trimmed)
      (cons (string-trim (substring trimmed 0 (match-beginning 0)))
            (string-trim (match-string 0 trimmed))))
     (t (cons trimmed nil)))))
```

**Step 4: Run tests to verify they pass**

Run:

```bash
emacs -Q -batch \
  -L /Users/zhiyouliu/.emacs.d/modules \
  -L /Users/zhiyouliu/.emacs.d/tests \
  -l ert \
  -l lzy-org-timezone-tests \
  -f ert-run-tests-batch-and-exit
```

Expected: `Ran 11 tests, 11 results as expected, 0 unexpected`. Exit status 0.

If any test fails, **do not** broaden the regex to make it pass — read the failure, then fix the parser. The test names describe the contract.

**Step 5: Commit**

```bash
git add modules/lzy-org-timezone.el tests/lzy-org-timezone-tests.el
git commit -m "lzy-org-timezone: add TZ token parser with ert coverage"
```

---

## Task 3: TDD — Local default token resolution

**Files:**
- Modify: `modules/lzy-org-timezone.el` (add `lzy/org-tz--local-default-token`)
- Modify: `tests/lzy-org-timezone-tests.el` (add tests)

**Step 1: Write failing tests**

Append to `tests/lzy-org-timezone-tests.el`:

```elisp
(ert-deftest lzy/org-tz--local-default-token-prefers-short-form ()
  "When system TZ matches an entry in the preference list, return the short form."
  (cl-letf (((symbol-function 'current-time-zone)
             (lambda (&optional _time _zone)
               '(-25200 "PDT"))))  ; matches PT
    (let ((lzy/org-tz-default-preference '("PT" "MT" "CT" "ET"))
          (lzy/org-tz-alist '(("PT" . "America/Los_Angeles")
                             ("PDT" . "America/Los_Angeles"))))
      (should (equal (lzy/org-tz--local-default-token) "PT")))))

(ert-deftest lzy/org-tz--local-default-token-falls-back-to-utc-offset ()
  "When no preference matches, build a UTC+N token from the offset."
  (cl-letf (((symbol-function 'current-time-zone)
             (lambda (&optional _time _zone)
               '(32400 "JST"))))  ; +9, no JST in alist
    (let ((lzy/org-tz-default-preference '("PT" "MT" "CT" "ET"))
          (lzy/org-tz-alist '(("PT" . "America/Los_Angeles"))))
      (should (equal (lzy/org-tz--local-default-token) "UTC+9")))))

(ert-deftest lzy/org-tz--local-default-token-negative-offset ()
  (cl-letf (((symbol-function 'current-time-zone)
             (lambda (&optional _time _zone)
               '(-18000 "EST"))))
    (let ((lzy/org-tz-default-preference nil)
          (lzy/org-tz-alist nil))
      (should (equal (lzy/org-tz--local-default-token) "UTC-5")))))
```

**Step 2: Run to verify failure**

```bash
emacs -Q -batch \
  -L /Users/zhiyouliu/.emacs.d/modules \
  -L /Users/zhiyouliu/.emacs.d/tests \
  -l ert -l lzy-org-timezone-tests \
  -f ert-run-tests-batch-and-exit
```

Expected: 3 new failures with "void function" or unbound symbol.

**Step 3: Implement the resolver**

Append to `modules/lzy-org-timezone.el` (above `provide`):

```elisp
(defun lzy/org-tz--system-canonical ()
  "Best-effort canonical name for the system local TZ.
Maps the current `current-time-zone' abbreviation through `lzy/org-tz-alist'."
  (let ((abbrev (cadr (current-time-zone))))
    (or (cdr (assoc abbrev lzy/org-tz-alist))
        abbrev)))

(defun lzy/org-tz--local-default-token ()
  "Return the preferred short-form token for the system local TZ.
Falls back to UTC+N (or UTC-N) computed from `current-time-zone' when no
entry in `lzy/org-tz-default-preference' resolves to the same canonical name."
  (let* ((canonical (lzy/org-tz--system-canonical))
         (match (seq-find
                 (lambda (tok)
                   (equal (cdr (assoc tok lzy/org-tz-alist)) canonical))
                 lzy/org-tz-default-preference)))
    (or match
        (let* ((offset-seconds (car (current-time-zone)))
               (hours (/ offset-seconds 3600))
               (minutes (/ (% (abs offset-seconds) 3600) 60))
               (sign (if (>= hours 0) "+" "-")))
          (if (zerop minutes)
              (format "UTC%s%d" sign (abs hours))
            (format "UTC%s%d:%02d" sign (abs hours) minutes))))))
```

**Step 4: Run tests**

Same command as Step 2. Expected: `14 results as expected`.

**Step 5: Commit**

```bash
git add modules/lzy-org-timezone.el tests/lzy-org-timezone-tests.el
git commit -m "lzy-org-timezone: resolve local default TZ token with short-form preference"
```

---

## Task 4: Parser advice on `org-read-date-analyze`

This advice strips the TZ token from input that flows into the org date parser. It must be gated by a dynamic flag so it only fires inside the schedule/deadline scope (Task 5).

**Files:**
- Modify: `modules/lzy-org-timezone.el`
- Modify: `tests/lzy-org-timezone-tests.el`

**Step 1: Write failing tests**

Append to the test file:

```elisp
(ert-deftest lzy/org-tz--advice-passthrough-when-inactive ()
  "When capture flag is nil, args are returned unchanged."
  (let ((lzy/org-tz--capture-active nil)
        (lzy/org-tz--captured nil))
    (should (equal (lzy/org-tz--filter-read-date-args
                    '("tomorrow 3pm PT" nil nil))
                   '("tomorrow 3pm PT" nil nil)))
    (should (null lzy/org-tz--captured))))

(ert-deftest lzy/org-tz--advice-strips-when-active ()
  (let ((lzy/org-tz--capture-active t)
        (lzy/org-tz--captured nil))
    (should (equal (lzy/org-tz--filter-read-date-args
                    '("tomorrow 3pm PT" nil nil))
                   '("tomorrow 3pm" nil nil)))
    (should (equal lzy/org-tz--captured "PT"))))

(ert-deftest lzy/org-tz--advice-respects-feature-disabled ()
  "When feature is disabled globally, advice is a no-op even if active flag is t."
  (let ((lzy/org-tz-feature-enabled nil)
        (lzy/org-tz--capture-active t)
        (lzy/org-tz--captured nil))
    (should (equal (lzy/org-tz--filter-read-date-args
                    '("tomorrow 3pm PT" nil nil))
                   '("tomorrow 3pm PT" nil nil)))
    (should (null lzy/org-tz--captured))))
```

**Step 2: Run to verify failure**

```bash
emacs -Q -batch \
  -L /Users/zhiyouliu/.emacs.d/modules \
  -L /Users/zhiyouliu/.emacs.d/tests \
  -l ert -l lzy-org-timezone-tests \
  -f ert-run-tests-batch-and-exit
```

Expected: 3 new failures.

**Step 3: Implement the advice**

Append to `modules/lzy-org-timezone.el`:

```elisp
(defvar lzy/org-tz--capture-active nil
  "Non-nil only while inside `lzy/org-tz' advice around `org-schedule' or
`org-deadline'. Gates `lzy/org-tz--filter-read-date-args' so unrelated
callers of `org-read-date-analyze' (e.g. `org-time-stamp', `org-capture')
are not affected.")

(defvar lzy/org-tz--captured nil
  "TZ token (as string) captured during the current schedule/deadline call.
Reset to nil at the start of each schedule/deadline.")

(defun lzy/org-tz--filter-read-date-args (args)
  "Filter ARGS passed to `org-read-date-analyze'.
The first element is the date string typed by the user (or supplied
programmatically). When capture is active and the feature is enabled,
strip a leading or trailing TZ token off that string and stash it in
`lzy/org-tz--captured'."
  (if (and lzy/org-tz-feature-enabled
           lzy/org-tz--capture-active
           (stringp (car args)))
      (let* ((stripped (lzy/org-tz--strip (car args)))
             (clean (car stripped))
             (tok (cdr stripped)))
        (when tok
          (setq lzy/org-tz--captured tok))
        (cons clean (cdr args)))
    args))

(advice-add 'org-read-date-analyze :filter-args
            #'lzy/org-tz--filter-read-date-args)
```

**Step 4: Run tests**

Same command. Expected: `17 results as expected`.

**Step 5: Sanity check that unrelated callers are unaffected**

Run interactively (or in a manual smoke check later): `M-x org-time-stamp` and type `tomorrow PT`. The TZ token should NOT be stripped because `lzy/org-tz--capture-active` is nil. This is a manual confirmation, not an automated test — note in the commit message that the gating was verified.

**Step 6: Commit**

```bash
git add modules/lzy-org-timezone.el tests/lzy-org-timezone-tests.el
git commit -m "lzy-org-timezone: filter-args advice on org-read-date-analyze, gated by dynamic flag"
```

---

## Task 5: `:around` advice on `org-schedule` and `org-deadline`

This sets up the dynamic scope, then writes / deletes the appropriate property after the original call returns.

**Files:**
- Modify: `modules/lzy-org-timezone.el`
- Modify: `tests/lzy-org-timezone-tests.el`

**Step 1: Write failing tests**

Append to the test file:

```elisp
(require 'org)

(defun lzy/org-tz--with-temp-org-buffer (body)
  "Helper: run BODY inside a fresh org-mode buffer positioned on a TODO entry."
  (with-temp-buffer
    (let ((org-startup-folded nil))
      (org-mode)
      (insert "* TODO test item\n")
      (goto-char (point-min))
      (funcall body))))

(ert-deftest lzy/org-tz--schedule-writes-property-from-token ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled t))
       (org-schedule nil "2026-06-01 09:00 PT")
       (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT"))))))

(ert-deftest lzy/org-tz--schedule-writes-local-default-when-no-token ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (cl-letf (((symbol-function 'lzy/org-tz--local-default-token)
                (lambda () "PT")))
       (let ((lzy/org-tz-feature-enabled t))
         (org-schedule nil "2026-06-01 09:00")
         (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT")))))))

(ert-deftest lzy/org-tz--deadline-writes-deadline-tz ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled t))
       (org-deadline nil "2026-06-01 09:00 ET")
       (should (equal (org-entry-get nil "DEADLINE_TZ") "ET"))
       (should (null (org-entry-get nil "SCHEDULED_TZ")))))))

(ert-deftest lzy/org-tz--schedule-remove-deletes-property ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled t))
       (org-schedule nil "2026-06-01 09:00 PT")
       (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT"))
       (org-schedule '(4))
       (should (null (org-entry-get nil "SCHEDULED_TZ")))))))

(ert-deftest lzy/org-tz--feature-disabled-skips-property-write ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled nil))
       (org-schedule nil "2026-06-01 09:00 PT")
       (should (null (org-entry-get nil "SCHEDULED_TZ")))))))

(ert-deftest lzy/org-tz--reschedule-without-token-overwrites-with-default ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (cl-letf (((symbol-function 'lzy/org-tz--local-default-token)
                (lambda () "PT")))
       (let ((lzy/org-tz-feature-enabled t))
         (org-schedule nil "2026-06-01 09:00 ET")
         (should (equal (org-entry-get nil "SCHEDULED_TZ") "ET"))
         (org-schedule nil "2026-06-02 09:00")
         (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT")))))))
```

**Step 2: Run to verify failure**

Same command as before. Expected: 6 new failures (advice not installed yet).

**Step 3: Implement the around advice**

Append to `modules/lzy-org-timezone.el`:

```elisp
(defun lzy/org-tz--property-name (kind)
  "Property name for KIND, one of 'schedule or 'deadline."
  (pcase kind
    ('schedule "SCHEDULED_TZ")
    ('deadline "DEADLINE_TZ")
    (_ (error "Unknown TZ kind: %S" kind))))

(defun lzy/org-tz--remove-arg-p (arg)
  "Return non-nil when ARG indicates a remove operation.
`org-schedule' / `org-deadline' treat a single C-u prefix (i.e. (4)) as
\"remove the timestamp\"."
  (equal arg '(4)))

(defun lzy/org-tz--around-schedule-or-deadline (kind orig &rest args)
  "Common around wrapper. KIND is 'schedule or 'deadline.
ORIG is the original function symbol; ARGS are the call's arguments."
  (if (not lzy/org-tz-feature-enabled)
      (apply orig args)
    (let ((lzy/org-tz--capture-active t)
          (lzy/org-tz--captured nil)
          (prop (lzy/org-tz--property-name kind))
          (remove-p (lzy/org-tz--remove-arg-p (car args))))
      (prog1 (apply orig args)
        (cond
         (remove-p
          (org-entry-delete nil prop))
         (t
          (org-entry-put nil prop
                         (or lzy/org-tz--captured
                             (lzy/org-tz--local-default-token)))))))))

(defun lzy/org-tz--around-schedule (orig &rest args)
  (apply #'lzy/org-tz--around-schedule-or-deadline 'schedule orig args))

(defun lzy/org-tz--around-deadline (orig &rest args)
  (apply #'lzy/org-tz--around-schedule-or-deadline 'deadline orig args))

(advice-add 'org-schedule :around #'lzy/org-tz--around-schedule)
(advice-add 'org-deadline :around #'lzy/org-tz--around-deadline)
```

**Step 4: Run tests**

Same command. Expected: `23 results as expected`.

If `lzy/org-tz--schedule-remove-deletes-property` fails because `org-schedule` prompts for confirmation on remove, wrap that single call in `(cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t))) ...)` inside the test body. Do not change the production code to accommodate this.

**Step 5: Commit**

```bash
git add modules/lzy-org-timezone.el tests/lzy-org-timezone-tests.el
git commit -m "lzy-org-timezone: around advice on org-schedule/org-deadline persists TZ properties"
```

---

## Task 6: Manual integration smoke test + final byte-compile

Automated tests do not exercise the mini-buffer preview, so we verify it by hand.

**Step 1: Byte-compile the module**

```bash
emacs -Q -batch \
  -L /Users/zhiyouliu/.emacs.d/modules \
  -f batch-byte-compile /Users/zhiyouliu/.emacs.d/modules/lzy-org-timezone.el
```

Expected: a fresh `.elc`, no errors. Warnings about free variables in the test file (if you compile it too) are acceptable.

**Step 2: Re-run the full test suite**

```bash
emacs -Q -batch \
  -L /Users/zhiyouliu/.emacs.d/modules \
  -L /Users/zhiyouliu/.emacs.d/tests \
  -l ert -l lzy-org-timezone-tests \
  -f ert-run-tests-batch-and-exit
```

Expected: all 23 tests pass.

**Step 3: Manual smoke test — preview**

Start the user's actual Emacs (not `-Q`). On a TODO heading:

1. `M-x org-schedule`
2. Type `tomorrow 3pm PT` slowly.
3. **Verify:** the mini-buffer preview shows a parsed date for "tomorrow 3pm" (no parser confusion on the `PT` suffix).
4. Submit.
5. **Verify:** the inserted `SCHEDULED:` line contains the timestamp with no `PT` text, and `:PROPERTIES:` drawer contains `:SCHEDULED_TZ: PT`.

Then:

6. `C-u M-x org-schedule` on the same heading.
7. **Verify:** `SCHEDULED_TZ` property is removed.

Then:

8. `M-x org-deadline`, type `2026-06-15 10:00` (no TZ).
9. **Verify:** `DEADLINE_TZ` property equals the local default token (e.g. `PT`).

Then:

10. `M-x org-time-stamp`, type `tomorrow PT`.
11. **Verify:** `PT` is NOT stripped — the unrelated caller is untouched.

If any step fails, do not patch around it — re-open the design or add a focused unit test that reproduces the failure, then fix.

**Step 4: Commit the byte-compiled artifact** (optional — match existing repo policy)

Check whether other `.elc` files are tracked:

```bash
git ls-files modules/ | grep '\.elc$' | head
```

If `.elc` files are tracked, add the new one:

```bash
git add modules/lzy-org-timezone.elc
git commit -m "lzy-org-timezone: byte-compiled artifact"
```

If not tracked, skip this step.

---

## Done criteria

- All 23 ERT tests pass.
- Manual smoke test (Task 6, Step 3) passes all 4 verifications.
- `lzy/org-tz-feature-enabled` setq to nil cleanly disables the feature: no property writes, no input stripping, no behavior change vs vanilla org.
- No changes to any file outside `modules/lzy-org-timezone.el`, `modules/lzy-org.el` (one new `require`), and `tests/lzy-org-timezone-tests.el`.
