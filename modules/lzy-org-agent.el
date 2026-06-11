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
;;
;; Initial prompt (fresh launches only):
;;   When `lzy/org-agent-open' launches a fresh session (no
;;   AGENT_INITIALIZED yet), a preview buffer
;;   `*lzy-org-agent: initial prompt*' pops up pre-filled with the
;;   heading's title and body. `C-c C-c' sends the contents as the
;;   agent's first user message; `C-c C-k' aborts the launch entirely.
;;   Resume launches skip this step.
;;;;;;;;;;;;;;;;;

;;; Code:

(require 'org)
(require 'org-clock)
(require 'json)

;; eat is a pure-elisp terminal emulator — no native module, no
;; cmake/libtool prerequisites. Chosen over vterm because eat handles
;; SIGWINCH/resize natively (vterm's libvterm backend cached grid
;; dimensions in ways that fought with --resume sessions and left the
;; agent's UI misaligned until a manual redraw).
(use-package eat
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
     :launch-fresh ("--session-id" :id "--dangerously-skip-permissions")
     :launch-resume ("--resume" :id "--dangerously-skip-permissions")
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

(defun lzy/org-agent--sanitize-title (title)
  "Make TITLE safe for use inside an `*agent:…*' buffer name.
Trims surrounding whitespace, replaces `*' with `_' so the
wrapping asterisks of the buffer name stay balanced, and falls
back to a question-mark placeholder when TITLE is nil or empty
after trimming."
  (let ((trimmed (and title (string-trim title))))
    (if (or (null trimmed) (string-empty-p trimmed))
        "????????"
      (replace-regexp-in-string "\\*" "_" trimmed))))

(defun lzy/org-agent--buffer-name (type title)
  "Buffer name for an agent of TYPE (symbol) and heading TITLE (string)."
  (format "*agent:%s:%s*"
          (symbol-name type)
          (lzy/org-agent--sanitize-title title)))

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
         (title (org-get-heading t t t t)))
    (unless type
      (user-error "Missing AGENT_TYPE on :AGENT: heading"))
    (list :type type
          :cwd cwd
          :cmd cmd
          :args args
          :session-id session-id
          :initialized (and initialized (string= initialized "t"))
          :buffer-name (lzy/org-agent--buffer-name type title)
          :marker (point-marker))))

(defun lzy/org-agent--strip-planning-lines (s)
  "Remove planning-style lines (CLOSED:/SCHEDULED:/DEADLINE: …) from S.
`org-end-of-meta-data' handles the standard planning line right after
the heading, but planning timestamps can also leak into the body —
e.g. when refile leaves a CLOSED: line behind, or the file was
hand-edited so planning sits after the property drawer. This is a
defensive scrub so they never reach the agent's initial prompt."
  (replace-regexp-in-string
   "^[ \t]*\\(?:CLOSED\\|SCHEDULED\\|DEADLINE\\):.*\n?" "" s))

(defun lzy/org-agent--initial-prompt-default (plist)
  "Return the proposed initial-prompt string for the heading at PLIST's :marker.
Format: \"<title>\\n\\n<body>\" when the heading body (post-properties,
post-logbook, post-planning, before next heading) is non-empty;
otherwise just \"<title>\".

Never returns nil — the title is always available."
  (let ((marker (plist-get plist :marker)))
    (org-with-point-at marker
      (org-back-to-heading t)
      (let* ((title (org-get-heading t t t t))
             (heading-end (save-excursion (outline-next-heading) (point))))
        (org-end-of-meta-data t)
        (let ((body (string-trim
                     (lzy/org-agent--strip-planning-lines
                      (buffer-substring-no-properties (point) heading-end)))))
          (if (string-empty-p body)
              title
            (concat title "\n\n" body)))))))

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

(defvar-local lzy/org-agent--prompt-cleanly-exiting nil
  "Non-nil while `--prompt-finalize'/`--prompt-abort' tear down the
buffer themselves, so the buffer-local `kill-buffer-hook' escape
doesn't double-fire on the normal C-c C-c / C-c C-k paths.")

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

(defun lzy/org-agent--prompt-on-kill ()
  "Buffer-local kill-buffer-hook for the prompt buffer.
If the buffer is killed externally (not via C-c C-c / C-c C-k), abort
the recursive edit so the user isn't stranded."
  (unless lzy/org-agent--prompt-cleanly-exiting
    (abort-recursive-edit)))

(defun lzy/org-agent--prompt-finalize ()
  "Capture buffer contents, kill the buffer, exit recursive edit."
  (interactive)
  (setq lzy/org-agent--prompt-result
        (string-trim (buffer-substring-no-properties (point-min) (point-max))))
  (setq lzy/org-agent--prompt-cleanly-exiting t)
  (let ((kill-buffer-query-functions nil))
    (kill-buffer (current-buffer)))
  (exit-recursive-edit))

(defun lzy/org-agent--prompt-abort ()
  "Kill the prompt buffer and abort the launch via `quit'."
  (interactive)
  (setq lzy/org-agent--prompt-cleanly-exiting t)
  (let ((kill-buffer-query-functions nil))
    (kill-buffer (current-buffer)))
  ;; `abort-recursive-edit' signals quit which propagates up through
  ;; `lzy/org-agent-open' — caller doesn't need to branch on a return value.
  (abort-recursive-edit))

(defun lzy/org-agent--read-initial-prompt (default)
  "Pop a preview/edit buffer with DEFAULT pre-filled; return user's text.
Blocks on `recursive-edit'. On C-c C-c returns the trimmed buffer
contents (possibly empty). On C-c C-k — or if the user kills the
prompt buffer externally — signals `quit'."
  (let ((buf (get-buffer-create "*lzy-org-agent: initial prompt*"))
        (lzy/org-agent--prompt-result nil))
    (with-current-buffer buf
      (erase-buffer)
      (lzy/org-agent-prompt-mode)
      (setq lzy/org-agent--prompt-cleanly-exiting nil)
      (add-hook 'kill-buffer-hook
                #'lzy/org-agent--prompt-on-kill nil t)
      (insert default)
      (goto-char (point-max)))
    (pop-to-buffer buf)
    (recursive-edit)
    lzy/org-agent--prompt-result))

(defun lzy/org-agent--splice-id (template id)
  "Replace the `:id' placeholder with ID (a string) inside TEMPLATE list."
  (mapcar (lambda (part) (if (eq part :id) id part)) template))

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
    ;; Guard the corruption case: an item flagged initialized but with
    ;; no session id would splice nil into the template and trip
    ;; shell-quote-argument with a confusing wrong-type-argument error.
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

(defun lzy/org-agent--sidebar-window-p (win)
  "Return non-nil if WIN displays the ORG Todo sidebar buffer."
  (and (window-live-p win)
       (boundp 'lzy/org-todo-sidebar-buffer-name)
       (string= (buffer-name (window-buffer win))
                lzy/org-todo-sidebar-buffer-name)))

(defun lzy/org-agent--mru-window ()
  "Return an MRU non-selected, non-sidebar window in the current frame, or nil."
  (car (sort (seq-filter
              (lambda (w)
                (and (not (eq w (selected-window)))
                     (not (lzy/org-agent--sidebar-window-p w))))
              (window-list nil 'no-mini))
             (lambda (a b) (> (window-use-time a) (window-use-time b))))))

(defun lzy/org-agent--disable-line-numbers ()
  "Turn off display-line-numbers-mode and linum-mode in agent buffers.
Line numbers steal columns from the terminal grid, causing rendering
misalignment.  We disable them only in buffers we own (matched by the
`*agent:' name prefix) so other eat buffers a user might want with
line numbers are untouched."
  (when (string-prefix-p "*agent:" (buffer-name))
    (when (bound-and-true-p display-line-numbers-mode)
      (display-line-numbers-mode -1))
    (when (bound-and-true-p linum-mode)
      (linum-mode -1))))

(add-hook 'eat-mode-hook #'lzy/org-agent--disable-line-numbers)

(defun lzy/org-agent--resolve-binary (plist)
  "Return the binary name to launch for PLIST.
Falls back from AGENT_CMD to the registry's `:binary'."
  (or (plist-get plist :cmd)
      (plist-get (cdr (assq (plist-get plist :type) lzy/org-agent-types))
                 :binary)))

(defun lzy/org-agent--launch (plist)
  "Launch an agent CLI in a fresh `eat' buffer based on PLIST.
PLIST is the resolved item plist from `lzy/org-agent--at-point'.
Returns the new buffer.

Caller is responsible for validating that BINARY is on PATH and CWD
exists, and for ensuring no buffer named `:buffer-name' is already
alive.  The buffer is displayed before `eat-exec' so eat can read
the actual window dimensions for its initial grid sizing."
  (require 'eat)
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
           (buffer-name (plist-get plist :buffer-name))
           (buf (get-buffer-create buffer-name)))
      (with-current-buffer buf
        (unless (eq major-mode 'eat-mode)
          (eat-mode))
        ;; eat-exec reads dimensions from the buffer's window.  The
        ;; caller (`lzy/org-agent-open') is expected to have already
        ;; placed BUF in its intended window; only fall back to
        ;; `display-buffer' if for some reason that wasn't done, so
        ;; we don't fight the user's `display-buffer-alist'.
        (unless (get-buffer-window buf t)
          (display-buffer buf))
        (let* ((default-directory (file-name-as-directory cwd))
               (sid (plist-get plist :session-id))
               (marker (plist-get plist :marker))
               (org-file (and (markerp marker)
                              (buffer-live-p (marker-buffer marker))
                              (buffer-file-name (marker-buffer marker))))
               (process-environment
                (append
                 (and sid (list (concat "AGENT_SESSION_ID=" sid)))
                 (and org-file (list (concat "AGENT_ORG_FILE=" org-file)))
                 process-environment)))
          (unless (and (boundp 'eat-terminal) eat-terminal
                       (eat-term-parameter eat-terminal 'eat--process))
            (eat-exec buf buffer-name "/usr/bin/env" nil
                      (list "sh" "-c" full-cmd))))
        (unless (plist-get plist :initialized)
          (lzy/org-agent--mark-initialized (plist-get plist :marker)))
        (when-let ((post (plist-get entry :post-launch)))
          (when (fboundp post) (funcall post plist))))
      buf)))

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
         (buffer-name (plist-get plist :buffer-name))
         (existing (get-buffer buffer-name))
         (alive (and existing
                     (with-current-buffer existing
                       (and (derived-mode-p 'eat-mode)
                            (let ((proc (get-buffer-process existing)))
                              (and proc (process-live-p proc)))))))
         (target-window (lzy/org-agent--mru-window)))
    ;; Pick the destination window: prefer the MRU non-sidebar window
    ;; if it exists; reuse the selected window when it isn't the
    ;; sidebar or otherwise dedicated; otherwise split the sidebar to
    ;; create a fresh window on the right (mirrors `org-agenda-goto'
    ;; when the agenda buffer is the only visible window).  We force
    ;; the buffer into this chosen window via `set-window-buffer'
    ;; instead of relying on `display-buffer', which would consult
    ;; `display-buffer-alist' and may pick a different window or split
    ;; one.
    (let ((dest (or target-window
                    (and (not (lzy/org-agent--sidebar-window-p
                               (selected-window)))
                         (not (window-dedicated-p (selected-window)))
                         (selected-window))
                    ;; SIZE here is the new width of WINDOW (the
                    ;; sidebar) per `split-window'; the new window on
                    ;; the right gets the remainder, so the agent gets
                    ;; most of the frame and the sidebar keeps its
                    ;; configured width.
                    (let* ((sidebar (selected-window))
                           (sw (and (boundp 'lzy/org-todo-sidebar-width)
                                    lzy/org-todo-sidebar-width)))
                      (split-window sidebar sw 'right)))))
      (cond
       (alive
        (cond
         (dest
          (select-window dest)
          (set-window-buffer dest existing))
         (t
          (pop-to-buffer-same-window existing))))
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
        (when (window-live-p dest)
          (select-window dest)))))
    ;; Clock in on the :AGENT: heading without changing its TODO state.
    ;; Done after launch/pop so any user-visible failure surfaces first,
    ;; but clock-in itself must not break agent open.
    (condition-case err
        (let ((marker (plist-get plist :marker))
              (org-clock-in-switch-to-state nil)
              (org-clock-out-switch-to-state nil))
          (when (and (markerp marker) (marker-buffer marker)
                     ;; Skip if the same heading is already the running clock —
                     ;; some Org versions prompt on "clock in again", which
                     ;; would block repeated agent re-open from the sidebar.
                     (not (and (org-clocking-p)
                               (markerp org-clock-marker)
                               (eq (marker-buffer org-clock-marker)
                                   (marker-buffer marker))
                               (let ((hd (org-with-point-at marker
                                           (org-back-to-heading t)
                                           (point))))
                                 (org-with-point-at org-clock-marker
                                   (org-back-to-heading t)
                                   (= (point) hd))))))
            (org-with-point-at marker
              (org-clock-in))))
      (error (message "lzy/org-agent-open: clock-in failed: %s"
                      (error-message-string err))))))

(defun lzy/org-agent--kill-session (plist)
  "Shut down the agent session described by PLIST.
Sends `/exit' + RET to the eat terminal (Claude's documented graceful-
shutdown slash command), force-kills the buffer after a 2s grace period
if still alive, and deletes the session's state file under
`lzy/org-agent-state-dir' so the watcher doesn't reapply a stale state.

Codex does not support `/exit' as a slash command; for codex sessions
the string is harmless (echoed as a prompt at worst) and the force-kill
still cleans up.

Returns non-nil if a buffer was killed or a state file was deleted.

The watcher's filter ignores `deleted' events, so removing the state
file does not retrigger `--apply-state'."
  (let* ((buffer-name (plist-get plist :buffer-name))
         (session-id (plist-get plist :session-id))
         (buf (get-buffer buffer-name))
         (did-something nil))
    (when (buffer-live-p buf)
      (setq did-something t)
      (with-current-buffer buf
        (when (and (derived-mode-p 'eat-mode)
                   (let ((proc (get-buffer-process buf)))
                     (and proc (process-live-p proc)))
                   (boundp 'eat-terminal) eat-terminal)
          ;; "/exit\C-m" = "/exit" + carriage return, which the agent
          ;; CLI receives as the submitted slash command.
          (ignore-errors
            (eat-term-send-string eat-terminal "/exit\C-m"))))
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
    ;; terminal crashed and the buffer is already gone, the state file
    ;; may remain.
    (when session-id
      (let ((path (expand-file-name (concat session-id ".json")
                                    lzy/org-agent-state-dir)))
        (when (file-exists-p path)
          (setq did-something t)
          (delete-file path))))
    did-something))

;;;###autoload
(defun lzy/org-agent-kill ()
  "Kill the agent buffer for the :AGENT: item at point.

Leaves the org keyword unchanged — user marks DONE manually when the
work is finished. Leaves AGENT_INITIALIZED unchanged so the next
`lzy/org-agent-open' resumes via `--resume <id>'.

See `lzy/org-agent--kill-session' for the shutdown mechanics."
  (interactive)
  (let* ((plist (lzy/org-agent--at-point))
         (did (lzy/org-agent--kill-session plist)))
    (message (if did "Killed agent: %s" "No live agent or state for: %s")
             (plist-get plist :buffer-name))))

;; ---------------------------------------------------------------------------
;; Done-state hook
;;
;; Fires when an :AGENT: heading transitions to DONE. Each hook function
;; receives the resolved item plist (same shape as `lzy/org-agent--at-point').
;; The watcher path in `--apply-state' let-binds
;; `org-after-todo-state-change-hook' to nil, so this only runs on user-
;; driven DONE transitions — which is what we want (the Claude hook script
;; never emits DONE).

(defcustom lzy/org-agent-done-hook '(lzy/org-agent-done-close-buffer)
  "Abnormal hook run when an :AGENT: heading transitions to DONE.
Each function is called with one argument: the agent item plist as
returned by `lzy/org-agent--at-point' (keys: :type :cwd :cmd :args
:session-id :initialized :buffer-name :marker).

Customize this to attach automated behaviors when a coding-agent
session is marked done — e.g. close the agent buffer, archive the
heading, post a notification."
  :type 'hook
  :group 'lzy/org-agent)

(defun lzy/org-agent-done-close-buffer (plist)
  "Shut down and kill the agent buffer described by PLIST.
Intended for `lzy/org-agent-done-hook'. Delegates to
`lzy/org-agent--kill-session', so it sends `/exit' to the eat terminal,
force-kills the buffer after a 2s grace period, and removes the
session's state file."
  (lzy/org-agent--kill-session plist))

(defvar org-state)

(defun lzy/org-agent--maybe-run-done-hook ()
  "If point is on an :AGENT: heading transitioning to DONE, run
`lzy/org-agent-done-hook' with the resolved item plist.

Attached to `org-after-todo-state-change-hook'; `org-state' is bound
by org to the new TODO state during the hook."
  (when (and (boundp 'org-state)
             (equal org-state "DONE")
             (org-at-heading-p)
             (member "AGENT" (org-get-tags nil t)))
    (let ((plist (ignore-errors (lzy/org-agent--at-point))))
      (when plist
        (run-hook-with-args 'lzy/org-agent-done-hook plist)))))

(add-hook 'org-after-todo-state-change-hook
          #'lzy/org-agent--maybe-run-done-hook)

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

(defun lzy/org-agent--inherit-from-anchor (property)
  "Walk up the outline from `lzy/--agenda-capture-anchor' and return the
first non-nil value of PROPERTY (without org's own inheritance), or nil
if no ancestor (including the anchor heading itself) sets it. Returns
nil when the anchor is unset, dead, or no longer on a heading."
  (let ((anchor (bound-and-true-p lzy/--agenda-capture-anchor)))
    (when (and anchor
               (markerp anchor)
               (marker-buffer anchor)
               (buffer-live-p (marker-buffer anchor)))
      (org-with-point-at anchor
        (when (org-at-heading-p)
          (let ((found nil)
                (keep-going t))
            (while keep-going
              (let ((val (org-entry-get (point) property nil)))
                (when (and val (not (string-empty-p val)))
                  (setq found val)
                  (setq keep-going nil)))
              (when keep-going
                (unless (org-up-heading-safe)
                  (setq keep-going nil))))
            found))))))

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

If a previously-launched terminal buffer was keyed on the old UUID, it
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
