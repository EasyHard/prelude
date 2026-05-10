# Org Agent Items — Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Add `:AGENT:` org items for coding-agent CLI sessions (Claude, Codex) that resume across Emacs/system restarts, with auto-flipping `AGNT`/`INPT` TODO keywords for Claude.

**Architecture:** A new module `modules/lzy-org-agent.el` owns all agent code. Sessions are identified by UUID stored in the `AGENT_SESSION_ID` org property (pre-filled at capture for Claude, captured post-launch for Codex via `~/.codex/sessions/` mtime diff). Agent CLIs run inside `vterm` buffers named `*agent:<type>:<short-id>*`. Status comes from Claude hooks (`Stop`, `PreToolUse`, `UserPromptSubmit`, `Notification`/`PermissionRequest`) that write JSON to `~/.emacs.d/var/org-agent/<id>.json`; Emacs watches the dir via `file-notify-add-watch` and flips the org keyword.

**Tech Stack:** Emacs Lisp, `vterm`, `file-notify`, `org-id`, POSIX shell + `jq`/`python3` for hooks. Reference design doc: `docs/plans/2026-05-10-org-agent-items-design.md`.

**Testing approach:** This is a personal Emacs config without an existing test harness, so we use a hybrid:
- **`ert`** for pure-elisp helpers (registry lookup, property resolver, buffer-name builder, session-id→marker cache). Test files under `test/lzy-org-agent/` (new directory). Run via `M-x ert-run-tests-interactively` or `emacs -batch -l ert -l <test-file> -f ert-run-tests-batch-and-exit`.
- **Manual verification** for I/O-heavy code (vterm spawn, file-notify, hook install, agent CLI launches). Each manual step has a concrete check ("buffer named X exists", "settings.json contains marker `lzy-org-agent-hook`").

Commit after every task. Use the existing repo commit footer (Generated with Claude Code via Happy + Co-Authored-By lines).

---

## Task 1: Create module skeleton

**Files:**
- Create: `modules/lzy-org-agent.el`
- Modify: `modules/lzy-org.el` (add `(require 'lzy-org-agent)` near the bottom, after the agenda extras section, before the `provide` line)

**Step 1: Create the module skeleton**

Write `modules/lzy-org-agent.el`:

```elisp
;;; lzy-org-agent.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; Coding-agent (Claude, Codex) sessions backed by `:AGENT:` org items.
;; Sessions resume across Emacs/system restarts via the agent CLIs' own
;; session IDs stored in the AGENT_SESSION_ID property.
;;
;; See docs/plans/2026-05-10-org-agent-items-design.md for the full design.
;;;;;;;;;;;;;;;;;

;;; Code:

(require 'org)

(defgroup lzy/org-agent nil
  "Coding-agent sessions in org-mode."
  :group 'org)

(defcustom lzy/org-agent-state-dir
  (expand-file-name "var/org-agent/" user-emacs-directory)
  "Directory where agent hook state files live."
  :type 'directory
  :group 'lzy/org-agent)

(defun lzy/org-agent--ensure-state-dir ()
  "Create `lzy/org-agent-state-dir' if it does not exist."
  (unless (file-directory-p lzy/org-agent-state-dir)
    (make-directory lzy/org-agent-state-dir t)))

(lzy/org-agent--ensure-state-dir)

(provide 'lzy-org-agent)

;;; lzy-org-agent.el ends here
```

**Step 2: Wire into `lzy-org.el`**

In `modules/lzy-org.el`, just above the final `(provide 'lzy-org)` line, add:

```elisp
(require 'lzy-org-agent)
```

**Step 3: Verify the module loads**

Run from a terminal:

```bash
emacs -batch -L /Users/zhiyouliu/.emacs.d/modules -l lzy-org-agent --eval '(message "loaded; state-dir=%s" lzy/org-agent-state-dir)'
```

Expected: prints `loaded; state-dir=/Users/zhiyouliu/.emacs.d/var/org-agent/` and no errors. The directory should now exist on disk:

```bash
test -d ~/.emacs.d/var/org-agent && echo OK
```

Expected: prints `OK`.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el modules/lzy-org.el
git commit -m "lzy-org-agent: skeleton module + state-dir setup"
```

---

## Task 2: Add AGNT/INPT TODO sequence and faces

**Files:**
- Modify: `modules/lzy-org.el` (locate the existing `(setq org-todo-keywords ...)` block, currently around lines 197-199; locate the `org-todo-keyword-faces` block right after it)

**Step 1: Extend `org-todo-keywords`**

Find:

```elisp
(setq org-todo-keywords
      (quote ((sequence "TODO(t)" "NEXT(n)" "|" "DONE(d)")
              (sequence "WAITING(w@/!)" "HOLD(h@/!)" "|" "CANCELLED(c@/!)" "PHONE" "MEETING"))))
```

Add a third sequence:

```elisp
(setq org-todo-keywords
      (quote ((sequence "TODO(t)" "NEXT(n)" "|" "DONE(d)")
              (sequence "WAITING(w@/!)" "HOLD(h@/!)" "|" "CANCELLED(c@/!)" "PHONE" "MEETING")
              (sequence "AGNT(g)" "INPT(p)" "|" "DONE"))))
```

**Step 2: Extend `org-todo-keyword-faces`**

Find the existing faces block (currently around line 201-206). Add `AGNT` and `INPT`:

```elisp
("AGNT" :foreground "DeepSkyBlue" :weight bold)
("INPT" :foreground "magenta" :weight bold)
```

**Step 3: Verify**

Reload Emacs (or `M-x eval-buffer` in `lzy-org.el`). Open any `.org` file, create a heading, run `C-c C-t g` — heading should become `AGNT` with the new face. `C-c C-t p` → `INPT`.

```bash
git diff modules/lzy-org.el | head -30
```

**Step 4: Commit**

```bash
git add modules/lzy-org.el
git commit -m "lzy-org: add AGNT/INPT TODO sequence for agent items"
```

---

## Task 3: Mark agent properties as inheritable

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Add inheritance setup**

In `lzy-org-agent.el`, before the final `(provide ...)` line:

```elisp
(defconst lzy/org-agent--inherited-properties
  '("AGENT_TYPE" "AGENT_CWD" "AGENT_CMD" "AGENT_ARGS" "AGENT_HOST")
  "Agent properties that inherit from parent headings.
AGENT_SESSION_ID and AGENT_INITIALIZED are intentionally non-inheritable.")

(dolist (prop lzy/org-agent--inherited-properties)
  (add-to-list 'org-use-property-inheritance prop))
```

**Step 2: Verify**

Reload. In an `*scratch*` buffer:

```elisp
(member "AGENT_TYPE" org-use-property-inheritance)
```

Expected: returns non-nil.

**Step 3: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: register inheritable agent properties"
```

---

## Task 4: Define agent type registry (with ert)

**Files:**
- Modify: `modules/lzy-org-agent.el`
- Create: `test/lzy-org-agent/test-registry.el` (and the `test/lzy-org-agent/` directory)

**Step 1: Write the failing ert test**

Create `test/lzy-org-agent/test-registry.el`:

```elisp
;;; test-registry.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(ert-deftest lzy-org-agent-types-has-claude-and-codex ()
  (should (assq 'claude lzy/org-agent-types))
  (should (assq 'codex lzy/org-agent-types)))

(ert-deftest lzy-org-agent-types-claude-fields ()
  (let ((entry (cdr (assq 'claude lzy/org-agent-types))))
    (should (equal (plist-get entry :binary) "claude"))
    (should (eq (plist-get entry :pre-fill-id) t))
    (should (equal (plist-get entry :launch-fresh) '("--session-id" :id)))
    (should (equal (plist-get entry :launch-resume) '("--resume" :id)))
    (should (eq (plist-get entry :status-watcher) t))))

(ert-deftest lzy-org-agent-types-codex-fields ()
  (let ((entry (cdr (assq 'codex lzy/org-agent-types))))
    (should (equal (plist-get entry :binary) "codex"))
    (should (eq (plist-get entry :pre-fill-id) nil))
    (should (equal (plist-get entry :launch-fresh) '()))
    (should (equal (plist-get entry :launch-resume) '("resume" :id)))
    (should (eq (plist-get entry :status-watcher) nil))))

(provide 'test-registry)
```

**Step 2: Run the test — expect FAIL**

```bash
emacs -batch -L /Users/zhiyouliu/.emacs.d/modules -L /Users/zhiyouliu/.emacs.d/test/lzy-org-agent -l ert -l test-registry -f ert-run-tests-batch-and-exit
```

Expected: tests fail because `lzy/org-agent-types` is not defined.

**Step 3: Add the registry**

In `lzy-org-agent.el`, just before the inheritance block from Task 3:

```elisp
(defvar lzy/org-agent-types
  `((claude
     :binary "claude"
     :pre-fill-id t
     :launch-fresh ("--session-id" :id)
     :launch-resume ("--resume" :id)
     :post-launch nil
     :ensure-hooks lzy/org-agent--ensure-claude-hooks
     :status-watcher t)
    (codex
     :binary "codex"
     :pre-fill-id nil
     :launch-fresh ()
     :launch-resume ("resume" :id)
     :post-launch lzy/org-agent--capture-codex-session-id
     :ensure-hooks nil
     :status-watcher nil))
  "Registry of supported coding-agent types.
Each entry maps an agent symbol to a plist describing how to launch
and resume sessions. See docs/plans/2026-05-10-org-agent-items-design.md.")
```

The two function references (`lzy/org-agent--ensure-claude-hooks`,
`lzy/org-agent--capture-codex-session-id`) are forward references — they
will be defined in later tasks. Quoting them as symbols is fine; we only
funcall them at runtime once they exist.

**Step 4: Run tests — expect PASS**

```bash
emacs -batch -L /Users/zhiyouliu/.emacs.d/modules -L /Users/zhiyouliu/.emacs.d/test/lzy-org-agent -l ert -l test-registry -f ert-run-tests-batch-and-exit
```

Expected: all 3 tests pass.

**Step 5: Commit**

```bash
git add modules/lzy-org-agent.el test/lzy-org-agent/test-registry.el
git commit -m "lzy-org-agent: agent type registry (claude, codex)"
```

---

## Task 5: Add vterm dependency

**Files:**
- Modify: `modules/lzy-org-agent.el` — add a `use-package` block at the top of the file (after the `(require 'org)` line).

**Step 1: Add `use-package vterm`**

```elisp
(use-package vterm
  :ensure t
  :defer t)
```

`:defer t` because we only need vterm when the user actually launches an agent.

**Step 2: Verify it installs**

Restart Emacs interactively. The package should compile (one-time native build of `vterm-module`). Watch `*Messages*` for any errors.

```elisp
(featurep 'vterm)            ; nil — that's fine, we have :defer t
(package-installed-p 'vterm) ; t
```

If the native build fails on this machine (no `cmake`/`libtool`), install via `brew install cmake libtool` and retry. Don't proceed past this task until vterm is installed.

**Step 3: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: declare vterm dependency"
```

---

## Task 6: Property resolver `lzy/org-agent--at-point`

**Files:**
- Modify: `modules/lzy-org-agent.el`
- Create: `test/lzy-org-agent/test-at-point.el`

**Step 1: Write failing tests**

Create `test/lzy-org-agent/test-at-point.el`:

```elisp
;;; test-at-point.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defmacro lzy-org-agent--with-temp-org (text &rest body)
  "Insert TEXT into a temp org buffer, position point on the heading, run BODY."
  (declare (indent 1))
  `(with-temp-buffer
     (org-mode)
     (insert ,text)
     (goto-char (point-min))
     (re-search-forward "^\\*+ ")
     ,@body))

(ert-deftest lzy-org-agent-at-point-claude ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/Projects/foo
:AGENT_SESSION_ID: 0f9c4e21-aaaa-bbbb-cccc-dddddddddddd
:END:
"
    (let ((plist (lzy/org-agent--at-point)))
      (should (eq (plist-get plist :type) 'claude))
      (should (equal (plist-get plist :session-id)
                     "0f9c4e21-aaaa-bbbb-cccc-dddddddddddd"))
      (should (string-suffix-p "Projects/foo" (plist-get plist :cwd)))
      (should (equal (plist-get plist :buffer-name)
                     "*agent:claude:0f9c4e21*")))))

(ert-deftest lzy-org-agent-at-point-codex-no-session-yet ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: codex
:AGENT_CWD: ~/tmp
:END:
"
    (let ((plist (lzy/org-agent--at-point)))
      (should (eq (plist-get plist :type) 'codex))
      (should (null (plist-get plist :session-id)))
      ;; Buffer name uses the org-id of the heading as a placeholder when
      ;; no session id has been captured yet.
      (should (string-prefix-p "*agent:codex:" (plist-get plist :buffer-name))))))

(ert-deftest lzy-org-agent-at-point-not-on-agent-item ()
  (lzy-org-agent--with-temp-org
      "* TODO Plain item\n"
    (should-error (lzy/org-agent--at-point) :type 'user-error)))

(provide 'test-at-point)
```

**Step 2: Run — expect FAIL**

```bash
emacs -batch -L /Users/zhiyouliu/.emacs.d/modules -L /Users/zhiyouliu/.emacs.d/test/lzy-org-agent -l ert -l test-at-point -f ert-run-tests-batch-and-exit
```

Expected: 3 failures (function not defined).

**Step 3: Implement**

In `lzy-org-agent.el`:

```elisp
(defun lzy/org-agent--short-id (id)
  "Return the first 8 chars of ID, or ID itself if shorter."
  (if (and id (>= (length id) 8)) (substring id 0 8) (or id "????????")))

(defun lzy/org-agent--buffer-name (type id)
  "Buffer name for an agent of TYPE with session ID."
  (format "*agent:%s:%s*" (symbol-name type) (lzy/org-agent--short-id id)))

(defun lzy/org-agent--at-point ()
  "Return a plist describing the agent item at point.
Resolves properties with org's standard inheritance.

Plist keys: :type :cwd :cmd :args :session-id :initialized :buffer-name :marker.

Signals `user-error' if point is not on a heading tagged :AGENT:."
  (unless (and (org-at-heading-p)
               (member "AGENT" (org-get-tags nil t)))
    (user-error "Not on an :AGENT: heading"))
  (let* ((type-str (org-entry-get (point) "AGENT_TYPE" t))
         (type (and type-str (intern type-str)))
         (cwd-raw (org-entry-get (point) "AGENT_CWD" t))
         (cwd (and cwd-raw (expand-file-name cwd-raw)))
         (cmd (org-entry-get (point) "AGENT_CMD" t))
         (args (org-entry-get (point) "AGENT_ARGS" t))
         (session-id (org-entry-get (point) "AGENT_SESSION_ID"))
         (initialized (org-entry-get (point) "AGENT_INITIALIZED"))
         (id-for-buffer (or session-id (org-id-get-create))))
    (list :type type
          :cwd cwd
          :cmd cmd
          :args args
          :session-id session-id
          :initialized (and initialized (string= initialized "t"))
          :buffer-name (lzy/org-agent--buffer-name (or type 'claude) id-for-buffer)
          :marker (point-marker))))
```

**Step 4: Run — expect PASS**

```bash
emacs -batch -L /Users/zhiyouliu/.emacs.d/modules -L /Users/zhiyouliu/.emacs.d/test/lzy-org-agent -l ert -l test-at-point -f ert-run-tests-batch-and-exit
```

Expected: all 3 tests pass.

**Step 5: Commit**

```bash
git add modules/lzy-org-agent.el test/lzy-org-agent/test-at-point.el
git commit -m "lzy-org-agent: property resolver lzy/org-agent--at-point"
```

---

## Task 7: First Claude launch (fresh session, no resume yet)

This is the first task that touches vterm. We launch Claude with a pre-set
session ID and verify the buffer comes up.

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Implement `lzy/org-agent--build-command-args`**

```elisp
(defun lzy/org-agent--splice-id (template id)
  "Replace the keyword :id with ID in TEMPLATE list."
  (mapcar (lambda (part) (if (eq part :id) id part)) template))

(defun lzy/org-agent--build-cli-args (entry plist)
  "Build the CLI argument list for ENTRY (registry plist) and PLIST (item plist)."
  (let* ((id (plist-get plist :session-id))
         (initialized (plist-get plist :initialized))
         (template (if (and id initialized)
                       (plist-get entry :launch-resume)
                     (plist-get entry :launch-fresh)))
         (args (lzy/org-agent--splice-id template id))
         (extra (plist-get plist :args)))
    (when extra (setq args (append args (split-string-and-unquote extra))))
    args))
```

**Step 2: Implement `lzy/org-agent--launch`**

```elisp
(defun lzy/org-agent--launch (plist)
  "Launch an agent CLI in a fresh vterm buffer based on PLIST.
Returns the new buffer."
  (require 'vterm)
  (let* ((type (plist-get plist :type))
         (entry (cdr (assq type lzy/org-agent-types)))
         (_ (unless entry (user-error "Unknown AGENT_TYPE: %S" type)))
         (cwd (or (plist-get plist :cwd) default-directory))
         (binary (or (plist-get plist :cmd) (plist-get entry :binary)))
         (cli-args (lzy/org-agent--build-cli-args entry plist))
         (full-cmd (mapconcat #'shell-quote-argument
                              (cons binary cli-args) " "))
         (buffer-name (plist-get plist :buffer-name)))
    (let ((default-directory (file-name-as-directory cwd))
          (vterm-shell full-cmd)
          (vterm-buffer-name buffer-name))
      (vterm buffer-name))
    (get-buffer buffer-name)))
```

**Step 3: Manual verification**

In an org file, create a test heading:

```org
* AGNT Test Claude :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:AGENT_SESSION_ID: 0f9c4e21-aaaa-bbbb-cccc-111111111111
:END:
```

Position point on the heading and run:

```elisp
(lzy/org-agent--launch (lzy/org-agent--at-point))
```

Expected: a vterm buffer named `*agent:claude:0f9c4e21*` opens, runs
`claude --session-id 0f9c4e21-aaaa-bbbb-cccc-111111111111`, and you can
interact with it. `default-directory` of the buffer should be `~/tmp`.

Kill the buffer with `C-x k` when done. Don't worry about hooks yet —
those land in a later task.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: --launch fresh vterm session for an agent item"
```

---

## Task 8: Add `AGENT_INITIALIZED` flag flip + resume path

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Mark initialized after first launch**

Update `lzy/org-agent--launch` so that on a fresh launch (when
`(plist-get plist :initialized)` is nil), it writes `AGENT_INITIALIZED: t`
back to the org item:

```elisp
(defun lzy/org-agent--mark-initialized (marker)
  "Set AGENT_INITIALIZED=t on the heading at MARKER."
  (org-with-point-at marker
    (org-entry-put (point) "AGENT_INITIALIZED" "t")
    (save-buffer)))

;; In `lzy/org-agent--launch`, after the (vterm ...) call, add:
(unless (plist-get plist :initialized)
  (lzy/org-agent--mark-initialized (plist-get plist :marker)))
```

**Step 2: Manual verification — fresh launch**

Recreate the test heading from Task 7 (or remove the previously-set
`AGENT_INITIALIZED`). Run `(lzy/org-agent--launch (lzy/org-agent--at-point))`.
Expected: same as before, plus `AGENT_INITIALIZED: t` is written into the
property drawer and the org file is saved.

**Step 3: Manual verification — resume**

Kill the vterm buffer (`C-x k`). Move point back onto the heading and run
`(lzy/org-agent--launch (lzy/org-agent--at-point))` again. Expected: vterm
spawns `claude --resume <uuid>` (not `--session-id`). Watch the spawned
command via the buffer header line or `ps -ef | grep claude`.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: persist AGENT_INITIALIZED + resume path"
```

---

## Task 9: `lzy/org-agent-open` command (alive/dead/missing)

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Implement window helper**

```elisp
(defun lzy/org-agent--mru-window ()
  "Return an MRU non-sidebar window in the current frame, or nil."
  (or (get-mru-window nil nil t t)   ; non-selected, no-other (skips sidebars)
      (get-mru-window nil nil t)))   ; fallback: any non-selected
```

**Step 2: Implement `lzy/org-agent-open`**

```elisp
;;;###autoload
(defun lzy/org-agent-open ()
  "Open or relaunch the agent for the :AGENT: item at point.
- If the agent buffer exists and its process is alive, pop to it.
- If the buffer exists but the process is dead, kill the buffer and relaunch.
- Otherwise, launch a fresh session."
  (interactive)
  (let* ((plist (lzy/org-agent--at-point))
         (buffer-name (plist-get plist :buffer-name))
         (existing (get-buffer buffer-name))
         (alive (and existing
                     (with-current-buffer existing
                       (and (derived-mode-p 'vterm-mode)
                            (process-live-p (get-buffer-process existing))))))
         (target-window (lzy/org-agent--mru-window)))
    (cond
     (alive
      (if target-window
          (progn (select-window target-window)
                 (switch-to-buffer existing))
        (pop-to-buffer-same-window existing)))
     (t
      (when existing (kill-buffer existing))
      (let ((buf (lzy/org-agent--launch plist)))
        (when (and buf target-window)
          (select-window target-window)
          (switch-to-buffer buf)))))))
```

**Step 3: Manual verification**

1. With the test heading from Task 7, run `M-x lzy/org-agent-open`.
   Expected: vterm buffer opens in an MRU non-sidebar window.
2. Switch to another buffer. Run `M-x lzy/org-agent-open` from the org
   heading again. Expected: pops back to the existing buffer (no relaunch).
3. Kill the vterm buffer. Run `M-x lzy/org-agent-open` again. Expected:
   relaunches with `--resume <uuid>`.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: lzy/org-agent-open command"
```

---

## Task 10: Hook script generator + settings.json wiring

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Define hook-script content**

```elisp
(defconst lzy/org-agent--hook-script-name "lzy-org-agent-hook.sh")
(defconst lzy/org-agent--hook-marker "lzy-org-agent-hook"
  "Marker substring used to identify our hook in settings.json.")

(defun lzy/org-agent--claude-hooks-dir ()
  (expand-file-name "hooks/" (or (getenv "CLAUDE_CONFIG_DIR")
                                 (expand-file-name "~/.claude/"))))

(defun lzy/org-agent--claude-settings-path ()
  (expand-file-name "settings.json" (or (getenv "CLAUDE_CONFIG_DIR")
                                        (expand-file-name "~/.claude/"))))

(defun lzy/org-agent--hook-script-path ()
  (expand-file-name lzy/org-agent--hook-script-name
                    (lzy/org-agent--claude-hooks-dir)))

(defun lzy/org-agent--hook-script-content ()
  "POSIX shell hook script. Reads JSON from stdin, writes state file."
  (format "\
#!/bin/sh
# %s
# Auto-generated by lzy-org-agent.el. Do not edit by hand.
# Reads Claude hook JSON from stdin, writes a state file Emacs watches.
set -eu
STATE_DIR=%s
mkdir -p \"$STATE_DIR\"

input=$(cat)

if command -v jq >/dev/null 2>&1; then
  session=$(printf '%%s' \"$input\" | jq -r '.session_id // empty')
  event=$(printf '%%s' \"$input\" | jq -r '.hook_event_name // empty')
elif command -v python3 >/dev/null 2>&1; then
  session=$(printf '%%s' \"$input\" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get(\"session_id\",\"\"))')
  event=$(printf '%%s' \"$input\" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get(\"hook_event_name\",\"\"))')
else
  exit 0
fi

[ -z \"$session\" ] && exit 0

case \"$event\" in
  PreToolUse|UserPromptSubmit) state=AGNT ;;
  Notification|PermissionRequest|Stop) state=INPT ;;
  *) state=INPT ;;
esac

ts=$(date +%%s)
tmp=$(mktemp \"$STATE_DIR/.tmp.XXXXXX\")
printf '{\"state\":\"%%s\",\"ts\":%%s,\"event\":\"%%s\"}' \"$state\" \"$ts\" \"$event\" > \"$tmp\"
mv \"$tmp\" \"$STATE_DIR/$session.json\"
"
          lzy/org-agent--hook-marker
          (shell-quote-argument
           (directory-file-name lzy/org-agent-state-dir))))
```

**Step 2: Implement `lzy/org-agent--ensure-hook-script`**

```elisp
(defun lzy/org-agent--ensure-hook-script ()
  "Write the Claude hook script to ~/.claude/hooks/.
Idempotent: rewrites only if content differs."
  (let* ((dir (lzy/org-agent--claude-hooks-dir))
         (path (lzy/org-agent--hook-script-path))
         (desired (lzy/org-agent--hook-script-content))
         (current (when (file-readable-p path)
                    (with-temp-buffer (insert-file-contents path) (buffer-string)))))
    (unless (file-directory-p dir) (make-directory dir t))
    (unless (equal current desired)
      (with-temp-file path (insert desired))
      (set-file-modes path #o755))
    path))
```

**Step 3: Implement settings.json merge**

```elisp
(defun lzy/org-agent--read-settings ()
  (let ((path (lzy/org-agent--claude-settings-path)))
    (if (file-readable-p path)
        (with-temp-buffer
          (insert-file-contents path)
          (let ((json-object-type 'alist)
                (json-array-type 'list))
            (json-read)))
      '())))

(defun lzy/org-agent--write-settings (settings)
  (let ((path (lzy/org-agent--claude-settings-path))
        (json-encoding-pretty-print t))
    (with-temp-file path (insert (json-encode settings)))
    (set-file-modes path #o600)))

(defun lzy/org-agent--hook-already-installed-p (hook-groups)
  (cl-some
   (lambda (group)
     (let ((hooks (alist-get 'hooks group)))
       (cl-some
        (lambda (h) (and (string= (alist-get 'type h) "command")
                         (string-match-p lzy/org-agent--hook-marker
                                         (or (alist-get 'command h) ""))))
        hooks)))
   hook-groups))

(defun lzy/org-agent--ensure-hook-event (settings event command)
  "Add COMMAND under hooks.EVENT in SETTINGS if our marker isn't present.
Returns possibly-modified SETTINGS."
  (let* ((hooks (or (alist-get 'hooks settings) '()))
         (groups (or (alist-get event hooks) '())))
    (unless (lzy/org-agent--hook-already-installed-p groups)
      (push `((matcher . "")
              (hooks . (((type . "command")
                         (command . ,command)
                         (timeout . 5)))))
            groups)
      (setf (alist-get event hooks) groups)
      (setf (alist-get 'hooks settings) hooks))
    settings))

(defun lzy/org-agent--ensure-claude-hooks ()
  "Install hook script and wire all four events into ~/.claude/settings.json.
Idempotent."
  (let* ((script (lzy/org-agent--ensure-hook-script))
         (cmd (format "sh %s" (shell-quote-argument script)))
         (settings (lzy/org-agent--read-settings)))
    (dolist (event '(Stop PreToolUse UserPromptSubmit Notification PermissionRequest))
      (setq settings (lzy/org-agent--ensure-hook-event settings event cmd)))
    (lzy/org-agent--write-settings settings)))
```

**Step 4: Wire into launch**

In `lzy/org-agent--launch`, before `(vterm buffer-name)`, add:

```elisp
(when-let ((ensurer (plist-get entry :ensure-hooks)))
  (when (fboundp ensurer) (funcall ensurer)))
```

(`when (fboundp ensurer)` is defensive — for codex `:ensure-hooks` is `nil`.)

**Step 5: Manual verification**

1. Back up your existing `~/.claude/settings.json` first:
   ```bash
   cp ~/.claude/settings.json ~/.claude/settings.json.pre-lzy-org-agent.bak
   ```
2. Run a Claude agent open from a test heading. After launch:
   ```bash
   ls -la ~/.claude/hooks/lzy-org-agent-hook.sh   # should be 0755
   grep -c lzy-org-agent-hook ~/.claude/settings.json   # should be >= 4
   ```
3. Run `lzy/org-agent--ensure-claude-hooks` again from `*scratch*`. Expected:
   the count stays the same (no duplicates). Diff settings.json against
   itself before/after — should be byte-identical.
4. Send Claude a message and watch the state dir:
   ```bash
   ls ~/.emacs.d/var/org-agent/
   cat ~/.emacs.d/var/org-agent/<uuid>.json
   ```
   Expected: a `<session-id>.json` appears with `{"state":"AGNT",...}`
   then flips to `INPT` after Claude finishes its response.

**Step 6: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: install Claude hooks that write state files"
```

---

## Task 11: Session-id → marker lookup (with ert)

**Files:**
- Modify: `modules/lzy-org-agent.el`
- Create: `test/lzy-org-agent/test-marker-lookup.el`

**Step 1: Write failing tests**

```elisp
;;; test-marker-lookup.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(ert-deftest lzy-org-agent-marker-lookup-finds-by-session-id ()
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* AGNT One :AGENT:\n:PROPERTIES:\n:AGENT_SESSION_ID: id-aaa\n:END:\n"
                    "* AGNT Two :AGENT:\n:PROPERTIES:\n:AGENT_SESSION_ID: id-bbb\n:END:\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil)
                 (marker (lzy/org-agent--marker-for-session "id-bbb")))
            (should (markerp marker))
            (org-with-point-at marker
              (should (string-match-p "Two" (org-get-heading t t))))))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-marker-lookup-returns-nil-when-missing ()
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp (insert "* TODO Plain\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil))
            (should (null (lzy/org-agent--marker-for-session "id-zzz")))))
      (delete-file tmp))))

(provide 'test-marker-lookup)
```

**Step 2: Run — expect FAIL**

```bash
emacs -batch -L /Users/zhiyouliu/.emacs.d/modules -L /Users/zhiyouliu/.emacs.d/test/lzy-org-agent -l ert -l test-marker-lookup -f ert-run-tests-batch-and-exit
```

**Step 3: Implement**

```elisp
(defvar lzy/org-agent--marker-cache nil
  "Alist of (session-id . marker) lazily built from org-agenda-files.")

(defun lzy/org-agent--rebuild-marker-cache ()
  (setq lzy/org-agent--marker-cache nil)
  (dolist (file (org-agenda-files))
    (when (file-readable-p file)
      (with-current-buffer (find-file-noselect file)
        (org-with-wide-buffer
         (org-map-entries
          (lambda ()
            (let ((id (org-entry-get (point) "AGENT_SESSION_ID")))
              (when (and id (member "AGENT" (org-get-tags nil t)))
                (push (cons id (point-marker)) lzy/org-agent--marker-cache))))
          nil 'file))))))

(defun lzy/org-agent--marker-for-session (id)
  "Return marker for the heading whose AGENT_SESSION_ID equals ID, or nil."
  (unless lzy/org-agent--marker-cache
    (lzy/org-agent--rebuild-marker-cache))
  (or (cdr (assoc id lzy/org-agent--marker-cache))
      (progn (lzy/org-agent--rebuild-marker-cache)
             (cdr (assoc id lzy/org-agent--marker-cache)))))

(defun lzy/org-agent--invalidate-marker-cache ()
  (setq lzy/org-agent--marker-cache nil))

;; Invalidate after-save on org files.
(add-hook 'org-mode-hook
          (lambda ()
            (add-hook 'after-save-hook
                      #'lzy/org-agent--invalidate-marker-cache nil t)))
```

**Step 4: Run — expect PASS**

```bash
emacs -batch -L /Users/zhiyouliu/.emacs.d/modules -L /Users/zhiyouliu/.emacs.d/test/lzy-org-agent -l ert -l test-marker-lookup -f ert-run-tests-batch-and-exit
```

**Step 5: Commit**

```bash
git add modules/lzy-org-agent.el test/lzy-org-agent/test-marker-lookup.el
git commit -m "lzy-org-agent: cached session-id -> marker lookup"
```

---

## Task 12: File-notify watcher → org keyword update

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Implement watcher**

```elisp
(require 'filenotify)
(require 'json)

(defvar lzy/org-agent--watch-descriptor nil)

(defun lzy/org-agent--read-state-file (path)
  (when (file-readable-p path)
    (with-temp-buffer
      (insert-file-contents path)
      (let ((json-object-type 'alist))
        (ignore-errors (json-read))))))

(defun lzy/org-agent--apply-state (session-id state)
  "Set the org item with SESSION-ID to STATE keyword (\"AGNT\"/\"INPT\")."
  (let ((marker (lzy/org-agent--marker-for-session session-id)))
    (when (and marker (member state '("AGNT" "INPT" "DONE")))
      (org-with-point-at marker
        (let ((org-after-todo-state-change-hook nil)
              (org-log-done nil))
          (org-todo state))
        (save-buffer)))))

(defun lzy/org-agent--state-changed (event)
  "file-notify EVENT handler for the agent state directory."
  (pcase event
    (`(,_ ,(or 'created 'changed) ,path)
     (when (string-suffix-p ".json" path)
       (let* ((data (lzy/org-agent--read-state-file path))
              (state (alist-get 'state data))
              (session-id (file-name-base path)))
         (when state
           (lzy/org-agent--apply-state session-id state)))))
    (_ nil)))

(defun lzy/org-agent--start-watcher ()
  "Start (or restart) the file-notify watch on the state dir."
  (when lzy/org-agent--watch-descriptor
    (file-notify-rm-watch lzy/org-agent--watch-descriptor))
  (lzy/org-agent--ensure-state-dir)
  (setq lzy/org-agent--watch-descriptor
        (file-notify-add-watch
         lzy/org-agent-state-dir
         '(change)
         #'lzy/org-agent--state-changed)))

(defun lzy/org-agent--catch-up ()
  "Read every existing state file and apply it (for state changes that
happened while Emacs was off)."
  (dolist (path (directory-files lzy/org-agent-state-dir t "\\.json\\'"))
    (let* ((data (lzy/org-agent--read-state-file path))
           (state (and data (alist-get 'state data)))
           (session-id (file-name-base path)))
      (when state
        (lzy/org-agent--apply-state session-id state)))))

;; Start watcher and catch up on module load.
(lzy/org-agent--start-watcher)
(run-with-idle-timer 2 nil #'lzy/org-agent--catch-up)
```

**Step 2: Manual verification**

1. Reload the module.
2. Manually drop a state file:
   ```bash
   echo '{"state":"AGNT","ts":1736512000,"event":"PreToolUse"}' > \
     ~/.emacs.d/var/org-agent/0f9c4e21-aaaa-bbbb-cccc-111111111111.json
   ```
3. Open the test org file with the matching `AGENT_SESSION_ID`. The
   keyword should flip to `AGNT`. Repeat with `INPT`.
4. Close Emacs, drop a different state file, reopen Emacs. After ~2s the
   catch-up scan should apply it.

**Step 3: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: file-notify watcher flips org keyword on state file"
```

---

## Task 13: `lzy/org-agent-kill` command

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Implement**

```elisp
;;;###autoload
(defun lzy/org-agent-kill ()
  "Kill the agent buffer for the :AGENT: item at point.
Sends '/exit' to the vterm, kills the buffer, and removes the state file.
Leaves the org keyword unchanged."
  (interactive)
  (let* ((plist (lzy/org-agent--at-point))
         (buffer-name (plist-get plist :buffer-name))
         (session-id (plist-get plist :session-id))
         (buf (get-buffer buffer-name)))
    (when buf
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when (and (derived-mode-p 'vterm-mode)
                     (process-live-p (get-buffer-process buf)))
            (vterm-send-string "/exit")
            (vterm-send-return))))
      ;; Give the agent ~2s to exit cleanly, then force-kill.
      (run-at-time 2 nil
                   (lambda ()
                     (when (buffer-live-p buf)
                       (let ((kill-buffer-query-functions nil))
                         (kill-buffer buf))))))
    (when session-id
      (let ((path (expand-file-name (concat session-id ".json")
                                    lzy/org-agent-state-dir)))
        (when (file-exists-p path) (delete-file path))))
    (message "Killed agent: %s" buffer-name)))
```

**Step 2: Manual verification**

Open a Claude agent. Run `M-x lzy/org-agent-kill`. Expected: vterm buffer
shows `/exit` typed, then disappears within a few seconds. The state
file under `~/.emacs.d/var/org-agent/` is gone. The org keyword stays
where it was.

**Step 3: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: lzy/org-agent-kill"
```

---

## Task 14: Capture template

**Files:**
- Modify: `modules/lzy-org-agent.el`
- Modify: `modules/lzy-org.el` — find the `org-capture-templates` setq (around line 257-293) and add the new `("c" ...)` entry.

**Step 1: Implement template helpers**

In `lzy-org-agent.el`:

```elisp
(defun lzy/org-agent--capture-uuid ()
  "Return a fresh UUID for use in capture templates (claude only)."
  (require 'org-id)
  (org-id-uuid))

(defun lzy/org-agent--capture-template-string ()
  "Return the org-capture template body string with ${TYPE}/${UUID}/${CWD}
slots filled in based on a quick prompt."
  (let* ((type (completing-read "Agent type: " '("claude" "codex") nil t "claude"))
         (uuid (if (string= type "claude") (lzy/org-agent--capture-uuid) ""))
         (cwd (read-directory-name "Working directory: " default-directory)))
    (format "* AGNT %%? :AGENT:
:PROPERTIES:
:AGENT_TYPE: %s
:AGENT_CWD: %s
%s:END:
" type cwd
         (if (string= uuid "") "" (format ":AGENT_SESSION_ID: %s\n" uuid)))))
```

**Step 2: Add template to org-capture**

In `lzy-org.el`, find `(setq org-capture-templates ...)`. Add an entry; the
existing tail of templates lives somewhere you can see in your config.
Place this just before the closing paren of the templates list:

```elisp
("c" "Coding agent" entry
 (file+headline org-default-notes-file "Agents")
 (function lzy/org-agent--capture-template-string))
```

If the file/headline target doesn't exist in your `org-default-notes-file`,
adjust to a target you prefer (e.g. file `inbox.org`).

**Step 3: Manual verification**

`C-c c c` (org-capture, dispatch key `c`). Expected: prompted for type,
prompted for cwd; template inserts an `AGNT` heading with the right
properties. For claude, `AGENT_SESSION_ID` is pre-filled; for codex, no
session-id property yet.

After capture, run `M-x lzy/org-agent-open` from the new heading. For
claude, it launches with `--session-id <uuid>`. For codex, plain `codex`
(UUID capture lands in the next task).

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el modules/lzy-org.el
git commit -m "lzy-org-agent: capture template for new :AGENT: items"
```

---

## Task 15: Codex post-launch UUID capture

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Implement helpers**

```elisp
(defcustom lzy/org-agent-codex-sessions-dir
  (expand-file-name "~/.codex/sessions/")
  "Top-level directory under which codex writes session rollout files."
  :type 'directory
  :group 'lzy/org-agent)

(defun lzy/org-agent--codex-rollouts-newer-than (cutoff)
  "Return list of rollout files (file . mtime) newer than CUTOFF."
  (let (results)
    (dolist (path (directory-files-recursively
                   lzy/org-agent-codex-sessions-dir
                   "rollout-.*\\.jsonl\\'"))
      (let ((mtime (file-attribute-modification-time
                    (file-attributes path))))
        (when (time-less-p cutoff mtime)
          (push (cons path mtime) results))))
    (sort results (lambda (a b) (time-less-p (cdr b) (cdr a))))))

(defun lzy/org-agent--codex-rollout-cwd (path)
  "Peek line 1 of a codex rollout JSONL and return its `cwd', if any."
  (with-temp-buffer
    (insert-file-contents path nil 0 8192)
    (goto-char (point-min))
    (let ((json-object-type 'alist))
      (ignore-errors
        (alist-get 'cwd (json-read))))))

(defun lzy/org-agent--codex-rollout-uuid (filename)
  "Extract the trailing UUID from a codex rollout filename."
  (when (string-match "rollout-.*-\\([0-9a-fA-F-]\\{36\\}\\)\\.jsonl\\'" filename)
    (match-string 1 filename)))

(defun lzy/org-agent--capture-codex-session-id (plist)
  "Find codex's auto-generated session UUID by mtime-diffing
~/.codex/sessions/. Writes AGENT_SESSION_ID back to the org item.
Retries 3 times over ~10s. PLIST is the resolved item plist; the relevant
keys are :marker and :cwd."
  (let* ((before (current-time))
         (target-cwd (and (plist-get plist :cwd)
                          (file-truename
                           (expand-file-name (plist-get plist :cwd)))))
         (marker (plist-get plist :marker))
         (attempt 0)
         (timer-cell (list nil)))
    (cl-labels
        ((tick ()
           (let* ((news (lzy/org-agent--codex-rollouts-newer-than before))
                  (matched
                   (cl-find-if
                    (lambda (entry)
                      (let ((rcwd (lzy/org-agent--codex-rollout-cwd (car entry))))
                        (and rcwd
                             (equal (file-truename (expand-file-name rcwd))
                                    target-cwd))))
                    news))
                  (uuid (and matched (lzy/org-agent--codex-rollout-uuid
                                      (car matched)))))
             (cond
              (uuid
               (org-with-point-at marker
                 (org-entry-put (point) "AGENT_SESSION_ID" uuid)
                 (save-buffer))
               (message "Codex session captured: %s" uuid))
              ((>= (cl-incf attempt) 3)
               (message "Codex session UUID not captured automatically. Run M-x lzy/org-agent-relink-codex."))
              (t
               (setcar timer-cell (run-at-time 3 nil #'tick)))))))
      (setcar timer-cell (run-at-time 3 nil #'tick)))))
```

**Step 2: Wire it via the registry's `:post-launch` slot**

In `lzy/org-agent--launch`, after the `(vterm buffer-name)` and the
`mark-initialized` call, add:

```elisp
(when-let ((post (plist-get entry :post-launch)))
  (when (fboundp post) (funcall post plist)))
```

**Step 3: Manual verification**

1. Capture a fresh codex item via `C-c c c`. AGENT_SESSION_ID should be
   absent.
2. Run `M-x lzy/org-agent-open`. Codex launches in a vterm.
3. Type a quick prompt and let codex respond (any short message).
4. Within ~10 seconds, the org property drawer should grow an
   `AGENT_SESSION_ID` line. Verify with `C-c C-x p` or just look at the
   drawer.
5. Kill the buffer (`M-x lzy/org-agent-kill`). Run `M-x lzy/org-agent-open`
   again — this time it should run `codex resume <uuid>` and show the
   prior conversation.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: capture codex session UUID post-launch"
```

---

## Task 16: `lzy/org-agent-relink-codex` recovery command

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Implement**

```elisp
;;;###autoload
(defun lzy/org-agent-relink-codex ()
  "Manually pick a codex session UUID and write it to the :AGENT: item at point.
Use this when the post-launch UUID capture failed (race, multiple sessions,
etc.). Lists rollout files newer than the heading's earliest plausible
timestamp; user picks; UUID is written to AGENT_SESSION_ID."
  (interactive)
  (let* ((plist (lzy/org-agent--at-point))
         (marker (plist-get plist :marker))
         (target-cwd (and (plist-get plist :cwd)
                          (file-truename
                           (expand-file-name (plist-get plist :cwd)))))
         (rollouts (directory-files-recursively
                    lzy/org-agent-codex-sessions-dir
                    "rollout-.*\\.jsonl\\'"))
         (filtered
          (cl-remove-if-not
           (lambda (path)
             (let ((rcwd (lzy/org-agent--codex-rollout-cwd path)))
               (and rcwd
                    (equal (file-truename (expand-file-name rcwd))
                           target-cwd))))
           rollouts))
         (sorted
          (sort filtered
                (lambda (a b)
                  (time-less-p
                   (file-attribute-modification-time (file-attributes b))
                   (file-attribute-modification-time (file-attributes a))))))
         (choice (completing-read "Pick codex rollout: "
                                  (mapcar #'file-name-nondirectory sorted) nil t))
         (path (cl-find choice sorted :key #'file-name-nondirectory :test #'equal))
         (uuid (lzy/org-agent--codex-rollout-uuid path)))
    (unless uuid (user-error "Could not extract UUID from %s" choice))
    (org-with-point-at marker
      (org-entry-put (point) "AGENT_SESSION_ID" uuid)
      (save-buffer))
    (message "Linked codex UUID: %s" uuid)))
```

**Step 2: Manual verification**

Force a failure: capture a codex item, launch it, but kill it within 1
second so the post-launch capture's first attempt finds the rollout but
the cwd check fails (or just delete the captured `AGENT_SESSION_ID`
manually). Run `M-x lzy/org-agent-relink-codex`. Expected: completing-read
listing recent codex rollouts whose cwd matches; pick one; property is
set.

**Step 3: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: lzy/org-agent-relink-codex recovery"
```

---

## Task 17: `lzy/org-agent-list` agenda view

**Files:**
- Modify: `modules/lzy-org-agent.el`
- Modify: `modules/lzy-org.el` — find the `org-agenda-custom-commands` setq (around line 489); add the `("A" ...)` entry.

**Step 1: Implement custom view**

In `lzy-org.el`, add to `org-agenda-custom-commands`:

```elisp
("A" "Coding agents"
 ((tags "AGENT/-DONE"
        ((org-agenda-overriding-header "Coding agent sessions")
         (org-agenda-prefix-format
          '((tags . " %i %-30:c %-7s ")))))))
```

**Step 2: Manual verification**

`C-c a A`. Expected: a tags view listing every `:AGENT:` item not yet
DONE with its keyword (AGNT/INPT) visible. Standard agenda navigation
works. RET jumps to the heading via your `lzy/org-agenda-switch-to`.

**Step 3: Commit**

```bash
git add modules/lzy-org.el
git commit -m "lzy-org: agenda dispatch A for :AGENT: items"
```

---

## Task 18: `lzy/org-agent-gc` orphan cleanup

**Files:**
- Modify: `modules/lzy-org-agent.el`

**Step 1: Implement**

```elisp
;;;###autoload
(defun lzy/org-agent-gc ()
  "Delete state files in `lzy/org-agent-state-dir' that have no matching
:AGENT: item in `org-agenda-files'. Reports the count."
  (interactive)
  (lzy/org-agent--rebuild-marker-cache)
  (let ((known (mapcar #'car lzy/org-agent--marker-cache))
        (deleted 0))
    (dolist (path (directory-files lzy/org-agent-state-dir t "\\.json\\'"))
      (let ((session-id (file-name-base path)))
        (unless (member session-id known)
          (delete-file path)
          (cl-incf deleted))))
    (message "Removed %d orphaned state file(s)" deleted)))
```

**Step 2: Manual verification**

Drop a fake state file with a UUID that doesn't match any heading:

```bash
echo '{"state":"AGNT","ts":0,"event":"x"}' > ~/.emacs.d/var/org-agent/orphan-test.json
```

Run `M-x lzy/org-agent-gc`. Expected message: `Removed 1 orphaned state file(s)`. Real agent state files (whose UUIDs match real headings) should remain.

**Step 3: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: lzy/org-agent-gc to clean orphaned state files"
```

---

## Task 19: Final smoke test + README note (optional)

**Files:**
- (Optional) Modify: `modules/lzy-org-agent.el` header — add a short usage block.

**Step 1: End-to-end Claude flow**

1. `C-c c c` → claude → cwd `~/Projects/something`. Heading appears with `AGNT` keyword and `AGENT_SESSION_ID` pre-filled.
2. `M-x lzy/org-agent-open`. Claude launches.
3. Type a prompt. Watch the heading flip from `AGNT` (running) → `INPT` (turn done) in the org file. The state files live under `~/.emacs.d/var/org-agent/`.
4. Restart Emacs. Run `M-x lzy/org-agent-open` from the heading. Should resume the same session via `claude --resume <uuid>`.
5. `M-x lzy/org-agent-kill` to tear down.
6. `M-x lzy/org-agent-gc` to clean up the state file.

**Step 2: End-to-end Codex flow**

1. `C-c c c` → codex → cwd. Heading appears, no `AGENT_SESSION_ID`.
2. `M-x lzy/org-agent-open`. Codex launches. Send a prompt, get a reply.
3. Within ~10s, the heading's drawer grows `AGENT_SESSION_ID`.
4. Kill, restart Emacs, `lzy/org-agent-open` → `codex resume <uuid>`.

**Step 3: Commit only if you added the usage header**

```bash
git add modules/lzy-org-agent.el
git commit -m "lzy-org-agent: usage notes in module header"
```

---

## Notes for the executor

- **Forward function references** in the `lzy/org-agent-types` defvar (Task 4) are fine because elisp resolves them at funcall time. Don't worry about the order if Emacs balks.
- **Don't skip the manual verification steps.** This module is heavy on I/O (file watchers, hook installs, vterm spawns) — ert tests cover only the pure-elisp helpers.
- **Back up `~/.claude/settings.json`** before Task 10 in case the merge logic misbehaves; the marker-based filter should be safe but it's the only file we mutate outside this repo.
- **vterm native build**: if Task 5 fails, install `cmake` and `libtool` (`brew install cmake libtool`) and let `vterm`'s post-install build run.
- All commits use the existing repo footer:
  ```
  Generated with [Claude Code](https://claude.ai/code)
  via [Happy](https://happy.engineering)

  Co-Authored-By: Claude <noreply@anthropic.com>
  Co-Authored-By: Happy <yesreply@happy.engineering>
  ```
- After every task: stop, hand control back, get review. Don't batch tasks.
