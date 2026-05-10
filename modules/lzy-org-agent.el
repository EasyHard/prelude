;;; lzy-org-agent.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; Coding-agent (Claude, Codex) sessions backed by `:AGENT:` org items.
;; Sessions resume across Emacs/system restarts via the agent CLIs' own
;; session IDs stored in the AGENT_SESSION_ID property.
;;
;; See docs/plans/2026-05-10-org-agent-items-design.md for the full design.
;;;;;;;;;;;;;;;;;

;;;; Usage ;;;;
;; Commands (interactive entry points):
;;   `lzy/org-agent-open'         pop or relaunch the agent for the
;;                                :AGENT: heading at point.
;;   `lzy/org-agent-kill'         /exit + force-kill after 2s; deletes
;;                                state file; leaves keyword alone.
;;   `lzy/org-agent-relink-codex' pick a historical codex rollout by
;;                                cwd and overwrite AGENT_SESSION_ID
;;                                (recovery for capture failures).
;;   `lzy/org-agent-gc'           prune orphan state files under
;;                                `lzy/org-agent-state-dir'.
;;
;; Capture template (in `org-capture-templates'):
;;   `c'   Coding agent — prompts for type (claude/codex) + cwd, then
;;         inserts an AGNT-keyworded :AGENT: heading. claude gets a
;;         pre-filled AGENT_SESSION_ID; codex captures it post-launch
;;         from ~/.codex/sessions/.
;;
;; Agenda dispatch (in `org-agenda-custom-commands'):
;;   `C-c a A'   list all coding-agent sessions (non-DONE).
;;
;; Auto-status (Claude only — codex CLI doesn't expose hooks yet):
;;   On first claude launch, hooks land in ~/.claude/settings.json
;;   pointing at ~/.claude/hooks/lzy-org-agent-hook.sh. Each event
;;   writes <STATE_DIR>/<session-id>.json; this module's file-notify
;;   watcher flips the org keyword AGNT <-> INPT accordingly.
;;;;;;;;;;;;;;;;;

;;; Code:

(require 'org)
(require 'json)

;; vterm builds a C module on first load via CMake; a fresh checkout
;; needs `cmake', `libtool', and a working C compiler on PATH.
;; macOS: `brew install cmake libtool'.
(use-package vterm
  :ensure t
  :defer t)

(defgroup lzy/org-agent nil
  "Coding-agent sessions in org-mode."
  :group 'org)

(defcustom lzy/org-agent-state-dir
  (expand-file-name "var/org-agent/" user-emacs-directory)
  "Directory holding per-session state files written by agent CLI hooks.
The directory is created on load and watched via `file-notify'; changing
this value after `lzy-org-agent' has loaded has no effect until restart."
  :type 'directory
  :group 'lzy/org-agent)

(defun lzy/org-agent--ensure-state-dir ()
  "Create `lzy/org-agent-state-dir' if it does not exist."
  (unless (file-directory-p lzy/org-agent-state-dir)
    (make-directory lzy/org-agent-state-dir t)))

(lzy/org-agent--ensure-state-dir)

(defvar lzy/org-agent-types
  `((claude
     :binary "claude"
     :pre-fill-id t
     :launch-fresh ("--session-id" :id)
     :launch-resume ("--resume" :id)
     :post-launch nil
     :ensure-hooks lzy/org-agent--ensure-claude-hooks
     :status-watcher t
     :redraw-key "l")
    (codex
     :binary "codex"
     :pre-fill-id nil
     :launch-fresh ()
     :launch-resume ("resume" :id)
     :post-launch lzy/org-agent--capture-codex-session-id
     :ensure-hooks nil
     :status-watcher nil
     :redraw-key "l"))
  "Registry of supported coding-agent types.
Each entry maps an agent symbol to a plist describing how to launch
and resume sessions. The `:ensure-hooks' and `:post-launch' values may
name functions that are defined in later tasks; they are forward
references resolved by `funcall' at runtime, not at load time.

See docs/plans/2026-05-10-org-agent-items-design.md for the full design.")

(defconst lzy/org-agent--inherited-properties
  '("AGENT_TYPE" "AGENT_CWD" "AGENT_CMD" "AGENT_ARGS" "AGENT_HOST")
  "Agent properties that inherit from parent headings.
AGENT_SESSION_ID and AGENT_INITIALIZED are intentionally non-inheritable:
each agent session owns its own ID and init state, so children must not
inherit a parent session's identity.  The session-id -> marker cache
relies on this — if AGENT_SESSION_ID inherited, a child of a
session-bearing parent would ambiguously resolve to the parent's session.")

(cond
 ;; Already inheriting everything — nothing to do.
 ((eq org-use-property-inheritance t) nil)
 ;; List form — add our props to it.
 ((listp org-use-property-inheritance)
  (dolist (prop lzy/org-agent--inherited-properties)
    (add-to-list 'org-use-property-inheritance prop)))
 ;; Regexp string — user has a custom regexp; warn that they should
 ;; cover the AGENT_* props themselves.
 ((stringp org-use-property-inheritance)
  (message "lzy-org-agent: org-use-property-inheritance is a regexp; ensure it covers %s"
           (mapconcat 'identity lzy/org-agent--inherited-properties ", ")))
 (t
  (message "lzy-org-agent: org-use-property-inheritance has unrecognized value %S; agent properties may not inherit"
           org-use-property-inheritance)))

(defun lzy/org-agent--short-id (id)
  "Return the first 8 chars of ID, or ID itself if shorter."
  (if (and id (>= (length id) 8)) (substring id 0 8) (or id "????????")))

(defun lzy/org-agent--buffer-name (type id)
  "Buffer name for an agent of TYPE (symbol) with session ID (string)."
  (format "*agent:%s:%s*" (symbol-name type) (lzy/org-agent--short-id id)))

(defun lzy/org-agent--at-point ()
  "Return a plist describing the agent item at point.
Resolves properties with org's standard inheritance.

Plist keys: :type :cwd :cmd :args :session-id :initialized :buffer-name :marker.

Signals `user-error' if point is not on a heading tagged :AGENT:.

The :AGENT: tag must be present directly on the heading; an inherited
:AGENT: tag is not enough.

The :cwd value is `expand-file-name'-resolved already, so callers
should not re-expand.

`AGENT_INITIALIZED' is recognized only when its value is exactly the
string \"t\" (matching `lzy/org-agent--mark-initialized'); other values
count as not-initialized."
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
         (id-for-buffer
          ;; Pure: read existing :ID: if present, never create one.
          ;; Fall back to a stable hash that includes the buffer's
          ;; file name so two codex headings with the same title in
          ;; different files don't collide on placeholder buffer name.
          (or session-id
              (org-id-get nil nil)
              (secure-hash
               'sha1
               (concat (or (buffer-file-name) "")
                       "\0"
                       (or (org-get-heading t t t t) ""))))))
    (unless type
      (user-error "Missing AGENT_TYPE on :AGENT: heading"))
    (list :type type
          :cwd cwd
          :cmd cmd
          :args args
          :session-id session-id
          :initialized (and initialized (string= initialized "t"))
          :buffer-name (lzy/org-agent--buffer-name type id-for-buffer)
          :marker (point-marker))))

(defun lzy/org-agent--splice-id (template id)
  "Replace the `:id' placeholder with ID (a string) inside TEMPLATE list."
  (mapcar (lambda (part) (if (eq part :id) id part)) template))

(defun lzy/org-agent--build-cli-args (entry plist)
  "Build the CLI argument list for a launch.

ENTRY is the registry plist for the agent type.
PLIST is the resolved item plist from `lzy/org-agent--at-point'.

Picks the resume template if AGENT_INITIALIZED is true and a session id
is known, otherwise the fresh-launch template. Splices the session id
into the chosen template, then appends any AGENT_ARGS the user supplied
on the heading."
  (let* ((id (plist-get plist :session-id))
         (initialized (plist-get plist :initialized))
         (template (if (and id initialized)
                       (plist-get entry :launch-resume)
                     (plist-get entry :launch-fresh))))
    ;; Guard the corruption case: an item flagged initialized but with
    ;; no session id would splice nil into the template and trip
    ;; shell-quote-argument with a confusing wrong-type-argument error.
    (when (and (memq :id template) (not (stringp id)))
      (user-error "Agent item is initialized but has no AGENT_SESSION_ID"))
    (let ((args (lzy/org-agent--splice-id template id))
          (extra (plist-get plist :args)))
      (when extra
        (setq args (append args (split-string-and-unquote extra))))
      args)))

(defun lzy/org-agent--mark-initialized (marker)
  "Set AGENT_INITIALIZED=t on the heading at MARKER and save its buffer.
Errors loudly if MARKER no longer points at a heading (e.g. the user
deleted the heading between `--at-point' resolution and now).  Suppresses
the \"Saving file...\" echo so launches don't pollute the minibuffer."
  (org-with-point-at marker
    (unless (org-at-heading-p)
      (error "lzy/org-agent: marker no longer points at a heading"))
    (org-entry-put (point) "AGENT_INITIALIZED" "t")
    (when (buffer-file-name)
      (let ((save-silently t))
        (save-buffer)))))

(defun lzy/org-agent--mru-window ()
  "Return an MRU non-sidebar window in the current frame, or nil."
  (or (get-mru-window nil nil t t)   ; not-selected, no-other (skips sidebars)
      (get-mru-window nil nil t)))

(defun lzy/org-agent--disable-line-numbers ()
  "Turn off display-line-numbers-mode and linum-mode in agent vterm buffers.
Line numbers steal columns from libvterm's grid, causing rendering
misalignment (text wraps, status bar overflows). We disable them only
in buffers we own (matched by the `*agent:' name prefix) so other
vterms a user might want with line numbers are untouched."
  (when (string-prefix-p "*agent:" (buffer-name))
    (when (bound-and-true-p display-line-numbers-mode)
      (display-line-numbers-mode -1))
    (when (bound-and-true-p linum-mode)
      (linum-mode -1))))

(add-hook 'vterm-mode-hook #'lzy/org-agent--disable-line-numbers)

(defvar-local lzy/org-agent--pending-resync nil
  "Cons (WINDOW . t) when a one-shot resync is armed in this buffer.
Cleared by whichever trigger (`after-change-functions' or idle timer)
fires first; the other becomes a no-op.")

(defun lzy/org-agent--resync-vterm--once (win buf)
  "Single resync pass — see `lzy/org-agent--resync-vterm' for design.

Three steps, ALL required (each alone is insufficient — verified
empirically):

1. Disable `display-line-numbers-mode' in BUF.  The line-number gutter
   steals columns from libvterm's grid.  The `vterm-mode-hook'
   installed below only fires on fresh mode init, so buffers that
   were running before `lzy-org-agent' was loaded — or that
   `global-display-line-numbers-mode' re-enabled — need an explicit
   toggle here.
2. Cycle the libvterm grid size: shrink by 1 row+col, then restore.
   `vterm--set-size' is a no-op when called with the current size,
   so to force libvterm to re-flow the grid AND deliver SIGWINCH
   to the agent process, we pass a deliberately-different size
   first.  Bound `inhibit-read-only' because `vterm--set-size'
   mutates the buffer.
3. Send the agent type's `:redraw-key' (looked up from the registry
   via the buffer name `*agent:<type>:<id>*').  Even after libvterm
   resizes and SIGWINCH arrives, the on-screen text is whatever the
   agent rendered for its prior width — only the agent can re-paint
   its TUI.  Claude Code and Codex (both Ink-based) treat C-l
   (form feed) as a redraw command."
  (when (and (window-live-p win) (buffer-live-p buf)
             (eq (window-buffer win) buf)
             (with-current-buffer buf (derived-mode-p 'vterm-mode)))
    (with-current-buffer buf
      ;; Step 1
      (when (bound-and-true-p display-line-numbers-mode)
        (display-line-numbers-mode -1))
      (when (bound-and-true-p linum-mode)
        (linum-mode -1))
      ;; Step 2
      (let ((rows (window-body-height win))
            (cols (window-body-width win)))
        (when (and (boundp 'vterm--term) vterm--term
                   (> rows 2) (> cols 2))
          (let ((inhibit-read-only t))
            (ignore-errors
              (vterm--set-size vterm--term (1- rows) (1- cols))
              (vterm--set-size vterm--term rows cols)))))
      ;; Step 3
      (let* ((name (buffer-name buf))
             (type (and (string-match "\\*agent:\\([^:]+\\):" name)
                        (intern (match-string 1 name))))
             (entry (and type (cdr (assq type lzy/org-agent-types))))
             (key (plist-get entry :redraw-key)))
        (when key
          (ignore-errors
            (vterm-send-key key nil nil t)))))))

(defun lzy/org-agent--maybe-fire-resync (&rest _)
  "If a resync is armed in the current buffer, run it and disarm.
Used as both an `after-change-functions' hook and an idle-timer
callback (which uses no args; the `&rest _' tolerates both)."
  (when lzy/org-agent--pending-resync
    (let ((win (car lzy/org-agent--pending-resync)))
      (setq-local lzy/org-agent--pending-resync nil)
      (remove-hook 'after-change-functions
                   #'lzy/org-agent--maybe-fire-resync t)
      (when (window-live-p win)
        (lzy/org-agent--resync-vterm--once win (current-buffer))))))

(defun lzy/org-agent--resync-vterm (win buf)
  "Arm a one-shot resync that fires when vterm becomes responsive.

Two event-driven triggers, whichever wins first; the other becomes
a no-op via the buffer-local `lzy/org-agent--pending-resync' flag:

- `after-change-functions' (buffer-local).  Fires on the agent's
  first output to BUF — the natural \"agent is up\" signal for the
  freshly-relaunched case where there's a startup drag before vterm
  is responsive.
- `run-with-idle-timer 0' — fires once Emacs goes idle (i.e., the
  current command has returned and redisplay has settled).  Handles
  the alive-buffer case where the agent is already running and may
  produce no new output for us to trigger on."
  (with-current-buffer buf
    (setq-local lzy/org-agent--pending-resync (cons win t))
    (add-hook 'after-change-functions
              #'lzy/org-agent--maybe-fire-resync nil t))
  (run-with-idle-timer
   0 nil
   (lambda (b)
     (when (buffer-live-p b)
       (with-current-buffer b
         (lzy/org-agent--maybe-fire-resync))))
   buf))

(defun lzy/org-agent--resolve-binary (plist)
  "Return the binary name to launch for PLIST.
Falls back from AGENT_CMD to the registry's `:binary'."
  (or (plist-get plist :cmd)
      (plist-get (cdr (assq (plist-get plist :type) lzy/org-agent-types))
                 :binary)))

(defun lzy/org-agent--launch (plist)
  "Launch an agent CLI in a fresh `vterm' buffer based on PLIST.
PLIST is the resolved item plist from `lzy/org-agent--at-point'.
Returns the new buffer.

Caller is responsible for validating that BINARY is on PATH and CWD
exists, and for ensuring no buffer named `:buffer-name' is already
alive (`vterm' would otherwise create a uniquified `*name*<2>' that
defeats the resolver's identity guarantee). `lzy/org-agent-open'
performs those checks before delegating here."
  (require 'vterm)
  (let* ((type (plist-get plist :type))
         (entry (cdr (assq type lzy/org-agent-types))))
    (unless entry (user-error "Unknown AGENT_TYPE: %S" type))
    (when-let ((ensurer (plist-get entry :ensure-hooks)))
      (when (fboundp ensurer) (funcall ensurer)))
    (let* ((cwd (or (plist-get plist :cwd) default-directory))
           (binary (lzy/org-agent--resolve-binary plist))
           (cli-args (lzy/org-agent--build-cli-args entry plist))
           (full-cmd (mapconcat #'shell-quote-argument
                                (cons binary cli-args) " "))
           (buffer-name (plist-get plist :buffer-name)))
      (let ((default-directory (file-name-as-directory cwd))
            (vterm-shell full-cmd))
        (vterm buffer-name))
      (unless (plist-get plist :initialized)
        (lzy/org-agent--mark-initialized (plist-get plist :marker)))
      (when-let ((post (plist-get entry :post-launch)))
        (when (fboundp post) (funcall post plist)))
      (get-buffer buffer-name))))

;;;###autoload
(defun lzy/org-agent-open ()
  "Open or relaunch the agent for the :AGENT: item at point.
- If the agent buffer exists and its process is alive, pop to it in an
  MRU non-sidebar window.
- If the buffer exists but the process is dead, rename it to
  `*…:dead-HHMMSS*' (preserving its scrollback for inspection) and
  fall through to relaunch.
- Otherwise, launch a fresh session.

If AGENT_CWD is unset, `default-directory' is used."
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
                 (switch-to-buffer existing)
                 (lzy/org-agent--resync-vterm target-window existing))
        (pop-to-buffer-same-window existing)
        (lzy/org-agent--resync-vterm (selected-window) existing)))
     (t
      ;; Free up the buffer name without losing the prior session's
      ;; transcript: rename instead of kill. The :dead-HHMMSS suffix +
      ;; rename-buffer's UNIQUE flag avoids collisions on rapid relaunch.
      (when existing
        (with-current-buffer existing
          (rename-buffer
           (concat (buffer-name) ":dead-" (format-time-string "%H%M%S")) t)))
      (let ((cwd (plist-get plist :cwd))
            (binary (lzy/org-agent--resolve-binary plist)))
        (when (and cwd (not (file-directory-p cwd)))
          (user-error "AGENT_CWD does not exist: %s" cwd))
        (when (and binary (not (executable-find binary)))
          (user-error "Agent binary %S not on PATH (set AGENT_CMD on the heading or install the %s CLI)"
                      binary (plist-get plist :type))))
      (let ((buf (lzy/org-agent--launch plist)))
        (when (and buf target-window)
          (select-window target-window)
          (switch-to-buffer buf)
          (lzy/org-agent--resync-vterm target-window buf)))))))

;;;###autoload
(defun lzy/org-agent-kill ()
  "Kill the agent buffer for the :AGENT: item at point.
Sends `/exit' + RET to the vterm (Claude's documented graceful-shutdown
slash command), then force-kills the buffer after a 2s grace period if
still alive.  Also deletes the session's state file under
`lzy/org-agent-state-dir' so the watcher doesn't reapply a stale state.

Codex does not support `/exit' as a slash command; for codex sessions
the string is harmless (echoed as a prompt at worst) and the force-kill
still cleans up.

Leaves the org keyword unchanged — user marks DONE manually when the
work is finished. Leaves AGENT_INITIALIZED unchanged so the next
`lzy/org-agent-open' resumes via `--resume <id>'.

The watcher's filter ignores `deleted' events, so removing the state
file does not retrigger `--apply-state'."
  (interactive)
  (let* ((plist (lzy/org-agent--at-point))
         (buffer-name (plist-get plist :buffer-name))
         (session-id (plist-get plist :session-id))
         (buf (get-buffer buffer-name))
         (did-something nil))
    (when (buffer-live-p buf)
      (setq did-something t)
      (with-current-buffer buf
        (when (and (derived-mode-p 'vterm-mode)
                   (process-live-p (get-buffer-process buf)))
          ;; Send /exit + RET. vterm-send-return is the documented way to
          ;; submit; vterm-send-string alone leaves the line unsubmitted.
          (vterm-send-string "/exit")
          (vterm-send-return)))
      ;; Give the agent ~2s to shut down cleanly, then force-kill.
      (run-at-time
       2 nil
       (lambda ()
         (when (buffer-live-p buf)
           (let ((kill-buffer-query-functions nil))
             (kill-buffer buf))))))
    ;; Known limitation: if :type is 'codex and :session-id is nil
    ;; (kill happened during the post-launch UUID-capture window), a
    ;; pending capture sentinel may still write a session-id for a
    ;; now-dead session. Recovery: lzy/org-agent-relink-codex.
    ;; State file deletion is independent of buffer state — even if the
    ;; vterm crashed and the buffer is already gone, the state file may
    ;; remain.
    (when session-id
      (let ((path (expand-file-name (concat session-id ".json")
                                    lzy/org-agent-state-dir)))
        (when (file-exists-p path)
          (setq did-something t)
          (delete-file path))))
    (message (if did-something "Killed agent: %s" "No live agent or state for: %s")
             buffer-name)))

;; ---------------------------------------------------------------------------
;; org-capture template builder
;;
;; A capture template that prompts for agent type (claude/codex) + cwd and
;; inserts an :AGENT: heading with the right properties. For claude,
;; pre-fills AGENT_SESSION_ID with a fresh UUID (so the first launch goes
;; via `claude --session-id <uuid>'). For codex, leaves AGENT_SESSION_ID
;; absent; `lzy/org-agent--capture-codex-session-id' fills it in after
;; codex has chosen its own id (invoked via the registry's
;; `:post-launch' slot).

(defun lzy/org-agent--capture-uuid ()
  "Return a fresh UUID for use in capture templates (claude pre-fill)."
  (require 'org-id)
  (org-id-uuid))

(defun lzy/org-agent--capture-template-string ()
  "Return the org-capture template body string with ${TYPE}/${UUID}/${CWD}
slots filled in based on user prompts. Called as a function-form template
in `org-capture-templates'."
  (let* ((type (completing-read "Agent type: " '("claude" "codex") nil t "claude"))
         (uuid (if (string= type "claude") (lzy/org-agent--capture-uuid) ""))
         (cwd (read-directory-name "Working directory: " default-directory))
         (cwd-clean (directory-file-name (expand-file-name cwd))))
    (format "* AGNT %%? :AGENT:
:PROPERTIES:
:AGENT_TYPE: %s
:AGENT_CWD: %s
%s:END:
"
            type
            cwd-clean
            (if (string= uuid "")
                ""
              (format ":AGENT_SESSION_ID: %s\n" uuid)))))

;; ---------------------------------------------------------------------------
;; Claude hooks installation (auto-status pipeline)
;;
;; Installs a small POSIX shell script at ~/.claude/hooks/lzy-org-agent-hook.sh
;; and merges five hook entries into ~/.claude/settings.json (Stop,
;; PreToolUse, UserPromptSubmit, Notification + PermissionRequest). The
;; script reads Claude's hook payload from stdin and writes a state file at
;; <state-dir>/<session-id>.json with `{state, ts, event}'. Emacs file-notify
;; (later task) reads those and flips the org keyword.
;;
;; Idempotent: identification is by the marker substring `lzy-org-agent-hook'
;; embedded in the command, so re-running --ensure-claude-hooks does not
;; duplicate entries or stomp other tools' hooks.

(defconst lzy/org-agent--hook-script-name "lzy-org-agent-hook.sh")
(defconst lzy/org-agent--hook-marker "lzy-org-agent-hook"
  "Marker substring used to identify our hook in settings.json.")

(defun lzy/org-agent--claude-config-dir ()
  (or (getenv "CLAUDE_CONFIG_DIR")
      (expand-file-name "~/.claude/")))

(defun lzy/org-agent--claude-hooks-dir ()
  (expand-file-name "hooks/" (lzy/org-agent--claude-config-dir)))

(defun lzy/org-agent--claude-settings-path ()
  (expand-file-name "settings.json" (lzy/org-agent--claude-config-dir)))

(defun lzy/org-agent--hook-script-path ()
  (expand-file-name lzy/org-agent--hook-script-name
                    (lzy/org-agent--claude-hooks-dir)))

(defun lzy/org-agent--hook-script-content ()
  "Return the POSIX shell hook script text.
The state-dir path is interpolated at install time so the script
doesn't need to know `lzy/org-agent-state-dir' independently."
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

(defun lzy/org-agent--ensure-hook-script ()
  "Write the Claude hook script to its conventional path.
Idempotent: rewrites only if the existing content differs.
Returns the absolute path to the script."
  (let* ((dir (lzy/org-agent--claude-hooks-dir))
         (path (lzy/org-agent--hook-script-path))
         (desired (lzy/org-agent--hook-script-content))
         (current (when (file-readable-p path)
                    (with-temp-buffer
                      (insert-file-contents path)
                      (buffer-string)))))
    (unless (file-directory-p dir) (make-directory dir t))
    (unless (equal current desired)
      (with-temp-file path (insert desired))
      (set-file-modes path #o755))
    path))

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
  "Write SETTINGS to `lzy/org-agent--claude-settings-path' as pretty JSON.
Preserves the existing file mode; only enforces 0600 on a freshly
created file (which would otherwise inherit the umask default)."
  (let* ((path (lzy/org-agent--claude-settings-path))
         (existed (file-exists-p path))
         (prior-mode (and existed (file-modes path)))
         (json-encoding-pretty-print t))
    (with-temp-file path (insert (json-encode settings)))
    (cond
     ((and existed prior-mode)
      (set-file-modes path prior-mode))
     ((not existed)
      (set-file-modes path #o600)))))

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
Returns a cons (NEW-SETTINGS . DIRTY-P)."
  (let* ((hooks (or (alist-get 'hooks settings) '()))
         (groups (or (alist-get event hooks) '())))
    (if (lzy/org-agent--hook-already-installed-p groups)
        (cons settings nil)
      ;; Use a fresh sibling group rather than appending into an existing
      ;; matcher:"" group. Functionally equivalent at runtime; this shape
      ;; lets uninstall remove our group cleanly without disturbing other
      ;; tools' hooks that share the same matcher.
      (push `((matcher . "")
              (hooks . (((type . "command")
                         (command . ,command)
                         (timeout . 5)))))
            groups)
      (setf (alist-get event hooks) groups)
      (setf (alist-get 'hooks settings) hooks)
      (cons settings t))))

(defun lzy/org-agent--ensure-claude-hooks ()
  "Install hook script and wire all five events into ~/.claude/settings.json.
Idempotent — safe to call repeatedly. Skips entirely if ~/.claude does not
exist (Claude not installed). At install time, warns once if neither `jq'
nor `python3' is on PATH (the hook script needs one of them to parse
Claude's stdin payload)."
  (let ((cfg-dir (lzy/org-agent--claude-config-dir)))
    (when (file-directory-p cfg-dir)
      (unless (or (executable-find "jq") (executable-find "python3"))
        (message "lzy-org-agent: neither jq nor python3 found on PATH; auto-status will be inactive until one is installed"))
      (let* ((script (lzy/org-agent--ensure-hook-script))
             (cmd (format "sh %s" (shell-quote-argument script)))
             (settings (lzy/org-agent--read-settings))
             (dirty nil))
        (dolist (event '(Stop PreToolUse UserPromptSubmit
                         Notification PermissionRequest))
          (let ((res (lzy/org-agent--ensure-hook-event settings event cmd)))
            (setq settings (car res))
            (when (cdr res) (setq dirty t))))
        (when dirty
          (lzy/org-agent--write-settings settings))))))

;; ---------------------------------------------------------------------------
;; Session id -> heading marker lookup (cached)
;;
;; The file-notify watcher (next task) receives `<session-id>.json' filenames
;; and needs to find the corresponding org item to flip its TODO keyword.
;; Building this lookup on every notification is expensive (we'd walk every
;; agenda file every time), so we cache it.
;;
;; The cache is invalidated whenever an org file is saved (an agent item
;; could have been added, removed, or its session id changed).

(defvar lzy/org-agent--marker-cache nil
  "Alist of (session-id . marker) lazily built from `org-agenda-files'.")

(defun lzy/org-agent--rebuild-marker-cache ()
  "Walk `org-agenda-files', record every :AGENT: heading with an
AGENT_SESSION_ID. Replaces `lzy/org-agent--marker-cache'."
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

(defun lzy/org-agent--live-marker-p (m)
  "Non-nil if M is a marker whose buffer is still alive."
  (and (markerp m)
       (let ((buf (marker-buffer m)))
         (and buf (buffer-live-p buf)))))

(defun lzy/org-agent--marker-for-session (id)
  "Return a live marker for the heading whose AGENT_SESSION_ID equals ID,
or nil.

Uses the cache; on a cache miss OR a stale (dead-buffer) hit, rebuilds
and retries once before giving up.  The dead-buffer check is load-bearing
because the file-notify watcher does `org-with-point-at' on the result,
which crashes on a marker whose buffer was killed."
  (let* ((cached (when lzy/org-agent--marker-cache
                   (cdr (assoc id lzy/org-agent--marker-cache)))))
    (if (lzy/org-agent--live-marker-p cached)
        cached
      (lzy/org-agent--rebuild-marker-cache)
      (let ((m (cdr (assoc id lzy/org-agent--marker-cache))))
        (and (lzy/org-agent--live-marker-p m) m)))))

(defun lzy/org-agent--invalidate-marker-cache ()
  "Drop the cached session-id -> marker map. Next lookup rebuilds it."
  (setq lzy/org-agent--marker-cache nil))

;; Invalidate after-save on org files. We attach to `org-mode-hook' so the
;; local `after-save-hook' addition only affects org buffers.
(defun lzy/org-agent--install-invalidate-on-save ()
  "Add `lzy/org-agent--invalidate-marker-cache' to the buffer-local
`after-save-hook'. Idempotent via `add-hook'."
  (add-hook 'after-save-hook
            #'lzy/org-agent--invalidate-marker-cache nil t))

(add-hook 'org-mode-hook #'lzy/org-agent--install-invalidate-on-save)

;; ---------------------------------------------------------------------------
;; file-notify watcher: state file -> org keyword
;;
;; The Claude hook script writes `<session-id>.json' to
;; `lzy/org-agent-state-dir' on every event. We watch the directory (not
;; individual files — macOS kqueue can't detect rename-replace on a file
;; fd, and the hook uses mktemp+mv) and flip the org TODO keyword on the
;; matching :AGENT: heading.

(require 'filenotify)

(defvar lzy/org-agent--watch-descriptor nil
  "Active `file-notify' watch handle for `lzy/org-agent-state-dir'.")

(defun lzy/org-agent--read-state-file (path)
  "Return the parsed JSON object at PATH, or nil on any I/O or parse error.
The state file may be deleted mid-read by `lzy/org-agent-kill', or the
hook may have just renamed a partial write into place — in either case
the right move is to skip silently; the next event will retry."
  (condition-case nil
      (with-temp-buffer
        (insert-file-contents path)
        (let ((json-object-type 'alist))
          (json-read)))
    ((file-missing file-error end-of-file json-error) nil)))

(defun lzy/org-agent--apply-state (session-id state)
  "Flip the org TODO keyword on the heading matching SESSION-ID to STATE.
STATE must be one of \"AGNT\", \"INPT\", \"DONE\". No-op if no heading
matches (orphaned state file), STATE is unrecognized, or the heading is
already in STATE (debounces repeated events for the same state without
losing eventual-consistency on transitions)."
  (let ((marker (lzy/org-agent--marker-for-session session-id)))
    (when (and marker (member state '("AGNT" "INPT" "DONE")))
      (org-with-point-at marker
        (unless (equal (org-get-todo-state) state)
          (let ((org-after-todo-state-change-hook nil)
                (org-log-done nil))
            (org-todo state))
          (when (buffer-file-name)
            (let ((save-silently t))
              (save-buffer))))))))

(defun lzy/org-agent--state-changed (event)
  "`file-notify' callback for the state directory.
EVENT is `(DESCRIPTOR ACTION FILE ...)'. We only act on `created' or
`changed' events whose FILE looks like `<session-id>.json' (ignoring
the hook script's `.tmp.*' staging files)."
  (let ((action (nth 1 event))
        (path (nth 2 event)))
    (when (and path
               (memq action '(created changed))
               (let ((name (file-name-nondirectory path)))
                 (and (string-suffix-p ".json" name)
                      (not (string-prefix-p "." name)))))
      (let* ((data (lzy/org-agent--read-state-file path))
             (state (and data (alist-get 'state data)))
             (session-id (file-name-base path)))
        (when state
          (lzy/org-agent--apply-state session-id state))))))

(defun lzy/org-agent--start-watcher ()
  "Start (or restart) the file-notify watch on `lzy/org-agent-state-dir'."
  (when lzy/org-agent--watch-descriptor
    (ignore-errors
      (file-notify-rm-watch lzy/org-agent--watch-descriptor)))
  (lzy/org-agent--ensure-state-dir)
  (setq lzy/org-agent--watch-descriptor
        (file-notify-add-watch
         lzy/org-agent-state-dir
         '(change)
         #'lzy/org-agent--state-changed)))

(defun lzy/org-agent--catch-up ()
  "Apply every state file already on disk.
Covers state-changes that landed while Emacs was off (hook events fire
the moment Claude transitions; if Emacs wasn't running, the only record
is the on-disk JSON)."
  (when (file-directory-p lzy/org-agent-state-dir)
    (dolist (path (directory-files lzy/org-agent-state-dir t "\\.json\\'"))
      (let* ((data (lzy/org-agent--read-state-file path))
             (state (and data (alist-get 'state data)))
             (session-id (file-name-base path)))
        (when state
          (lzy/org-agent--apply-state session-id state))))))

;; Start the watcher on module load. Catch-up runs idle so we don't block
;; loading on org-map-entries walks of every agenda file.
(lzy/org-agent--start-watcher)
(run-with-idle-timer 2 nil #'lzy/org-agent--catch-up)

;; ---------------------------------------------------------------------------
;; Codex post-launch UUID capture
;;
;; Codex generates its own session UUID and writes a rollout JSONL file at
;; `~/.codex/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl' on session start.
;; Unlike Claude, codex does not accept `--session-id' for fresh launches,
;; so we cannot pre-fill the UUID at capture time. Instead, after launching
;; codex (via `lzy/org-agent--launch'), we poll `~/.codex/sessions/' for
;; the new rollout file matching our agent's cwd, extract the UUID, and
;; write it back to AGENT_SESSION_ID on the heading. Subsequent launches
;; then use `codex resume <uuid>'.

(defcustom lzy/org-agent-codex-sessions-dir
  (expand-file-name "~/.codex/sessions/")
  "Top-level directory under which codex writes session rollout JSONL files."
  :type 'directory
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-codex-capture-attempts 5
  "Number of times to poll `~/.codex/sessions/' for the rollout file of
a freshly-launched codex agent before giving up."
  :type 'integer
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-codex-capture-interval 3
  "Seconds between codex post-launch UUID capture attempts."
  :type 'number
  :group 'lzy/org-agent)

(defun lzy/org-agent--codex-rollouts-newer-than (cutoff &optional all)
  "Return list of `(path . mtime)' pairs for rollout files newer than CUTOFF.
Sorted newest first.

By default, walks only today's and yesterday's date subdirs under
`lzy/org-agent-codex-sessions-dir' (handles the midnight-boundary
edge case) so the cost stays O(rollouts-per-day) regardless of total
codex history. When ALL is non-nil, walks the entire sessions
directory tree — used by `lzy/org-agent-relink-codex' for picking
historical sessions."
  (let* ((roots
          (if all
              (list lzy/org-agent-codex-sessions-dir)
            (delq nil
                  (mapcar
                   (lambda (date)
                     (let ((p (expand-file-name
                               (format-time-string "%Y/%m/%d" date)
                               lzy/org-agent-codex-sessions-dir)))
                       (and (file-directory-p p) p)))
                   (list cutoff
                         (time-subtract cutoff (days-to-time 1)))))))
         results)
    (dolist (root roots)
      (when (file-directory-p root)
        (dolist (path (directory-files-recursively
                       root
                       "rollout-.*\\.jsonl\\'"))
          (let ((mtime (file-attribute-modification-time
                        (file-attributes path))))
            (when (time-less-p cutoff mtime)
              (push (cons path mtime) results))))))
    (sort results (lambda (a b) (time-less-p (cdr b) (cdr a))))))

(defun lzy/org-agent--codex-candidates-for-cwd (target-cwd &optional since)
  "Return rollout candidates whose recorded cwd matches TARGET-CWD.
Each element is `(PATH . UUID)', sorted newest-first by mtime.

When SINCE is non-nil, only rollouts newer than SINCE are considered.
When SINCE is nil, no time floor applies (the caller wants every
historical candidate — e.g. `lzy/org-agent-relink-codex')."
  (let* ((target (and target-cwd (file-truename (expand-file-name target-cwd))))
         (rollouts (if since
                       (lzy/org-agent--codex-rollouts-newer-than since)
                     (lzy/org-agent--codex-rollouts-newer-than
                      (encode-time 0 0 0 1 1 1970) t)))
         results)
    (dolist (entry rollouts)
      (let ((rcwd (lzy/org-agent--codex-rollout-cwd (car entry))))
        (when (and rcwd target
                   (equal (file-truename (expand-file-name rcwd)) target))
          (let ((uuid (lzy/org-agent--codex-rollout-uuid (car entry))))
            (when uuid
              (push (cons (car entry) uuid) results))))))
    (nreverse results)))

(defun lzy/org-agent--codex-rollout-cwd (path)
  "Peek line 1 of a codex rollout JSONL and return its `cwd' field, if any.
Reads `payload.cwd' (the current codex schema) with fallback to a
top-level `cwd' for forward-compatibility."
  (condition-case nil
      (with-temp-buffer
        ;; Read just the first line — rollouts can be MB-sized.
        (insert-file-contents path nil 0 16384)
        (goto-char (point-min))
        (let* ((json-object-type 'alist)
               (obj (json-read)))
          (or (alist-get 'cwd (alist-get 'payload obj))
              (alist-get 'cwd obj))))
    ((file-missing file-error end-of-file json-error) nil)))

(defun lzy/org-agent--codex-rollout-uuid (filename)
  "Extract the trailing UUID from a codex rollout filename, or nil."
  (when (string-match
         "rollout-.*-\\([0-9a-fA-F-]\\{36\\}\\)\\.jsonl\\'"
         filename)
    (match-string 1 filename)))

(defun lzy/org-agent--capture-codex-session-id (plist)
  "Find codex's auto-generated session UUID via mtime-diffing
`lzy/org-agent-codex-sessions-dir' and write it to AGENT_SESSION_ID on
the heading at PLIST's :marker.

Retries up to `lzy/org-agent-codex-capture-attempts' times at
`lzy/org-agent-codex-capture-interval'-second intervals; if the capture
fails, leaves a message recommending `lzy/org-agent-relink-codex'.

Invoked by the launcher via the registry's `:post-launch' slot for codex."
  ;; Known limitation: two codex launches in the same cwd in quick
  ;; succession can pick the same newest rollout (whichever codex
  ;; started second). `lzy/org-agent-relink-codex' is the user-facing
  ;; recovery; a stricter per-launch claim set is a future enhancement.
  (let* ((before (current-time))
         (target-cwd (and (plist-get plist :cwd)
                          (file-truename (plist-get plist :cwd))))
         (marker (plist-get plist :marker))
         (attempt 0))
    (cl-labels
        ((tick ()
           (let* ((candidates (lzy/org-agent--codex-candidates-for-cwd
                               target-cwd before))
                  (uuid (and candidates (cdar candidates))))
             (cond
              (uuid
               (cond
                ((not (and (marker-buffer marker)
                           (buffer-live-p (marker-buffer marker))))
                 (message "Codex session %s captured but origin buffer is gone; run M-x lzy/org-agent-relink-codex" uuid))
                (t
                 (org-with-point-at marker
                   (if (not (org-at-heading-p))
                       (message "Codex session %s captured but origin heading is gone; run M-x lzy/org-agent-relink-codex" uuid)
                     (org-entry-put (point) "AGENT_SESSION_ID" uuid)
                     (when (buffer-file-name)
                       (let ((save-silently t))
                         (save-buffer)))
                     (message "Codex session captured: %s" uuid))))))
              ((>= (cl-incf attempt) lzy/org-agent-codex-capture-attempts)
               (message "Codex session UUID not captured automatically. Run M-x lzy/org-agent-relink-codex."))
              (t
               (run-at-time lzy/org-agent-codex-capture-interval nil #'tick))))))
      (run-at-time lzy/org-agent-codex-capture-interval nil #'tick))))

;;;###autoload
(defun lzy/org-agent-relink-codex ()
  "Pick a codex session UUID and write it to the :AGENT: heading at point.
Use this when the auto-capture in `lzy/org-agent--capture-codex-session-id'
failed or attributed the wrong session (e.g. two same-cwd launches
racing). Presents a completing-read
of all rollout files under `lzy/org-agent-codex-sessions-dir' whose
recorded cwd matches the heading's AGENT_CWD, newest first; UUIDs
already attributed to another :AGENT: heading are marked `[claimed]'
so the user can disambiguate.

Sets AGENT_INITIALIZED=t after the write (the chosen rollout already
exists on disk; next `lzy/org-agent-open' should use `codex resume',
not a fresh launch). Overwrites any existing AGENT_SESSION_ID.

If a previously-launched vterm buffer was keyed on the old UUID, it
is left alive (its scrollback may be useful); kill it manually with
`C-x k' if you don't need it."
  (interactive)
  (let* ((plist (lzy/org-agent--at-point))
         (type (plist-get plist :type))
         (cwd (plist-get plist :cwd))
         (marker (plist-get plist :marker)))
    (unless (eq type 'codex)
      (user-error "lzy/org-agent-relink-codex is for codex items; this is %S" type))
    (unless cwd
      (user-error "Heading has no AGENT_CWD to filter codex sessions by"))
    (let* ((candidates (lzy/org-agent--codex-candidates-for-cwd cwd nil)))
      (unless candidates
        (user-error "No codex rollouts found under %s matching cwd %s"
                    lzy/org-agent-codex-sessions-dir cwd))
      ;; Rebuild the marker cache so the [claimed] annotation reflects
      ;; reality even right after Emacs start.
      (lzy/org-agent--rebuild-marker-cache)
      (let* ((claimed (mapcar #'car lzy/org-agent--marker-cache))
             (labels (mapcar
                      (lambda (c)
                        (cons (format "%s    [%s]%s"
                                      (file-name-nondirectory (car c))
                                      (cdr c)
                                      (if (member (cdr c) claimed)
                                          "  [claimed]"
                                        ""))
                              c))
                      candidates))
             (choice (completing-read
                      "Pick codex rollout: "
                      (mapcar #'car labels) nil t))
             (chosen (cdr (assoc choice labels)))
             (uuid (cdr chosen)))
        (unless uuid
          (user-error "No UUID extracted from %s" (car chosen)))
        (org-with-point-at marker
          (unless (org-at-heading-p)
            (user-error "Marker no longer points at a heading"))
          (org-entry-put (point) "AGENT_SESSION_ID" uuid)
          ;; User asserts this rollout exists on disk; next open should
          ;; resume it, not launch fresh.
          (org-entry-put (point) "AGENT_INITIALIZED" "t")
          (when (buffer-file-name)
            (let ((save-silently t))
              (save-buffer))))
        (message "Linked codex UUID: %s" uuid)))))

;;;###autoload
(defun lzy/org-agent-gc ()
  "Delete state files in `lzy/org-agent-state-dir' whose UUID is not
claimed by any :AGENT: heading in `org-agenda-files'. Reports the count.

Useful when sessions have been pruned from your org files but their
hook-written state files remain — the file-notify watcher silently
ignores orphans, but they accumulate over time."
  (interactive)
  (lzy/org-agent--rebuild-marker-cache)
  (let ((known (mapcar #'car lzy/org-agent--marker-cache))
        (deleted 0))
    (when (file-directory-p lzy/org-agent-state-dir)
      (dolist (path (directory-files lzy/org-agent-state-dir t "\\.json\\'"))
        ;; file-regular-p guards against a stray subdirectory named
        ;; `*.json/' matching the regex — `delete-file' on a directory
        ;; signals an error and would abort the loop mid-walk.
        (when (file-regular-p path)
          (let ((session-id (file-name-base path)))
            (unless (member session-id known)
              (delete-file path)
              (cl-incf deleted))))))
    (message "lzy/org-agent-gc: removed %d orphaned state file(s)" deleted)
    deleted))

(provide 'lzy-org-agent)

;;; lzy-org-agent.el ends here
