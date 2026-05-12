# Sidebar `C-c o`: promote-on-demand into agent item — Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Add a sidebar-buffer-only `C-c o` binding that opens (or promotes-and-opens) an agent for the heading at point, reusing the existing capture flow's prompt logic.

**Architecture:** Promote-on-demand is a no-op preamble at the top of `lzy/org-agent-open` — when the heading lacks `:AGENT:`, it resolves agent properties via `org-entry-get … t` (point's inheritance), prompts only for what's missing using a new shared helper, writes them to the heading, adds the `:AGENT:` tag, and flips to `AGNT`. The existing capture template is refactored to use the same prompt helper. The sidebar binding lives in a new buffer-local minor mode enabled by `org-agenda-finalize-hook` based on buffer name.

**Tech Stack:** Emacs Lisp, org-mode, org-agenda, eat (for agent terminals — unchanged by this plan).

**Source design:** `docs/plans/2026-05-12-sidebar-agent-promote-design.md`

**Verification model:** This repo has no automated test suite. Each task verifies via (a) `emacs --batch -Q -L modules -l <file> --eval '...'` byte-compile + load, plus (b) an interactive manual smoke check in a live Emacs.

---

## Task 1: Extract shared prompt helper

**Files:**
- Modify: `modules/lzy-org-agent.el` — add new defun after `lzy/org-agent--capture-uuid` at line 513.

**Step 1: Add `lzy/org-agent--prompt-for-properties`**

Insert immediately after the closing paren of `lzy/org-agent--capture-uuid` (line 513):

```elisp
(defun lzy/org-agent--prompt-for-properties (&optional type-default cwd-default)
  "Prompt for AGENT_TYPE and AGENT_CWD; return plist (:type :cwd).
TYPE-DEFAULT seeds the completing-read default (when `claude' or `codex').
CWD-DEFAULT seeds the directory prompt; falls back to `default-directory'.
CWD is normalized via `directory-file-name'+`expand-file-name'."
  (let* ((td (if (member type-default '("claude" "codex"))
                 type-default "claude"))
         (type (completing-read "Agent type: "
                                '("claude" "codex") nil t td))
         (cwd-init (or (and cwd-default
                            (file-name-as-directory
                             (expand-file-name cwd-default)))
                       default-directory))
         (cwd-raw (read-directory-name "Working directory: " cwd-init))
         (cwd (directory-file-name (expand-file-name cwd-raw))))
    (list :type type :cwd cwd)))
```

**Step 2: Byte-compile to catch syntax errors**

Run: `emacs --batch -Q -L modules -f batch-byte-compile modules/lzy-org-agent.el 2>&1 | tail -20`

Expected: No errors. Warnings about free variables / forward references are pre-existing and acceptable; new warnings tied to this function are not.

**Step 3: Smoke-test interactively (manual)**

In a live Emacs with the config loaded:
```
M-: (lzy/org-agent--prompt-for-properties)  RET
```
Expected: First prompt `Agent type: ` defaults to `claude`. Second prompt `Working directory: ` defaults to current `default-directory`. Return value (in `*Messages*`) is `(:type "claude" :cwd "/some/path")` with no trailing slash on cwd.

Try `(lzy/org-agent--prompt-for-properties "codex" "/tmp/")` — type default should be `codex`, cwd prompt initial should be `/tmp/`.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "$(cat <<'EOF'
lzy-org-agent: extract --prompt-for-properties helper

Pulls the (completing-read + read-directory-name) pair used by the
capture template into a standalone function so a later promote-on-demand
flow can reuse it. No behavior change — capture flow does not call the
helper yet.

EOF
)"
```

---

## Task 2: Refactor capture template to use the shared helper

**Files:**
- Modify: `modules/lzy-org-agent.el:539-572` — `lzy/org-agent--capture-template-string`.

**Step 1: Replace the body**

Replace the entire `lzy/org-agent--capture-template-string` defun (lines 539-572) with:

```elisp
(defun lzy/org-agent--capture-template-string ()
  "Return the org-capture template body string with ${TYPE}/${UUID}/${CWD}
slots filled in based on user prompts. Called as a function-form template
in `org-capture-templates'.

When invoked through the sidebar/agenda capture flow (i.e.
`lzy/--agenda-capture-anchor' points at a live org heading), inherit
defaults for AGENT_TYPE and AGENT_CWD by walking up from the anchor
heading: the first non-nil value found along the parent chain becomes
the prompt's default. Otherwise fall back to the previous defaults."
  (let* ((inherited-type (lzy/org-agent--inherit-from-anchor "AGENT_TYPE"))
         (inherited-cwd  (lzy/org-agent--inherit-from-anchor "AGENT_CWD"))
         (props (lzy/org-agent--prompt-for-properties inherited-type inherited-cwd))
         (type  (plist-get props :type))
         (cwd   (plist-get props :cwd))
         (uuid  (if (string= type "claude") (lzy/org-agent--capture-uuid) "")))
    (format "* AGNT %%? :AGENT:
:PROPERTIES:
:AGENT_TYPE: %s
:AGENT_CWD: %s
%s:END:
"
            type
            cwd
            (if (string= uuid "")
                ""
              (format ":AGENT_SESSION_ID: %s\n" uuid)))))
```

**Step 2: Byte-compile**

Run: `emacs --batch -Q -L modules -f batch-byte-compile modules/lzy-org-agent.el 2>&1 | tail -20`

Expected: No new errors or warnings tied to `--capture-template-string`.

**Step 3: Manual smoke-test the capture flow**

In live Emacs:
1. Open an org file with an existing `:AGENT:` heading that has `AGENT_TYPE` and `AGENT_CWD` properties.
2. Position point on a child of that heading.
3. Invoke the agent capture flow (the same way you do today — typically `M-RET` in the sidebar, or whatever binding triggers `lzy/--agenda-capture` with an `:AGENT:` template).
4. Expected: `Agent type: ` prompt defaults to the parent's `AGENT_TYPE`. `Working directory: ` prompt initial value is the parent's `AGENT_CWD` (with trailing slash from `file-name-as-directory`).
5. Confirm both prompts → resulting heading has the chosen type, cwd (normalized, no trailing slash), and for claude a `AGENT_SESSION_ID` UUID. Identical to pre-refactor behavior.

Also test from a non-agent context (point on a plain heading, capture-anchor unset / no inherited values): both prompts should show `claude` and `default-directory` as defaults.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "$(cat <<'EOF'
lzy-org-agent: capture template uses --prompt-for-properties

Replaces the inline (completing-read + read-directory-name) with a
call to the shared helper. No user-facing behavior change.

EOF
)"
```

---

## Task 3: Add `lzy/org-agent--promote-heading`

**Files:**
- Modify: `modules/lzy-org-agent.el` — new defun immediately before `lzy/org-agent-open` (line 295).

**Step 1: Insert the function**

Find `(defun lzy/org-agent-open ()` at line 295 and insert before it:

```elisp
(defun lzy/org-agent--promote-heading ()
  "Promote the heading at point into an :AGENT: item.
No-op if the heading already carries the `:AGENT:' tag directly.
Otherwise: resolve AGENT_TYPE/AGENT_CWD from heading or inherited
properties, prompt only for what's missing, write them to the
heading, pre-fill a fresh AGENT_SESSION_ID for claude when absent,
add the :AGENT: tag, and flip TODO state to AGNT.

Errors if point is not on a heading."
  (unless (org-at-heading-p)
    (user-error "Not on a heading"))
  (unless (member "AGENT" (org-get-tags nil t))
    (let* ((existing-type (org-entry-get (point) "AGENT_TYPE" t))
           (existing-cwd  (org-entry-get (point) "AGENT_CWD" t))
           (props (if (and existing-type existing-cwd)
                      (list :type existing-type
                            :cwd (directory-file-name
                                  (expand-file-name existing-cwd)))
                    (lzy/org-agent--prompt-for-properties
                     existing-type existing-cwd)))
           (type (plist-get props :type))
           (cwd  (plist-get props :cwd)))
      (org-entry-put (point) "AGENT_TYPE" type)
      (org-entry-put (point) "AGENT_CWD"  cwd)
      (when (and (string= type "claude")
                 (not (org-entry-get (point) "AGENT_SESSION_ID")))
        (org-entry-put (point) "AGENT_SESSION_ID"
                       (lzy/org-agent--capture-uuid)))
      (org-toggle-tag "AGENT" 'on)
      (let ((org-after-todo-state-change-hook nil)
            (org-log-done nil))
        (org-todo "AGNT")))))
```

**Step 2: Byte-compile**

Run: `emacs --batch -Q -L modules -f batch-byte-compile modules/lzy-org-agent.el 2>&1 | tail -20`

Expected: No errors. Function is not yet called from anywhere; no behavior change yet.

**Step 3: Manual unit-style verification in a scratch org buffer**

In live Emacs, open a temporary org buffer:
```
C-x b *promote-test* RET M-x org-mode RET
```
Type:
```
* TODO bare heading
* TODO heading with type
:PROPERTIES:
:AGENT_TYPE: codex
:AGENT_CWD: /tmp
:END:
* TODO parent with inheritance
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: /tmp
:END:
** TODO child inherits parent
```

Move point to the first heading (`bare heading`) and `M-: (lzy/org-agent--promote-heading) RET`.
- Expected: two prompts (type, cwd). Pick `claude` + accept default cwd. Result: heading becomes `* AGNT bare heading :AGENT:`; properties drawer has `AGENT_TYPE: claude`, `AGENT_CWD: <normalized>`, `AGENT_SESSION_ID: <uuid>`.

Move point to `heading with type` and run again.
- Expected: NO prompts (both props directly set). Heading becomes `* AGNT heading with type :AGENT:`; properties unchanged except no `AGENT_SESSION_ID` added (type is codex). Verify `AGENT_CWD` value is `/tmp` (no trailing slash; `directory-file-name` normalized).

Move point to `child inherits parent` and run again.
- Expected: NO prompts (inherited from parent). Heading becomes `** AGNT child inherits parent :AGENT:`; properties drawer NOW directly contains `AGENT_TYPE: claude`, `AGENT_CWD: /tmp`, `AGENT_SESSION_ID: <fresh uuid>` (session-id is non-inheritable, so a fresh one is generated for the child).

Move point to a non-heading line (e.g. the start of the buffer if it's empty) and run again.
- Expected: `user-error: Not on a heading`.

Run promote again on the now-promoted bare heading.
- Expected: instant no-op (already `:AGENT:`).

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "$(cat <<'EOF'
lzy-org-agent: add --promote-heading helper

Promotes a plain heading into an :AGENT: item in place: resolves
AGENT_TYPE/AGENT_CWD from inheritance (prompts only when missing),
writes them to the heading, pre-fills AGENT_SESSION_ID for claude,
adds the :AGENT: tag, and flips TODO state to AGNT. No-op when
the heading is already directly tagged :AGENT:. Not yet wired into
any call site.

EOF
)"
```

---

## Task 4: Wire promote into `lzy/org-agent-open`

**Files:**
- Modify: `modules/lzy-org-agent.el:295-...` — `lzy/org-agent-open` interactive body.

**Step 1: Insert promote call**

Find the line `(interactive)` inside `lzy/org-agent-open` and add `(lzy/org-agent--promote-heading)` on the next line, before the existing `(let* ((plist (lzy/org-agent--at-point)) ...))`.

The function should look like:

```elisp
;;;###autoload
(defun lzy/org-agent-open ()
  "Open or relaunch the agent for the :AGENT: item at point.
- If the agent buffer exists and its process is alive, pop to it in an
  MRU non-sidebar window.
- If the buffer exists but the process is dead, rename it to
  `*…:dead-HHMMSS*' (preserving its scrollback for inspection) and
  fall through to relaunch.
- Otherwise, launch a fresh session.

If the heading at point is not yet an :AGENT: item, it is promoted
first via `lzy/org-agent--promote-heading' (gathers properties from
inheritance, prompts only for what's missing, adds the :AGENT: tag,
flips TODO state to AGNT).

If AGENT_CWD is unset, `default-directory' is used."
  (interactive)
  (lzy/org-agent--promote-heading)
  (let* ((plist (lzy/org-agent--at-point))
         ...))
```

(Leave the rest of the `let*` body untouched.)

**Step 2: Byte-compile**

Run: `emacs --batch -Q -L modules -f batch-byte-compile modules/lzy-org-agent.el 2>&1 | tail -20`

Expected: No errors.

**Step 3: Manual smoke-test (regression check)**

Critical: existing call sites must still work.

1. **`:AGENT:` heading with live session**: open an existing `:AGENT:` heading whose eat buffer is alive. Press `RET` in the sidebar / agenda. Expected: pops to the running eat buffer. No prompts. No keyword change.
2. **`:AGENT:` heading with dead session**: same heading but kill the eat process first (`lzy/org-agent-kill`). Press `RET` again. Expected: relaunches fresh. No prompts.
3. **`:AGENT:` heading missing `AGENT_TYPE`**: temporarily delete the `AGENT_TYPE` line from a heading that has `:AGENT:` tag. Press `RET`. Expected: still errors with `Missing AGENT_TYPE on :AGENT: heading` (the promote preamble is no-op because tag is present; `--at-point` then catches the missing prop). Restore the property.
4. **Plain `TODO` heading, no agent context**: open a plain TODO in a non-agent org file. `M-: (lzy/org-agent-open) RET` from point on heading. Expected: prompts for type + cwd, writes properties, adds tag, flips to AGNT, launches eat buffer.
5. **Capture flow**: trigger the agent capture template as before. Expected: unchanged — the template inserts an `* AGNT … :AGENT:` heading directly with no involvement from promote.

**Step 4: Commit**

```bash
git add modules/lzy-org-agent.el
git commit -m "$(cat <<'EOF'
lzy-org-agent: org-agent-open promotes on demand

Adds a no-op-when-:AGENT:-tagged preamble that promotes a plain
heading into an agent item before falling through to the existing
launch logic. Lets callers open a session on any heading; the
property/tag/keyword setup happens automatically.

EOF
)"
```

---

## Task 5: Sidebar buffer-local minor mode + finalize hook

**Files:**
- Modify: `modules/lzy-org.el` — add new defvar/minor-mode/hook near the existing `lzy/org-todo-sidebar-mode-map` (line 652).

**Step 1: Insert the buffer-local mode and hook**

After the existing `(define-minor-mode lzy/org-todo-sidebar-mode ...)` block (around lzy-org.el:663-667), insert:

```elisp
(defvar lzy/org-todo-sidebar-buffer-mode-map (make-sparse-keymap)
  "Keymap active inside the sidebar buffer itself.
Distinct from `lzy/org-todo-sidebar-mode-map', which is global and
controls the sidebar from elsewhere.")

(define-minor-mode lzy/org-todo-sidebar-buffer-mode
  "Minor mode active in the ORG Todo sidebar agenda buffer."
  :keymap lzy/org-todo-sidebar-buffer-mode-map)

(defun lzy/org-todo-sidebar--enable-buffer-mode ()
  "Enable `lzy/org-todo-sidebar-buffer-mode' in the sidebar buffer.
Hooked on `org-agenda-finalize-hook'; no-op in other agenda buffers."
  (when (equal (buffer-name) lzy/org-todo-sidebar-buffer-name)
    (lzy/org-todo-sidebar-buffer-mode 1)))

(add-hook 'org-agenda-finalize-hook
          #'lzy/org-todo-sidebar--enable-buffer-mode)
```

Note: don't bind any keys in the map yet — that's Task 7. This step is just the scaffolding.

**Step 2: Byte-compile**

Run: `emacs --batch -Q -L modules -f batch-byte-compile modules/lzy-org.el 2>&1 | tail -20`

Expected: No errors. Warning that `lzy/org-agenda-open-agent` is undefined would only appear if you bound the key here — leave the keymap empty for now.

**Step 3: Manual verification**

In live Emacs after reloading the config:
1. Open the sidebar (`S-<f7>` or whatever your toggle is).
2. With point inside the sidebar buffer: `M-: (bound-and-true-p lzy/org-todo-sidebar-buffer-mode) RET`. Expected: `t`.
3. In any other agenda buffer (e.g. open a normal `M-x org-agenda` view): same M-:. Expected: `nil`.
4. `M-x describe-mode` in the sidebar should list `lzy/org-todo-sidebar-buffer-mode` as enabled.

**Step 4: Commit**

```bash
git add modules/lzy-org.el
git commit -m "$(cat <<'EOF'
lzy-org: buffer-local minor mode for the sidebar buffer

Adds lzy/org-todo-sidebar-buffer-mode with an empty keymap, enabled
from org-agenda-finalize-hook only in the sidebar buffer. Distinct
from the global lzy/org-todo-sidebar-mode-map (which controls the
sidebar from elsewhere). Scaffolding for sidebar-buffer-only
bindings; no keys bound yet.

EOF
)"
```

---

## Task 6: Add `lzy/org-agenda-open-agent` wrapper

**Files:**
- Modify: `modules/lzy-org.el` — new defun near `lzy/org-agenda-switch-to` (around line 976).

**Step 1: Insert the function**

After `lzy/org-agenda-switch-to-file` (around line 1005), insert:

```elisp
(defun lzy/org-agenda-open-agent ()
  "Open the agent for the agenda item at point.
If the heading isn't yet an :AGENT: item, promote it (gather props,
add :AGENT: tag, flip to AGNT) before launching.  See
`lzy/org-agent-open' for the promote-on-demand logic."
  (interactive)
  (let ((marker (or (org-get-at-bol 'org-marker)
                    (org-get-at-bol 'org-hd-marker))))
    (unless marker (user-error "No agenda item at point"))
    (org-with-point-at marker
      (lzy/org-agent-open))))
```

**Step 2: Byte-compile**

Run: `emacs --batch -Q -L modules -f batch-byte-compile modules/lzy-org.el 2>&1 | tail -20`

Expected: No errors. There may be a free-variable warning for `lzy/org-agent-open` (forward reference into the other module) — this matches the pattern of the existing `lzy/org-agenda-switch-to` and is acceptable.

**Step 3: Manual verification**

In live Emacs:
1. With point on any heading in the sidebar: `M-: (call-interactively #'lzy/org-agenda-open-agent) RET`.
2. Expected: same behavior as `M-: (lzy/org-agent-open) RET` would have if executed inside the source heading — i.e. promotes if needed (prompts), then launches.
3. With point on a blank line in the sidebar (between sections): same M-:. Expected: `user-error: No agenda item at point`.

**Step 4: Commit**

```bash
git add modules/lzy-org.el
git commit -m "$(cat <<'EOF'
lzy-org: add agenda wrapper lzy/org-agenda-open-agent

Resolves the agenda marker and dispatches to lzy/org-agent-open in
the source buffer. Lets a sidebar/agenda binding open or promote
the heading at point. Not yet bound to a key.

EOF
)"
```

---

## Task 7: Bind `C-c o` in the sidebar buffer mode

**Files:**
- Modify: `modules/lzy-org.el` — add a `define-key` on `lzy/org-todo-sidebar-buffer-mode-map`.

**Step 1: Add the binding**

Immediately after the `(defvar lzy/org-todo-sidebar-buffer-mode-map ...)` form added in Task 5, insert (or, if you prefer, anywhere after the `defvar` and before the `define-minor-mode`):

```elisp
(define-key lzy/org-todo-sidebar-buffer-mode-map (kbd "C-c o")
            #'lzy/org-agenda-open-agent)
```

**Step 2: Byte-compile**

Run: `emacs --batch -Q -L modules -f batch-byte-compile modules/lzy-org.el 2>&1 | tail -20`

Expected: No errors.

**Step 3: Full end-to-end manual smoke test**

Reload the config (`M-x eval-buffer` in each modified module, or restart Emacs).

Run the six scenarios from the design doc's "Testing notes" section:

1. **Plain `TODO`, no agent props anywhere**: place point on such a heading in the sidebar, press `C-c o`. Expected: two prompts → heading promoted to `* AGNT … :AGENT:`, eat buffer launches.
2. **`TODO` whose ancestor has `AGENT_TYPE` + `AGENT_CWD`**: press `C-c o`. Expected: no prompts; properties are now directly on the child heading; fresh `AGENT_SESSION_ID` generated for claude; eat buffer launches.
3. **Existing live `:AGENT:` item**: press `C-c o`. Expected: pops to the running eat buffer; no prompts, no keyword change.
4. **Press `C-c o` outside the sidebar** (in a regular agenda view, in a code buffer, in dired). Expected: standard Emacs binding for `C-c o` runs (or `C-c o is undefined`); no involvement of `lzy/org-agenda-open-agent`.
5. **`S-RET` in the sidebar**: still triggers `lzy/org-agenda-capture-child` (unchanged).
6. **`q` in the sidebar**: still kills the agenda buffer (`org-agenda-quit`).

**Step 4: Commit**

```bash
git add modules/lzy-org.el
git commit -m "$(cat <<'EOF'
lzy-org: bind C-c o in sidebar to open-agent

Pressing C-c o on any heading in the *ORG Todo Sidebar* agenda
buffer opens (or promotes-then-opens) the agent for that heading.
Sidebar-only; other agenda buffers and S-RET are untouched.

EOF
)"
```

---

## Verification & rollback

After Task 7, the feature is complete. If anything misbehaves, the seven commits are individually revertable — Task 4 (wiring promote into `lzy/org-agent-open`) is the highest-impact change for existing callers; if a regression surfaces in capture or in RET-on-`:AGENT:`, revert that single commit to restore prior behavior while keeping the helper available.

## Skills referenced

- @superpowers:verification-before-completion — run byte-compile + the listed manual scenarios before claiming any task complete.
- @superpowers:executing-plans — execute task-by-task with review between tasks.
