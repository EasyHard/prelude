# Org-agent initial-prompt-on-fresh-launch Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** On the fresh launch of an `:AGENT:` heading, pop a preview/edit buffer showing the heading's title+body, and pass the user-approved text as the agent CLI's final positional argument so it auto-submits.

**Architecture:** A pure helper builds the proposed prompt string from the heading. A small mode-with-keymap pops a temp buffer for preview/edit, blocking via `recursive-edit` and exiting via `C-c C-c` (send) or `C-c C-k` (abort launch entirely). The launcher reads the result in `lzy/org-agent-open` *before* any window setup (so an abort leaves no orphan agent buffer), stashes it into the plist as `:initial-prompt`, and `--build-cli-args` appends it as the last positional arg. Resume launches skip the whole flow.

**Tech Stack:** Emacs Lisp, ERT for unit tests of pure helpers, manual verification for the interactive UI.

---

### Task 1: Pure helper — `lzy/org-agent--initial-prompt-default`

**Files:**
- Modify: `modules/lzy-org-agent.el` (add helper after `lzy/org-agent--at-point`, around line 181)
- Test: `test/lzy-org-agent/test-initial-prompt.el` (create)

**Step 1: Write the failing tests**

Create `test/lzy-org-agent/test-initial-prompt.el`:

```elisp
;;; test-initial-prompt.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defmacro lzy-org-agent--with-temp-org (text &rest body)
  (declare (indent 1))
  `(with-temp-buffer
     (let ((org-todo-keywords '((sequence "AGNT(g)" "INPT(p)" "|" "DONE"))))
       (org-mode)
       (insert ,text)
       (goto-char (point-min))
       (re-search-forward "^\\*+ ")
       (beginning-of-line)
       ,@body)))

(ert-deftest lzy-org-agent-initial-prompt-default-with-body ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
Body line 1
Body line 2
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo\n\nBody line 1\nBody line 2")))))

(ert-deftest lzy-org-agent-initial-prompt-default-empty-body ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo")))))

(ert-deftest lzy-org-agent-initial-prompt-default-skips-logbook ()
  "Logbook/clock lines must not bleed into the prompt."
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
:LOGBOOK:
CLOCK: [2026-05-13 Wed 10:00]--[2026-05-13 Wed 10:05] =>  0:05
:END:
Real body
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo\n\nReal body")))))

(ert-deftest lzy-org-agent-initial-prompt-default-stops-at-next-heading ()
  "Body extraction must not include child headings."
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
Parent body
** Child heading
Child body should not appear
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo\n\nParent body")))))

(provide 'test-initial-prompt)
```

**Step 2: Run tests to verify they fail**

Run: `emacs -batch -L modules -L test -L test/lzy-org-agent -l test/lzy-org-agent/test-initial-prompt.el -f ert-run-tests-batch-and-exit`
Expected: 4 failures with `(void-function lzy/org-agent--initial-prompt-default)`.

**Step 3: Implement the helper**

Insert after `lzy/org-agent--at-point` (currently ends at line 180):

```elisp
(defun lzy/org-agent--initial-prompt-default (plist)
  "Return the proposed initial-prompt string for the heading at PLIST's :marker.
Format: \"<title>\\n\\n<body>\" when the heading body (post-properties,
post-logbook, before next heading) is non-empty; otherwise just \"<title>\".

Never returns nil — the title is always available."
  (let ((marker (plist-get plist :marker)))
    (org-with-point-at marker
      (org-back-to-heading t)
      (let* ((title (org-get-heading t t t t))
             (heading-end (save-excursion (outline-next-heading) (point))))
        (org-end-of-meta-data t)
        (let ((body (string-trim
                     (buffer-substring-no-properties (point) heading-end))))
          (if (string-empty-p body)
              title
            (concat title "\n\n" body)))))))
```

**Step 4: Run tests to verify they pass**

Run: same command as Step 2.
Expected: 4 passed, 0 failed.

**Step 5: Commit**

```bash
git add modules/lzy-org-agent.el test/lzy-org-agent/test-initial-prompt.el
git commit -m "lzy-org-agent: add --initial-prompt-default helper

Extract a heading's title+body as the proposed initial prompt for a
fresh agent launch. Skips properties/logbook drawers and stops at the
next heading. Returns just the title when the body is empty."
```

---

### Task 2: Append `:initial-prompt` in `--build-cli-args`

**Files:**
- Modify: `modules/lzy-org-agent.el:186-210` (the `lzy/org-agent--build-cli-args` body)
- Test: `test/lzy-org-agent/test-initial-prompt.el` (append tests)

**Step 1: Write the failing tests**

Append to `test/lzy-org-agent/test-initial-prompt.el`:

```elisp
(ert-deftest lzy-org-agent-build-cli-args-appends-initial-prompt-fresh ()
  (let* ((entry (cdr (assq 'claude lzy/org-agent-types)))
         (plist '(:type claude :session-id "sid-1" :initialized nil
                  :initial-prompt "hello world"))
         (args (lzy/org-agent--build-cli-args entry plist)))
    ;; Last positional arg is the prompt; session id and skip-permissions
    ;; come before it.
    (should (equal (car (last args)) "hello world"))
    (should (member "sid-1" args))))

(ert-deftest lzy-org-agent-build-cli-args-omits-prompt-on-resume ()
  "Resume launches must not receive the initial prompt — even if the
plist somehow carries one."
  (let* ((entry (cdr (assq 'claude lzy/org-agent-types)))
         (plist '(:type claude :session-id "sid-1" :initialized t
                  :initial-prompt "should not appear"))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should-not (member "should not appear" args))))

(ert-deftest lzy-org-agent-build-cli-args-empty-prompt-no-op ()
  (let* ((entry (cdr (assq 'codex lzy/org-agent-types)))
         (plist '(:type codex :session-id nil :initialized nil
                  :initial-prompt ""))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should (equal args '()))))

(ert-deftest lzy-org-agent-build-cli-args-prompt-after-agent-args ()
  "If AGENT_ARGS adds flags, the prompt still comes last so it's the
agent CLI's positional initial input."
  (let* ((entry (cdr (assq 'claude lzy/org-agent-types)))
         (plist '(:type claude :session-id "sid-1" :initialized nil
                  :args "--foo bar"
                  :initial-prompt "the prompt"))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should (equal (car (last args)) "the prompt"))
    (should (member "bar" args))))
```

**Step 2: Run tests to verify they fail**

Run: same command as Task 1, Step 2.
Expected: 4 new failures (existing tests still pass).

**Step 3: Modify `--build-cli-args`**

Replace the body of `lzy/org-agent--build-cli-args` (current lines 186-210):

```elisp
(defun lzy/org-agent--build-cli-args (entry plist)
  "Build the CLI argument list for a launch.

ENTRY is the registry plist for the agent type.
PLIST is the resolved item plist from `lzy/org-agent--at-point',
optionally augmented with `:initial-prompt' for fresh launches.

Picks the resume template if AGENT_INITIALIZED is true and a session id
is known, otherwise the fresh-launch template. Splices the session id,
appends any AGENT_ARGS the user supplied on the heading, and — only on
fresh launches — appends `:initial-prompt' as the final positional arg
when it is a non-empty string."
  (let* ((id (plist-get plist :session-id))
         (initialized (plist-get plist :initialized))
         (fresh (not (and id initialized)))
         (template (if fresh
                       (plist-get entry :launch-fresh)
                     (plist-get entry :launch-resume))))
    (when (and (memq :id template) (not (stringp id)))
      (user-error "Agent item is initialized but has no AGENT_SESSION_ID"))
    (let ((args (lzy/org-agent--splice-id template id))
          (extra (plist-get plist :args))
          (prompt (plist-get plist :initial-prompt)))
      (when extra
        (setq args (append args (split-string-and-unquote extra))))
      (when (and fresh (stringp prompt) (not (string-empty-p prompt)))
        (setq args (append args (list prompt))))
      args)))
```

**Step 4: Run tests to verify they pass**

Run: same command.
Expected: 8 passed (4 from Task 1, 4 new), 0 failed.

**Step 5: Commit**

```bash
git add modules/lzy-org-agent.el test/lzy-org-agent/test-initial-prompt.el
git commit -m "lzy-org-agent: --build-cli-args appends :initial-prompt on fresh

Fresh-launch only — if the plist carries a non-empty :initial-prompt
string, append it after the session-id flags and AGENT_ARGS as the
agent CLI's final positional argument. Resume launches ignore it."
```

---

### Task 3: Preview/edit UI — mode, keymap, `--read-initial-prompt`

This task has no ERT coverage (interactive `recursive-edit`). Manual verification at the end.

**Files:**
- Modify: `modules/lzy-org-agent.el` (add UI section after the helper from Task 1)

**Step 1: Add the UI section**

Insert after `lzy/org-agent--initial-prompt-default` (added in Task 1):

```elisp
;; ---------------------------------------------------------------------------
;; Initial-prompt preview/edit buffer
;;
;; On fresh launches, pop a temp buffer pre-filled with the heading's
;; title+body so the user can review and edit before the agent sees it.
;; C-c C-c submits; C-c C-k aborts the launch (signals `quit', which
;; unwinds `lzy/org-agent-open' cleanly — no agent buffer is created
;; because the prompt-read happens before any window setup).

(defvar lzy/org-agent--prompt-result nil
  "Dynamic let-binding consumed by `lzy/org-agent--read-initial-prompt'.
Set by the C-c C-c handler before exiting the recursive edit.")

(defvar lzy/org-agent-prompt-mode-map
  (let ((m (make-sparse-keymap)))
    (define-key m (kbd "C-c C-c") #'lzy/org-agent--prompt-finalize)
    (define-key m (kbd "C-c C-k") #'lzy/org-agent--prompt-abort)
    m)
  "Keymap for `lzy/org-agent-prompt-mode'.")

(define-derived-mode lzy/org-agent-prompt-mode text-mode "Agent-Prompt"
  "Mode for the initial-prompt preview/edit buffer.
C-c C-c sends the buffer contents as the agent's initial prompt.
C-c C-k aborts the launch."
  (setq header-line-format
        "Initial prompt for new agent session.  C-c C-c: send  |  C-c C-k: abort"))

(defun lzy/org-agent--prompt-finalize ()
  "Capture buffer contents, kill the buffer, exit recursive edit."
  (interactive)
  (setq lzy/org-agent--prompt-result
        (string-trim (buffer-substring-no-properties (point-min) (point-max))))
  (let ((kill-buffer-query-functions nil))
    (kill-buffer (current-buffer)))
  (exit-recursive-edit))

(defun lzy/org-agent--prompt-abort ()
  "Kill the prompt buffer and abort the launch via `quit'."
  (interactive)
  (let ((kill-buffer-query-functions nil))
    (kill-buffer (current-buffer)))
  ;; `abort-recursive-edit' signals quit which propagates up through
  ;; `lzy/org-agent-open' — caller doesn't need to branch on a return value.
  (abort-recursive-edit))

(defun lzy/org-agent--read-initial-prompt (default)
  "Pop a preview/edit buffer with DEFAULT pre-filled; return user's text.
Blocks on `recursive-edit'. On C-c C-c returns the trimmed buffer
contents (possibly empty). On C-c C-k signals `quit'."
  (let ((buf (get-buffer-create "*lzy-org-agent: initial prompt*"))
        (lzy/org-agent--prompt-result nil))
    (with-current-buffer buf
      (erase-buffer)
      (lzy/org-agent-prompt-mode)
      (insert default)
      (goto-char (point-max)))
    (pop-to-buffer buf)
    (recursive-edit)
    lzy/org-agent--prompt-result))
```

**Step 2: Byte-compile to catch typos**

Run: `emacs -batch -L modules --eval '(byte-compile-file "modules/lzy-org-agent.el")'`
Expected: no errors. Warnings about `cl-` or `unused lexical variable` are fine; new `error`/`function not defined` results are not.

**Step 3: Manual verification (smoke test)**

From a running Emacs:

```elisp
M-: (lzy/org-agent--read-initial-prompt "Hello\n\nbody line")
```

Expected:
- A buffer `*lzy-org-agent: initial prompt*` pops up with the text "Hello\n\nbody line".
- Header line shows the keybinding hint.
- `C-c C-c` returns `"Hello\n\nbody line"`.
- Re-run, this time press `C-c C-k` → signals quit, buffer is killed.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: add initial-prompt preview/edit mode

Mode + keymap for the popup buffer (C-c C-c send / C-c C-k abort)
plus the blocking reader --read-initial-prompt that wraps it in a
recursive-edit. UI piece for the upcoming fresh-launch flow."
```

---

### Task 4: Wire into `lzy/org-agent-open`

**Files:**
- Modify: `modules/lzy-org-agent.el` — `lzy/org-agent-open` around line 381 (the `(t ...)` branch of the cond that handles fresh launches and dead-buffer relaunches).

**Step 1: Locate the integration point**

The `(t ...)` branch in `lzy/org-agent-open` runs when the agent buffer doesn't exist or its process is dead — i.e., a launch is about to happen. The branch currently:
1. Renames a dead buffer if any (line 385-388).
2. Validates cwd + binary (line 389-395).
3. Pre-displays a freshly-created buffer in `dest` (line 396-402).
4. Calls `lzy/org-agent--launch` (line 403).

The prompt read must happen **before** step 3 (pre-display) so an abort doesn't leave an orphan buffer in `dest`. It only runs on fresh launches: gate on `(not (plist-get plist :initialized))`.

**Step 2: Modify the `(t ...)` branch**

Replace the validation block + pre-display + launch call (current lines 389-403) with:

```elisp
        (let ((cwd (plist-get plist :cwd))
              (binary (lzy/org-agent--resolve-binary plist)))
          (when (and cwd (not (file-directory-p cwd)))
            (user-error "AGENT_CWD does not exist: %s" cwd))
          (when (and binary (not (executable-find binary)))
            (user-error "Agent binary %S not on PATH (set AGENT_CMD on the heading or install the %s CLI)"
                        binary (plist-get plist :type))))
        ;; Fresh launches: preview/edit the initial prompt before any
        ;; window setup, so aborting (C-c C-k) leaves no orphan buffer.
        ;; `recursive-edit' inside --read-initial-prompt blocks here.
        ;; An abort signals quit and unwinds the whole command.
        (unless (plist-get plist :initialized)
          (let* ((default (lzy/org-agent--initial-prompt-default plist))
                 (prompt (lzy/org-agent--read-initial-prompt default)))
            (setq plist (plist-put plist :initial-prompt prompt))))
        ;; Pre-display the (about-to-be-created) buffer in DEST so
        ;; `--launch's display-buffer fallback doesn't fire and pick
        ;; a different window via `display-buffer-alist'.
        (let ((buf (get-buffer-create buffer-name)))
          (when dest
            (set-window-buffer dest buf)
            (select-window dest)))
        (lzy/org-agent--launch plist)
```

**Step 3: Byte-compile**

Run: `emacs -batch -L modules --eval '(byte-compile-file "modules/lzy-org-agent.el")'`
Expected: no new errors.

**Step 4: Manual end-to-end verification**

1. Create a fresh `:AGENT:` heading in a scratch org file with body content:
   ```
   * AGNT test prompt :AGENT:
   :PROPERTIES:
   :AGENT_TYPE: claude
   :AGENT_CWD: ~/tmp
   :END:
   please run echo hello
   ```
2. With point on the heading, run `M-x lzy/org-agent-open`.
3. Expected: preview buffer pops with `"test prompt\n\nplease run echo hello"`. Press `C-c C-c`. Agent buffer launches; the prompt should appear as the first message inside the claude session.
4. Mark the heading DONE, delete `AGENT_INITIALIZED` and `AGENT_SESSION_ID`, re-open. This time press `C-c C-k`. Expected: no agent buffer is created, no window changes.
5. With an already-initialized heading (existing `AGENT_INITIALIZED: t`), run `lzy/org-agent-open`. Expected: no preview buffer pops, agent resumes directly.

**Step 5: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: preview/edit initial prompt on fresh launch

Before pre-displaying the agent buffer in the destination window,
read the user-approved initial prompt and stash it into the plist as
:initial-prompt. --build-cli-args appends it as the final positional
arg so claude/codex receive it as the first user message.

C-c C-k in the preview buffer aborts the launch entirely; no agent
buffer is created (the read happens before any window setup)."
```

---

### Task 5: Update top-of-file Usage docstring

**Files:**
- Modify: `modules/lzy-org-agent.el:11-37` (the `;;;; Usage ;;;;` block).

**Step 1: Insert a new section about the prompt UI**

Add after the existing "Auto-status" block (around line 37), before `;;;;;;;;;;;;;;;;;`:

```
;;
;; Initial prompt (fresh launches only):
;;   When `lzy/org-agent-open' launches a fresh session (no
;;   AGENT_INITIALIZED yet), a preview buffer
;;   `*lzy-org-agent: initial prompt*' pops up pre-filled with the
;;   heading's title and body. `C-c C-c' sends the contents as the
;;   agent's first user message; `C-c C-k' aborts the launch entirely.
;;   Resume launches skip this step.
```

**Step 2: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: document initial-prompt preview in Usage block"
```

---

## Summary of files touched

- `modules/lzy-org-agent.el` — three new helpers, `--build-cli-args` refactor, `lzy/org-agent-open` gate, docstring update.
- `test/lzy-org-agent/test-initial-prompt.el` — 8 ERT tests for the pure helpers.

Total expected commits: 5.
