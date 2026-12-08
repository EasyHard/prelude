;;; lzy-org-agent.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; Coding-agent (Copilot, Claude, Codex) sessions backed by `:AGENT:` org items.
;; Sessions resume across Emacs/system restarts via the agent CLIs' own
;; session IDs stored in the AGENT_SESSION_ID property.
;;
;; See docs/plans/2026-05-10-org-agent-items-design.md for the full design.
;;;;;;;;;;;;;;;;;

;;;; Usage ;;;;
;; Commands (interactive entry points):
;;   `lzy/org-agent-open'         pop or relaunch the agent for the
;;                                :AGENT: heading at point.
;;   Local sessions run in a Herdr Core (hc) terminal by default
;;   (`lzy/org-agent-local-backend'): the EAT buffer runs `hc attach',
;;   closing it only detaches, and opening the item again reattaches
;;   while the terminal (AGENT_HC_NAME) is live, or starts/resumes the
;;   CLI in a new one.  The same session is visible in `hc ls', the
;;   Herdr app and phone clients.
;;   When AGENT_HOST is set, Copilot runs in a multiplexer session on
;;   that SSH host: tmux behind a POSIX login shell, or psmux's shared
;;   server behind a Windows PowerShell login shell (pwsh 7 required).
;;   Closing the EAT buffer detaches; opening again reattaches.
;;   Over a slow link, `C-c C-l' (EAT line mode) composes the prompt
;;   locally; RET sends it and submits after
;;   `lzy/org-agent-line-submit-delay'.  `C-c M-d' returns to char mode.
;;   AGENT_TYPE `copilot-ahp' runs the session on an Agent Host
;;   Protocol host reached through Mission Control: AGENT_AHP_HOST is
;;   the host's SSH alias.  Its environment ID is read once over SSH
;;   from the host's Copilot logs and cached; a launch that reports the
;;   ID invalid looks it up again and retries once.
;;   The local client types without SSH lag, and the session survives
;;   the client closing.  The first open records the new session's ID
;;   in AGENT_SESSION_ID; later opens resume it.  It uses the same
;;   approval mode and model as `copilot' items.  Creating a Copilot
;;   item asks "Run on": `local', or a devbox for a `copilot-ahp' item;
;;   the default is the previous answer.
;;   `lzy/org-agent-kill'         /exit + force-kill after 2s; deletes
;;                                local state file; leaves keyword alone.
;;   `lzy/org-agent-relink-codex' pick a historical codex rollout by
;;                                cwd and overwrite AGENT_SESSION_ID
;;                                (recovery for capture failures).
;;   `lzy/org-agent-gc'           prune orphan state files under
;;                                `lzy/org-agent-state-dir'.
;;   `lzy/org-agent-prefix-key' (default <kp-5>) or
;;   `lzy/org-agent-alt-prefix-key' (default C-c j) followed by
;;     i  next agent buffer waiting for input (INPT)
;;     n  next agent buffer
;;     l  scroll the Copilot TUI to its latest "Task complete"
;;
;; Capture template (in `org-capture-templates'):
;;   `c'   Coding agent — prompts for type + cwd, then inserts an
;;         AGNT-keyworded :AGENT: heading. Types that support caller-chosen
;;         session IDs get one pre-filled; codex captures its ID post-launch
;;         from ~/.codex/sessions/.  Once the capture is finalized the
;;         session starts in a background buffer (no window, no clock-in),
;;         with the captured title and body as the initial prompt.
;;
;; Agenda dispatch (in `org-agenda-custom-commands'):
;;   `C-c a A'   list all coding-agent sessions (non-DONE).
;;
;; Auto-status (Claude only — codex CLI doesn't expose hooks yet):
;;   On first claude launch, hooks land in ~/.claude/settings.json
;;   pointing at ~/.claude/hooks/lzy-org-agent-hook.sh. Each event
;;   writes <STATE_DIR>/<session-id>.json; this module's file-notify
;;   watcher flips the org keyword AGNT <-> INPT accordingly.
;;   Local Copilot sessions get the same AGNT <-> INPT flip from a timer
;;   that tails ~/.copilot/session-state/<id>/events.jsonl: a finished
;;   turn or an open `ask_user' call means INPT.
;;   Sessions on the hc backend take their state from `hc events'
;;   instead: the program's own status report (working -> AGNT; idle,
;;   done, blocked or error -> INPT) for any terminal labelled
;;   org_session=<AGENT_SESSION_ID>, local or on an added machine.
;;
;; Initial prompt (fresh launches only):
;;   When `lzy/org-agent-open' launches a fresh session (no
;;   AGENT_INITIALIZED yet), a preview buffer
;;   `*lzy-org-agent: initial prompt*' pops up pre-filled with the
;;   heading's title and body. `C-c C-c' sends the contents as the
;;   agent's first user message and stores it in a sidebar-ignored
;;   `Initial' child; `C-c C-k' aborts the launch entirely.
;;   Resume launches skip this step, and so do sessions started right
;;   after a `c' capture (the captured text is used as is).
;;;;;;;;;;;;;;;;;

;;; Code:

(require 'org)
(require 'org-clock)
(require 'json)
(require 'cl-lib)

(defvar lzy/--agenda-capture-anchor nil
  "Marker for the agenda item that the in-flight capture is relative to.")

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

(defcustom lzy/org-agent-default-type 'copilot
  "Agent type selected by default when creating or promoting an agent item."
  :type '(choice (const copilot) (const copilot-ahp) (const claude)
                 (const codex))
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-ahp-last-host-file
  (expand-file-name "ahp-last-host" lzy/org-agent-state-dir)
  "File remembering the last Copilot host picked when creating an item.
It holds \"local\" or an SSH alias, and seeds the next prompt's default."
  :type 'file
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-ahp-port-mapping-file "~/.devbox/port-mapping.json"
  "JSON file whose keys name devboxes; each is offered as devbox-<key>."
  :type 'file
  :group 'lzy/org-agent)

(defconst lzy/org-agent--copilot-flags
  '("--mode" "autopilot"
    "--yolo"
    "--model" "claude-opus-5.5"
    "--context" "long_context"
    "--reasoning-effort" "medium")
  "Approval mode and model flags shared by `copilot' and `copilot-ahp'.")

(defvar lzy/org-agent-types
  `((copilot
     :binary "agency"
     :pre-fill-id t
     :launch-fresh ("copilot" "--session-id" :id
                    ,@lzy/org-agent--copilot-flags)
     :launch-resume ("copilot" "--session-id" :id
                     ,@lzy/org-agent--copilot-flags)
     :initial-prompt-args ("-i")
     :post-launch nil
     :ensure-hooks nil
     :status-watcher nil
     :redraw-key "l")
    ;; A session on an Agent Host Protocol host, reached through Mission
    ;; Control.  The host ignores --session-id and --model when creating
    ;; a session, so the ID is read back from the client log and the
    ;; model and initial prompt are typed in by the post-launch step.
    (copilot-ahp
     :binary "copilot"
     :pre-fill-id nil
     :ahp t
     :launch-fresh ("--experimental" "--environment" :ahp-env
                    "--log-dir" :log-dir
                    ,@lzy/org-agent--copilot-flags)
     :launch-resume ("--experimental" "--environment" :ahp-env
                     "--resume" :id
                     ,@lzy/org-agent--copilot-flags)
     :initial-prompt-args nil
     :initial-prompt-in-terminal t
     :post-launch lzy/org-agent--ahp-post-launch
     :ensure-hooks nil
     :status-watcher nil
     :redraw-key "l")
    (claude
     :binary "claude"
     :pre-fill-id t
     :launch-fresh ("--session-id" :id "--dangerously-skip-permissions")
     :launch-resume ("--resume" :id "--dangerously-skip-permissions")
     :initial-prompt-args nil
     :post-launch nil
     :ensure-hooks lzy/org-agent--ensure-claude-hooks
     :status-watcher t
     :redraw-key "l")
    (codex
     :binary "codex"
     :pre-fill-id nil
     :launch-fresh ()
     :launch-resume ("resume" :id)
     :initial-prompt-args nil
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
  '("AGENT_TYPE" "AGENT_CWD" "AGENT_CMD" "AGENT_ARGS" "AGENT_HOST"
    "AGENT_AHP_HOST")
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

(defun lzy/org-agent--remote-cwd (host cwd)
  "Return the host-native absolute CWD for SSH HOST.
Accept a path selected through TRAMP, an absolute POSIX path, or an
absolute Windows drive path such as C:\\src\\repo."
  (let ((path (if (file-remote-p cwd)
                  (progn
                    (unless (equal (file-remote-p cwd)
                                   (format "/ssh:%s:" host))
                      (user-error "AGENT_CWD is not on AGENT_HOST %s: %s"
                                  host cwd))
                    (file-remote-p cwd 'localname))
                cwd)))
    (cond
     ((string-match-p "\\`[A-Za-z]:[\\/]" path)
      (let ((trimmed (replace-regexp-in-string "[\\/]+\\'" "" path)))
        (if (= (length trimmed) 2) (concat trimmed "\\") trimmed)))
     ((and (file-name-absolute-p path)
           (not (file-remote-p path)))
      (directory-file-name path))
     (t (user-error "AGENT_CWD must be an absolute path on %s: %s"
                    host cwd)))))

(defun lzy/org-agent--read-remote-cwd (host &optional default)
  "Read an absolute working directory on SSH HOST, defaulting to DEFAULT.
POSIX hosts are browsed through TRAMP; TRAMP needs a POSIX shell, so
PowerShell hosts take a typed Windows path instead."
  (lzy/org-agent--remote-cwd
   host
   (if (eq (lzy/org-agent--remote-platform host) 'powershell)
       (read-string (format "Working directory on %s (Windows path): " host)
                    default)
     (read-directory-name
      "Working directory: "
      (file-name-as-directory
       (concat (format "/ssh:%s:" host) (or default "/")))))))

(defun lzy/org-agent--at-point ()
  "Return a plist describing the agent item at point.
Resolves properties with org's standard inheritance.

Plist keys: :type :host :ahp-host :cwd :cmd :args :session-id
:initialized :buffer-name :marker.

Signals `user-error' if point is not on a heading tagged :AGENT:.

The :AGENT: tag must be present directly on the heading; an inherited
:AGENT: tag is not enough.

The :cwd value is a local expanded path, or a host-native absolute path
when AGENT_HOST is set.  Callers should not re-expand it locally.

`AGENT_INITIALIZED' is recognized only when its value is exactly the
string \"t\" (matching `lzy/org-agent--mark-initialized'); other values
count as not-initialized."
  (unless (and (org-at-heading-p)
               (member "AGENT" (org-get-tags nil t)))
    (user-error "Not on an :AGENT: heading"))
  (let* ((type-str (org-entry-get (point) "AGENT_TYPE" t))
         (type (and type-str (intern type-str)))
         (host (org-entry-get (point) "AGENT_HOST" t))
         (ahp-host (org-entry-get (point) "AGENT_AHP_HOST" t))
         (cwd-raw (org-entry-get (point) "AGENT_CWD" t))
         (cwd (and cwd-raw
                   (if host
                       (lzy/org-agent--remote-cwd host cwd-raw)
                     (expand-file-name cwd-raw))))
         (cmd (org-entry-get (point) "AGENT_CMD" t))
         (args (org-entry-get (point) "AGENT_ARGS" t))
         (session-id (org-entry-get (point) "AGENT_SESSION_ID"))
         (initialized (org-entry-get (point) "AGENT_INITIALIZED"))
         (title (org-get-heading t t t t)))
    (unless type
      (user-error "Missing AGENT_TYPE on :AGENT: heading"))
    (when (and host (or (string-empty-p host)
                        (string-match-p "[[:space:][:cntrl:]]" host)
                        (string-prefix-p "-" host)))
      (user-error "Invalid AGENT_HOST: %S" host))
    (list :type type
          :host host
          :ahp-host ahp-host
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

If a prior launch failed after saving an edited prompt under `Initial',
use that saved text on retry.  Never returns nil."
  (let ((marker (plist-get plist :marker)))
    (org-with-point-at marker
      (org-back-to-heading t)
      (let* ((title (org-get-heading t t t t))
             (heading-end (save-excursion (outline-next-heading) (point))))
        (org-end-of-meta-data t)
        (let ((body (string-trim
                     (lzy/org-agent--strip-planning-lines
                      (buffer-substring-no-properties (point) heading-end)))))
          (if (not (string-empty-p body))
              (concat title "\n\n" body)
            (let ((saved
                   (save-excursion
                     (org-with-point-at marker
                       (when-let* ((child (lzy/org-agent--find-direct-child
                                           "Initial")))
                         (goto-char child)
                         (org-end-of-meta-data t)
                         (string-trim
                          (buffer-substring-no-properties
                           (point)
                           (save-excursion
                             (outline-next-heading) (point)))))))))
              (if (and saved (not (string-empty-p saved)))
                  saved
                title))))))))

(defun lzy/org-agent--find-direct-child (title)
  "Return point at the direct child heading named TITLE, or nil.
Point must be on the parent heading."
  (let ((parent-level (org-current-level))
        (subtree-end (copy-marker
                      (save-excursion (org-end-of-subtree t)))))
    (unwind-protect
        (save-excursion
          (forward-line 1)
          (catch 'found
            (while (re-search-forward org-heading-regexp subtree-end t)
              (org-back-to-heading t)
              (let ((level (org-current-level)))
                (cond
                 ((<= level parent-level)
                  (throw 'found nil))
                 ((and (= level (1+ parent-level))
                       (equal (org-get-heading t t t t) title))
                  (throw 'found (point)))))
              (forward-line 1))))
      (set-marker subtree-end nil))))

(defun lzy/org-agent--save-initial-prompt (plist prompt)
  "Store PROMPT under a direct `Initial' child of PLIST's heading.

Direct body text below the agent heading is removed because it was the
source of the proposed prompt. Existing child headings are preserved.
If an `Initial' child already exists, replace its direct body so retries
remain idempotent. Mark the child IgnoreOnTodoSidebar without replacing
any of its other tags."
  (unless (stringp prompt)
    (error "Initial prompt must be a string"))
  (let ((marker (plist-get plist :marker)))
    (org-with-point-at marker
      (org-back-to-heading t)
      (let* ((parent-pos (point))
             (parent-level (org-current-level))
             (body-start (save-excursion
                           (org-end-of-meta-data t)
                           (point)))
             (body-end (save-excursion
                         (goto-char body-start)
                         (if (re-search-forward org-heading-regexp nil t)
                             (line-beginning-position)
                           (point-max)))))
        (delete-region body-start body-end)
        (goto-char parent-pos)
        (let ((initial-pos (lzy/org-agent--find-direct-child "Initial")))
          (unless initial-pos
            (goto-char body-start)
            (insert (make-string (1+ parent-level) ?*) " Initial\n")
            (setq initial-pos body-start))
          (goto-char initial-pos)
          (org-toggle-tag "IgnoreOnTodoSidebar" 'on)
          (org-end-of-meta-data t)
          (let ((content-start (point))
                (content-end (save-excursion
                               (if (re-search-forward
                                    org-heading-regexp nil t)
                                   (line-beginning-position)
                                 (point-max)))))
            (delete-region content-start content-end)
            (goto-char content-start)
            (insert prompt)
            (unless (or (string-empty-p prompt)
                        (string-suffix-p "\n" prompt))
              (insert "\n")))))
      (when (buffer-file-name)
        (let ((save-silently t))
          (save-buffer))))))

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

(defun lzy/org-agent--splice-plist (template plist)
  "Replace `:ahp-env' and `:log-dir' in TEMPLATE with PLIST's values.
Signal `user-error' when a placeholder's value is missing."
  (mapcar (lambda (part)
            (if (memq part '(:ahp-env :log-dir))
                (or (plist-get plist part)
                    (user-error "Agent launch is missing %s" part))
              part))
          template))

(defun lzy/org-agent--build-cli-args (entry plist)
  "Build the CLI argument list for a launch.

ENTRY is the registry plist for the agent type.
PLIST is the resolved item plist from `lzy/org-agent--at-point',
optionally augmented with `:initial-prompt' for fresh launches.

Picks the resume template if AGENT_INITIALIZED is true and a session id
is known, otherwise the fresh-launch template. Splices the session id
and the `:ahp-env'/`:log-dir' placeholders, appends any AGENT_ARGS the
user supplied on the heading, and — only on fresh launches of types
without `:initial-prompt-in-terminal' — appends the registry's
`:initial-prompt-args' followed by `:initial-prompt' when it is a
non-empty string."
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
    (let ((args (lzy/org-agent--splice-plist
                 (lzy/org-agent--splice-id template id) plist))
          (extra (plist-get plist :args))
          (prompt-args (plist-get entry :initial-prompt-args))
          (prompt (plist-get plist :initial-prompt)))
      (when extra
        (setq args (append args (split-string-and-unquote extra))))
      (when (and fresh (stringp prompt) (not (string-empty-p prompt))
                 (not (plist-get entry :initial-prompt-in-terminal)))
        (setq args (append args prompt-args (list prompt))))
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
    ;; Global line numbers are enabled after `eat-mode-hook' runs.
    (add-hook 'after-change-major-mode-hook
              #'lzy/org-agent--disable-line-numbers t t)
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

(defvar-local lzy/org-agent--connected-session nil
  "Remote host and session ID connected to this agent buffer.")

(defcustom lzy/org-agent-line-submit-delay 0.3
  "Seconds between sending EAT line-mode input and the Enter that submits it.
Copilot treats text and a carriage return arriving together as a paste,
and inserts the return as a newline instead of submitting."
  :type 'number
  :group 'lzy/org-agent)

(defun lzy/org-agent--term-submit (buf text &optional then)
  "Type TEXT into BUF's terminal, then press Enter after a pause.
The pause is `lzy/org-agent-line-submit-delay'.  Call THEN, if
non-nil, once Enter has been sent.  Sends run in BUF because EAT's
input function reads the current buffer's `eat-terminal'."
  (let ((term (buffer-local-value 'eat-terminal buf)))
    (with-current-buffer buf
      (eat-term-send-string term text))
    (run-at-time lzy/org-agent-line-submit-delay nil
                 (lambda ()
                   (when (and (buffer-live-p buf)
                              (eq term (buffer-local-value 'eat-terminal buf)))
                     (with-current-buffer buf
                       (eat-term-send-string term "\r"))
                     (when then (funcall then)))))))

(defun lzy/org-agent--line-send ()
  "Send EAT line-mode input to Copilot, then submit it with Enter.
Used as `eat-line-input-send-function' in remote agent buffers.  Line
mode appends a newline (C-j), which Copilot inserts into the prompt, so
it is dropped and a carriage return is sent after
`lzy/org-agent-line-submit-delay'."
  (lzy/org-agent--term-submit (current-buffer)
                              (string-remove-suffix "\n" (buffer-string)))
  (narrow-to-region (eat-term-end eat-terminal) (point-max)))

;; ---------------------------------------------------------------------------
;; Copilot sessions on an Agent Host Protocol host (`copilot-ahp')
;;
;; The local client reaches the host through Mission Control with
;; `--environment'.  When creating a session the host ignores
;; --session-id and --model, so a fresh launch reads the new session ID
;; from the client's log, then types `/model' and the initial prompt.
;; The model is stored with the session on the host, so resumes need
;; neither step.

(defcustom lzy/org-agent-ahp-capture-timeout 60
  "Seconds to wait for a fresh `copilot-ahp' client to create its session."
  :type 'number
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-ahp-ready-timeout 30
  "Seconds to wait for a new `copilot-ahp' session to accept input, and
again for its `/model' change to be confirmed in the client log.  When
either wait expires, the next step runs anyway."
  :type 'number
  :group 'lzy/org-agent)

(defconst lzy/org-agent--ahp-create-re
  "relay createSession {\"uri\":\"ahp-session:/\\([0-9a-fA-F-]+\\)\"}"
  "Client log line naming the session a relay client created.")

(defconst lzy/org-agent--ahp-ready-re "^ remote "
  "Footer text Copilot shows once it is attached to a remote session.")

(defconst lzy/org-agent--ahp-env-re
  "registered with Mission Control {\"env_id\":\"\\([0-9a-fA-F-]+\\)\""
  "Host log line naming the Mission Control environment it registered.")

(defconst lzy/org-agent--ahp-gone-re "Environment '[^']*' no longer exists"
  "Client error printed when its `--environment' ID is invalid.")

(defvar lzy/org-agent--ahp-envs (make-hash-table :test #'equal)
  "Cache of AHP host (SSH alias) -> Mission Control environment ID.")

(defvar lzy/org-agent--ps-decoder)

(defun lzy/org-agent--ahp-lookup-env (host)
  "Read SSH HOST's AHP environment ID from its Copilot logs.
Only reads log files, so running sessions on HOST are not disturbed."
  (message "Looking up the AHP environment of %s..." host)
  (let* ((pattern "registered with Mission Control {\"env_id\":\"[^\"]*\"")
         (output
          (if (eq (lzy/org-agent--remote-platform host) 'powershell)
              (lzy/org-agent--remote-call
               host lzy/org-agent--ps-decoder
               (base64-encode-string
                (encode-coding-string
                 (concat
                  "$logs = Get-ChildItem (Join-Path $HOME '.copilot\\logs') -Filter *.log -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending\n"
                  "foreach ($f in $logs) {\n"
                  "  $m = Select-String -LiteralPath $f.FullName -Pattern '" pattern "' | Select-Object -Last 1\n"
                  "  if ($m) { $m.Matches[0].Value; break }\n"
                  "}\n")
                 'utf-8)
                t))
            (lzy/org-agent--remote-call
             host
             (format "for f in $(ls -t ~/.copilot/logs/*.log 2>/dev/null); do grep -o %s \"$f\" | tail -n 1 | grep . && break; done; true"
                     (shell-quote-argument pattern))))))
    (if (string-match lzy/org-agent--ahp-env-re output)
        (match-string 1 output)
      (user-error "No AHP environment in %s's Copilot logs; run copilot there so it registers with Mission Control"
                  host))))

(defun lzy/org-agent--ahp-env (host &optional refresh)
  "Return HOST's AHP environment ID, cached for this Emacs.
With REFRESH, or when nothing is cached, look it up over SSH."
  (unless (and (stringp host) (not (string-empty-p host)))
    (user-error "copilot-ahp items need AGENT_AHP_HOST"))
  (or (and (not refresh) (gethash host lzy/org-agent--ahp-envs))
      (puthash host (lzy/org-agent--ahp-lookup-env host)
               lzy/org-agent--ahp-envs)))

(defun lzy/org-agent--ahp-handle-exit (proc plist)
  "Relaunch PLIST once with a fresh environment ID if PROC's ID was invalid.
PROC is the `copilot-ahp' client.  When it exits with an error saying
its environment no longer exists, look the ID up again over SSH and,
if it changed, launch again in the same buffer."
  (let ((buf (process-buffer proc)))
    (when (and (memq (process-status proc) '(exit signal))
               (not (eql (process-exit-status proc) 0))
               (not (plist-get plist :ahp-retried))
               (buffer-live-p buf)
               (with-current-buffer buf
                 (save-excursion
                   (goto-char (point-min))
                   (re-search-forward lzy/org-agent--ahp-gone-re nil t))))
      (let* ((host (plist-get plist :ahp-host))
             (old (plist-get plist :ahp-env))
             (new (condition-case err
                      (lzy/org-agent--ahp-env host t)
                    (user-error (message "%s" (error-message-string err))
                                nil))))
        (cond
         ((null new))
         ((equal new old)
          (message "copilot-ahp: %s's AHP environment %s no longer exists"
                   host old))
         (t
          (when-let* ((dir (plist-get plist :log-dir)))
            (delete-directory dir t))
          (let ((retry (copy-sequence plist)))
            (setq retry (plist-put retry :ahp-env new))
            (setq retry (plist-put retry :ahp-retried t))
            (setq retry (plist-put retry :log-dir nil))
            (with-current-buffer buf
              (lzy/org-agent--launch retry)))))))))

(defun lzy/org-agent--ahp-watch-exit (proc plist)
  "Run `lzy/org-agent--ahp-handle-exit' when PROC, launched from PLIST, ends.
The handler runs from a timer: it may block on SSH, and a relaunch
from inside EAT's sentinel never renders the new client's output."
  (when proc
    (add-function :after (process-sentinel proc)
                  (lambda (p _event)
                    (when (memq (process-status p) '(exit signal))
                      (run-at-time 0 nil #'lzy/org-agent--ahp-handle-exit
                                   p plist))))))

(defun lzy/org-agent--copilot-model ()
  "Return the model in `lzy/org-agent--copilot-flags'."
  (cadr (member "--model" lzy/org-agent--copilot-flags)))

(defun lzy/org-agent--ahp-log-match (dir regexp)
  "Return group 1 (or t) of the first REGEXP match in DIR's client logs."
  (catch 'found
    (dolist (file (and (file-directory-p dir)
                       (directory-files dir t "\\.log\\'")))
      (with-temp-buffer
        (insert-file-contents file)
        (when (re-search-forward regexp nil t)
          (throw 'found (or (match-string 1) t)))))
    nil))

(defun lzy/org-agent--ahp-session-from-logs (dir)
  "Return the session ID created by the client logging to DIR, or nil."
  (lzy/org-agent--ahp-log-match dir lzy/org-agent--ahp-create-re))

(defun lzy/org-agent--ahp-model-set-p (dir id model)
  "Return non-nil once the client logging to DIR set session ID's MODEL."
  (lzy/org-agent--ahp-log-match
   dir (format "relay updated draft model {\"uri\":\"ahp-session:/%s\",\"model\":\"%s\"}"
               (regexp-quote id) (regexp-quote model))))

(defun lzy/org-agent--ahp-record-id (marker id)
  "Write session ID to AGENT_SESSION_ID on the heading at MARKER."
  (if (not (and (markerp marker) (buffer-live-p (marker-buffer marker))))
      (message "copilot-ahp session %s was created, but its Org buffer is gone" id)
    (org-with-point-at marker
      (if (not (org-at-heading-p))
          (message "copilot-ahp session %s was created, but its heading is gone" id)
        (org-entry-put (point) "AGENT_SESSION_ID" id)
        (when (buffer-file-name)
          (let ((save-silently t))
            (save-buffer)))
        (message "copilot-ahp session: %s" id)))))

(defun lzy/org-agent--ahp-ready-p (buf)
  "Return non-nil when BUF's Copilot client is attached to its session."
  (with-current-buffer buf
    (save-excursion
      (goto-char (point-min))
      (re-search-forward lzy/org-agent--ahp-ready-re nil t))))

(defun lzy/org-agent--ahp-post-launch (plist)
  "Finish a fresh `copilot-ahp' launch described by PLIST.
Poll the client log in PLIST's :log-dir for the new session ID and
record it on the heading.  Once the client is attached, select the
model shared with `copilot' sessions, wait until the client log shows
the model applied, and submit the :initial-prompt.  Resumed launches
\(no :log-dir) need nothing."
  (when-let* ((dir (plist-get plist :log-dir)))
    (let ((buf (get-buffer (plist-get plist :buffer-name)))
          (marker (plist-get plist :marker))
          (prompt (plist-get plist :initial-prompt))
          (model (lzy/org-agent--copilot-model))
          (deadline (+ (float-time) lzy/org-agent-ahp-capture-timeout))
          id)
      (cl-labels
          ((send-prompt ()
             (when (and (buffer-live-p buf) (stringp prompt)
                        (not (string-empty-p prompt)))
               (lzy/org-agent--term-submit buf prompt)))
           (wait-model ()
             (cond
              ((not (buffer-live-p buf)))
              ((lzy/org-agent--ahp-model-set-p dir id model) (send-prompt))
              ((> (float-time) deadline)
               (message "copilot-ahp: %s not confirmed for %s; sending the prompt anyway"
                        model id)
               (send-prompt))
              (t (run-at-time 0.5 nil #'wait-model))))
           (configure ()
             (setq deadline (+ (float-time) lzy/org-agent-ahp-ready-timeout))
             (lzy/org-agent--term-submit buf (concat "/model " model)
                                         #'wait-model))
           (wait-ready ()
             (cond
              ((not (buffer-live-p buf)))
              ((or (lzy/org-agent--ahp-ready-p buf)
                   (> (float-time) deadline))
               (configure))
              (t (run-at-time 0.5 nil #'wait-ready))))
           (capture ()
             (setq id (lzy/org-agent--ahp-session-from-logs dir))
             (cond
              ;; A retry removed this launch's log directory, or the
              ;; client exited; the exit handler reports that.
              ((not (file-directory-p dir)))
              ((not (and (buffer-live-p buf)
                         (process-live-p (get-buffer-process buf))))
               nil)
              (id
               (lzy/org-agent--ahp-record-id marker id)
               (setq deadline (+ (float-time) lzy/org-agent-ahp-ready-timeout))
               (wait-ready))
              ((> (float-time) deadline)
               (message "copilot-ahp: no session ID in the client log under %s"
                        dir))
              (t (run-at-time 1 nil #'capture)))))
        (run-at-time 1 nil #'capture)))))

(defun lzy/org-agent--remote-session-name (plist)
  "Return a stable tmux/psmux session name for the Copilot session in PLIST."
  (let ((id (plist-get plist :session-id)))
    (unless (and (stringp id) (not (string-empty-p id)))
      (user-error "Remote Copilot sessions require AGENT_SESSION_ID"))
    (concat "lzy-agent-" (substring (secure-hash 'sha256 id) 0 24))))

(defun lzy/org-agent--remote-binary (plist)
  "Return the executable to invoke on PLIST's host.
The local Copilot registry uses `agency' as a wrapper; the remote host
runs the Copilot CLI directly unless AGENT_CMD overrides it."
  (or (plist-get plist :cmd) "copilot"))

(defun lzy/org-agent--remote-call (host script &optional input)
  "Run SCRIPT on SSH HOST and return its output, or signal a user error.
When INPUT is non-nil, send it as the command's standard input."
  (let ((ssh (or (executable-find "ssh")
                 (user-error "ssh is not on PATH"))))
    (with-temp-buffer
      (let* ((default-directory user-emacs-directory)
             (args (list "-o" "BatchMode=yes"
                         "-o" "ConnectTimeout=10"
                         "-T" "--" host script))
             (status (if input
                         (progn
                           (insert input)
                           (apply #'call-process-region (point-min) (point-max)
                                  ssh t (list t t) nil args))
                       (apply #'call-process ssh nil (list (current-buffer) t)
                              nil args)))
             (output (string-trim
                      (replace-regexp-in-string "\r" "" (buffer-string)))))
        (unless (equal status 0)
          (user-error "Remote agent on %s failed (%s): %s"
                      host status output))
        output))))

(defvar lzy/org-agent--remote-platforms (make-hash-table :test #'equal)
  "Cache of SSH host -> remote platform (`posix' or `powershell').")

(defun lzy/org-agent--remote-platform (host)
  "Return HOST's login-shell platform: `posix' or `powershell'.
A POSIX shell expands $0 to its name; PowerShell expands the unset
variable to nothing.  The answer is cached per host for this Emacs."
  (or (gethash host lzy/org-agent--remote-platforms)
      (let* ((output (lzy/org-agent--remote-call host "echo LZYPOSIX$0"))
             (line (car (last (split-string output "\n" t "[ \t]+"))))
             (platform
              (cond
               ((equal line "LZYPOSIX") 'powershell)
               ((equal line "LZYPOSIX$0")
                (user-error "AGENT_HOST %s uses cmd.exe; set its SSH DefaultShell to PowerShell"
                            host))
               ((and line (string-prefix-p "LZYPOSIX" line)) 'posix)
               (t (user-error "Cannot identify the login shell on %s: %s"
                              host output)))))
        (puthash host platform lzy/org-agent--remote-platforms))))

(defconst lzy/org-agent--ps-decoder
  "$s=($input | Out-String).Trim(); $t=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)); & ([scriptblock]::Create($t))"
  "PowerShell command that runs a base64 UTF-8 script read from stdin.
Stdin avoids Windows command-line length limits and quoting rules.")

(defun lzy/org-agent--ps-literal (string)
  "Return a PowerShell expression evaluating to STRING.
The text is base64-encoded, so it needs no PowerShell quoting."
  (format "(D '%s')"
          (base64-encode-string (encode-coding-string string 'utf-8) t)))

(defconst lzy/org-agent--ps-prelude
  (concat
   "function Fail($m) { [Console]::Error.WriteLine($m); exit 1 }\n"
   "function D($s) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) }\n"
   "$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + "
   "[Environment]::GetEnvironmentVariable('Path', 'User')\n"
   "$mux = Get-Command psmux -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1\n"
   "if (-not $mux) { Fail 'psmux is not installed on the remote host' }\n"
   "$mux = $mux.Source\n")
  "Common PowerShell setup for psmux-backed remote agents.")

(defun lzy/org-agent--remote-run (host platform script)
  "Run SCRIPT for PLATFORM on SSH HOST and return its output."
  (if (eq platform 'powershell)
      (lzy/org-agent--remote-call
       host lzy/org-agent--ps-decoder
       (base64-encode-string
        (encode-coding-string (concat lzy/org-agent--ps-prelude script) 'utf-8)
        t))
    (lzy/org-agent--remote-call host script)))

(defun lzy/org-agent--remote-command (plist)
  "Return the remote Copilot argv for PLIST, executable first."
  (let ((args (lzy/org-agent--build-cli-args
               (cdr (assq 'copilot lzy/org-agent-types)) plist)))
    (cons (lzy/org-agent--remote-binary plist) (cdr args))))

(defun lzy/org-agent--posix-check-script (plist start)
  "Return the POSIX tmux script that checks or STARTs PLIST's session."
  (let* ((id (lzy/org-agent--remote-session-name plist))
         (name (shell-quote-argument (concat "=" id)))
         (session (shell-quote-argument id))
         (binary (shell-quote-argument (lzy/org-agent--remote-binary plist)))
         (dir (shell-quote-argument (plist-get plist :cwd)))
         (command (mapconcat #'shell-quote-argument
                             (lzy/org-agent--remote-command plist) " ")))
    (format
     (concat "set -eu\n"
             "command -v tmux >/dev/null || { echo 'tmux is not installed on the remote host' >&2; exit 1; }\n"
             "if tmux has-session -t %s 2>/dev/null; then echo LZY-EXISTS; exit 0; fi\n"
             "test -d %s || { printf 'No such remote directory: %%s\\n' %s >&2; exit 1; }\n"
             "command -v %s >/dev/null || { printf 'Remote agent executable not found: %%s\\n' %s >&2; exit 1; }\n"
             "%s")
     name dir dir binary binary
     (if start
         (format
          (concat "tmux new-session -d -s %s -c %s %s\n"
                  "tmux has-session -t %s || { echo 'Remote agent exited during startup' >&2; exit 1; }\n"
                  "echo LZY-CREATED")
          session dir (shell-quote-argument command) name)
       "echo LZY-READY"))))

(defun lzy/org-agent--ps-check-script (plist start)
  "Return the PowerShell psmux script that checks or STARTs PLIST's session.
Sessions live in psmux's `shared' server, which must run outside SSH so
the agent survives disconnects.  The server is started via WMI if absent."
  (let* ((argv (lzy/org-agent--remote-command plist))
         (launcher
          (concat
           "function D($s) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) }\n"
           "Remove-Item -LiteralPath $PSCommandPath -ErrorAction SilentlyContinue\n"
           "foreach ($v in [Environment]::GetEnvironmentVariables('User').GetEnumerator()) {\n"
           "  if ($v.Key -ne 'Path') { Set-Item -Path ('env:' + $v.Key) -Value $v.Value } }\n"
           "$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + "
           "[Environment]::GetEnvironmentVariable('Path', 'User')\n"
           "Set-Location -LiteralPath " (lzy/org-agent--ps-literal (plist-get plist :cwd)) "\n"
           "$a = @(" (mapconcat #'lzy/org-agent--ps-literal (cdr argv) ", ") ")\n"
           "& " (lzy/org-agent--ps-literal (car argv)) " @a\n")))
    (concat
     "$name = " (lzy/org-agent--ps-literal
                 (lzy/org-agent--remote-session-name plist)) "\n"
     "& $mux -L shared has-session -t \"=$name\" 2>$null\n"
     "if ($LASTEXITCODE -eq 0) { 'LZY-EXISTS'; exit 0 }\n"
     "$cwd = " (lzy/org-agent--ps-literal (plist-get plist :cwd)) "\n"
     "if (-not (Test-Path -LiteralPath $cwd -PathType Container)) { Fail \"No such remote directory: $cwd\" }\n"
     "$bin = " (lzy/org-agent--ps-literal (car argv)) "\n"
     "if (-not (Get-Command $bin -CommandType Application -ErrorAction SilentlyContinue)) { Fail \"Remote agent executable not found: $bin\" }\n"
     "if (-not (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue)) { Fail 'PowerShell 7 (pwsh.exe) is required on the remote host' }\n"
     (if (not start)
         "'LZY-READY'\n"
       (concat
        "& $mux -L shared ls *> $null\n"
        "if ($LASTEXITCODE -ne 0) {\n"
        "  Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = \"`\"$mux`\" -L shared new-session -s __init__ -d\" } | Out-Null\n"
        "  for ($i = 0; $i -lt 20; $i++) { Start-Sleep -Milliseconds 500; & $mux -L shared ls *> $null; if ($LASTEXITCODE -eq 0) { break } }\n"
        "  if ($LASTEXITCODE -ne 0) { Fail 'Could not start the shared psmux server' }\n"
        "}\n"
        "$dir = Join-Path $env:LOCALAPPDATA 'lzy-org-agent'\n"
        "New-Item -ItemType Directory -Force -Path $dir | Out-Null\n"
        "$launcher = Join-Path $dir ($name + '.ps1')\n"
        "[IO.File]::WriteAllText($launcher, (D '"
        (base64-encode-string (encode-coding-string launcher 'utf-8) t)
        "'), (New-Object Text.UTF8Encoding $true))\n"
        "$inner = \"& '\" + $launcher.Replace(\"'\", \"''\") + \"'\"\n"
        "$enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))\n"
        "& $mux -L shared new-session -d -s $name pwsh.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc\n"
        "Start-Sleep -Milliseconds 500\n"
        "& $mux -L shared has-session -t \"=$name\" 2>$null\n"
        "if ($LASTEXITCODE -ne 0) { Fail 'Remote agent exited during startup' }\n"
        "'LZY-CREATED'\n")))))

(defun lzy/org-agent--remote-check (plist &optional start)
  "Check PLIST's remote session, creating it when START is non-nil.
POSIX hosts use tmux; PowerShell hosts use psmux.  Return non-nil when
a session was already running.  The caller must only mark an item
initialized after creation succeeds."
  (unless (eq (plist-get plist :type) 'copilot)
    (user-error "AGENT_HOST currently supports Copilot only (not %s)"
                (plist-get plist :type)))
  (unless (plist-get plist :cwd)
    (user-error "Remote agent requires AGENT_CWD"))
  (let* ((host (plist-get plist :host))
         (platform (lzy/org-agent--remote-platform host))
         (output (lzy/org-agent--remote-run
                  host platform
                  (if (eq platform 'powershell)
                      (lzy/org-agent--ps-check-script plist start)
                    (lzy/org-agent--posix-check-script plist start)))))
    (cond
     ((string-match-p "\\bLZY-EXISTS\\'" output) t)
     ((string-match-p (if start "\\bLZY-CREATED\\'" "\\bLZY-READY\\'")
                      output)
      nil)
     (t (user-error "Unexpected response from remote agent on %s: %s"
                    host output)))))

(defun lzy/org-agent--remote-stop (plist)
  "Gracefully stop PLIST's remote agent, then end its multiplexer session.
Return non-nil when the remote session existed."
  (unless (eq (plist-get plist :type) 'copilot)
    (user-error "AGENT_HOST currently supports Copilot only (not %s)"
                (plist-get plist :type)))
  (let* ((host (plist-get plist :host))
         (id (lzy/org-agent--remote-session-name plist))
         (platform (lzy/org-agent--remote-platform host))
         (output
          (lzy/org-agent--remote-run
           host platform
           (if (eq platform 'powershell)
               (concat
                "$name = " (lzy/org-agent--ps-literal id) "\n"
                "& $mux -L shared has-session -t \"=$name\" 2>$null\n"
                "if ($LASTEXITCODE -eq 0) {\n"
                "  & $mux -L shared send-keys -t ($name + ':0.0') '/exit' Enter\n"
                "  Start-Sleep -Seconds 2\n"
                "  & $mux -L shared has-session -t \"=$name\" 2>$null\n"
                "  if ($LASTEXITCODE -eq 0) { & $mux -L shared kill-session -t \"=$name\" }\n"
                "  'LZY-STOPPED'\n"
                "} else { 'LZY-ABSENT' }\n")
             (let ((name (shell-quote-argument (concat "=" id)))
                   (pane (shell-quote-argument (concat id ":0.0"))))
               (format (concat "set -eu\n"
                               "command -v tmux >/dev/null || { echo 'tmux is not installed on the remote host' >&2; exit 1; }\n"
                               "if tmux has-session -t %s 2>/dev/null; then\n"
                               "  tmux send-keys -t %s /exit C-m\n"
                               "  sleep 2\n"
                               "  if tmux has-session -t %s 2>/dev/null; then tmux kill-session -t %s; fi\n"
                               "  echo LZY-STOPPED\n"
                               "else echo LZY-ABSENT; fi")
                       name pane name name))))))
    (cond
     ((string-match-p "\\bLZY-STOPPED\\'" output) t)
     ((string-match-p "\\bLZY-ABSENT\\'" output) nil)
     (t (user-error "Unexpected stop response from %s: %s" host output)))))

(defun lzy/org-agent--remote-attach-command (plist)
  "Return the remote command that attaches a terminal to PLIST's session."
  (let ((name (concat "=" (lzy/org-agent--remote-session-name plist))))
    (if (eq (lzy/org-agent--remote-platform (plist-get plist :host))
            'powershell)
        (format "psmux -L shared attach-session -t '%s'" name)
      (format "TERM=xterm-256color tmux attach-session -d -t %s"
              (shell-quote-argument name)))))

;; ---------------------------------------------------------------------------
;; Herdr Core (hc) backend for local sessions
;;
;; A local agent runs in an hc terminal named by the item's AGENT_HC_NAME
;; property, and its EAT buffer runs `hc attach'.  Closing the buffer only
;; detaches, so the session survives Emacs restarts; opening the item again
;; reattaches while the terminal is live and starts (or resumes) the CLI in
;; a new terminal otherwise.

(defcustom lzy/org-agent-local-backend 'hc
  "How local agent sessions run (items without AGENT_HOST, other than AHP).
`hc': the CLI runs in a Herdr Core terminal and the EAT buffer attaches
to it with `hc attach'; closing the buffer detaches, and reopening the
item reattaches while the terminal is live.
`direct': the EAT buffer runs the CLI itself, so closing it ends the
session.  Falls back to `direct' when `lzy/org-agent-hc-program' is not
executable."
  :type '(choice (const :tag "Herdr Core terminal + hc attach" hc)
                 (const :tag "CLI runs in the EAT buffer" direct))
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-hc-program
  (or (executable-find "hc") (expand-file-name "~/.local/bin/hc"))
  "Path of the Herdr Core CLI used by the `hc' local backend."
  :type 'file
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-hc-attach-history 1000
  "Scrollback lines `hc attach' replays into a newly opened agent buffer."
  :type 'integer
  :group 'lzy/org-agent)

(defvar-local lzy/org-agent--hc-name nil
  "Name of the hc terminal this agent buffer is attached to, or nil.")

(defvar lzy/org-agent--hc-reported (make-hash-table :test #'equal)
  "AGENT_SESSION_IDs whose AGNT/INPT state comes from hc status events.")

(defun lzy/org-agent--hc-local-p (plist)
  "Non-nil if PLIST's session uses the hc backend."
  (and (eq lzy/org-agent-local-backend 'hc)
       (not (plist-get plist :host))
       (not (plist-get (cdr (assq (plist-get plist :type)
                                  lzy/org-agent-types))
                       :ahp))
       (file-executable-p lzy/org-agent-hc-program)))

(defun lzy/org-agent--hc-call (subcommand &rest args)
  "Run `hc SUBCOMMAND --json ARGS' and return its JSON output as an alist.
Return nil when the output is not JSON.  An hc error comes back as an
alist with an `error' key."
  (with-temp-buffer
    (apply #'call-process lzy/org-agent-hc-program nil '(t nil) nil
           subcommand "--json" args)
    (goto-char (point-min))
    (condition-case nil
        (json-parse-buffer :object-type 'alist :null-object nil)
      (error nil))))

(defun lzy/org-agent--hc-stored-name (plist)
  "Return the AGENT_HC_NAME recorded for PLIST's item, or nil."
  (when-let* ((marker (plist-get plist :marker)))
    (org-entry-get marker "AGENT_HC_NAME")))

(defun lzy/org-agent--hc-name (plist)
  "Return the hc terminal name for PLIST's item, recording a new one if needed.
Names must be 1-32 of a-z 0-9 - _ . and unique among live terminals."
  (or (lzy/org-agent--hc-stored-name plist)
      (let ((name (concat "org-"
                          (substring (md5 (or (plist-get plist :session-id)
                                              (format "%s:%s" (float-time)
                                                      (random))))
                                     0 12)))
            (marker (plist-get plist :marker)))
        (org-with-point-at marker
          (org-entry-put (point) "AGENT_HC_NAME" name)
          (when (buffer-file-name)
            (let ((save-silently t)) (save-buffer))))
        name)))

(defun lzy/org-agent--hc-live-p (name)
  "Non-nil if hc terminal NAME exists and its program is still running."
  (and name
       (equal (alist-get 'state (lzy/org-agent--hc-call "get" name))
              "live")))

(defun lzy/org-agent--hc-start (plist name command cwd)
  "Start COMMAND (a shell line) for PLIST in a new hc terminal NAME at CWD.
The terminal runs `env' with Emacs' PATH and the agent's session
variables (`hc run' has no --env), so the CLI sees the same environment
as a direct launch."
  ;; A finished terminal keeps its name until removed.
  (lzy/org-agent--hc-call "rm" name)
  (let* ((sid (plist-get plist :session-id))
         (marker (plist-get plist :marker))
         (org-file (and (markerp marker)
                        (buffer-live-p (marker-buffer marker))
                        (buffer-file-name (marker-buffer marker))))
         (env (delq nil (list (concat "PATH=" (getenv "PATH"))
                              (and sid (concat "AGENT_SESSION_ID=" sid))
                              (and org-file
                                   (concat "AGENT_ORG_FILE=" org-file)))))
         (result (apply #'lzy/org-agent--hc-call "run"
                        "--bg" "--no-parent" "--no-notify"
                        "--name" name "--cwd" (expand-file-name cwd)
                        (append
                         (and sid (list "--label"
                                        (concat "org_session=" sid)))
                         (list "--" "/usr/bin/env")
                         env
                         (list "/bin/sh" "-c" command)))))
    (unless (alist-get 'address result)
      (user-error "hc run failed: %s"
                  (or (alist-get 'message (alist-get 'error result))
                      "no output")))))

(defun lzy/org-agent--hc-attach (buf buffer-name name)
  "Run `hc attach NAME' in eat buffer BUF named BUFFER-NAME."
  (eat-exec buf buffer-name lzy/org-agent-hc-program nil
            (list "attach" "--history"
                  (number-to-string lzy/org-agent-hc-attach-history)
                  name))
  (setq-local lzy/org-agent--hc-name name)
  (when-let* ((proc (get-buffer-process buf)))
    ;; Killing the buffer only detaches; the session keeps running.
    (set-process-query-on-exit-flag proc nil)))

(defun lzy/org-agent--hc-stop (name)
  "End hc terminal NAME if it is still live, then remove it."
  (when (lzy/org-agent--hc-live-p name)
    (lzy/org-agent--hc-call "kill" name))
  (lzy/org-agent--hc-call "rm" name))

(defun lzy/org-agent--launch (plist)
  "Launch an agent CLI in a fresh `eat' buffer based on PLIST.
PLIST is the resolved item plist from `lzy/org-agent--at-point'.
Returns the new buffer.

For local agents, the caller validates BINARY and CWD.  For remote
Copilot, a checked tmux or psmux session owns the CLI and EAT runs only
SSH.
The buffer is displayed before `eat-exec' so eat can read its window
dimensions for the initial grid."
  (require 'eat)
  (let* ((type (plist-get plist :type))
         (entry (cdr (assq type lzy/org-agent-types))))
    (unless entry (user-error "Unknown AGENT_TYPE: %S" type))
    (when-let* ((ensurer (and (not (plist-get plist :host))
                             (plist-get entry :ensure-hooks))))
      (when (fboundp ensurer) (funcall ensurer)))
    (when (and (plist-get entry :ahp)
               (not (and (plist-get plist :session-id)
                         (plist-get plist :initialized))))
      (setq plist (plist-put plist :log-dir
                             (make-temp-file "lzy-org-agent-ahp-" t))))
    (when (and (plist-get entry :ahp) (not (plist-get plist :ahp-env)))
      (setq plist (plist-put plist :ahp-env
                             (lzy/org-agent--ahp-env
                              (plist-get plist :ahp-host)))))
    (let* ((cwd (or (plist-get plist :cwd) default-directory))
           (hc-attach-only (and (lzy/org-agent--hc-local-p plist)
                                (lzy/org-agent--hc-live-p
                                 (lzy/org-agent--hc-stored-name plist))))
           (binary (lzy/org-agent--resolve-binary plist))
           (cli-args (lzy/org-agent--build-cli-args entry plist))
           (full-cmd (mapconcat #'shell-quote-argument
                                (cons binary cli-args) " "))
           (buffer-name (plist-get plist :buffer-name))
           (buf (get-buffer-create buffer-name)))
      (when (plist-get plist :host)
        (lzy/org-agent--remote-check plist t))
      (with-current-buffer buf
        (unless (eq major-mode 'eat-mode)
          (eat-mode))
        ;; eat-exec reads dimensions from the buffer's window.  The
        ;; caller (`lzy/org-agent-open') is expected to have already
        ;; placed BUF in its intended window; only fall back to
        ;; `display-buffer' if for some reason that wasn't done, so
        ;; we don't fight the user's `display-buffer-alist'.  A
        ;; :background launch stays undisplayed; eat resizes the
        ;; terminal when the buffer is first shown.
        (unless (or (plist-get plist :background)
                    (get-buffer-window buf t))
          (display-buffer buf))
        (let* ((default-directory
                 ;; An AHP session runs in the host's directory; the
                 ;; local client starts in a folder Copilot already
                 ;; trusts so it does not stop at a trust prompt.
                 (if (or (plist-get plist :host) (plist-get entry :ahp))
                     user-emacs-directory
                   (file-name-as-directory cwd)))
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
            (if-let* ((host (plist-get plist :host)))
                (progn
                  (eat-exec
                   buf buffer-name (or (executable-find "ssh")
                                       (user-error "ssh is not on PATH"))
                   nil (list "-tt" "--" host
                             (lzy/org-agent--remote-attach-command plist)))
                  (setq-local lzy/org-agent--connected-session
                              (cons host (plist-get plist :session-id)))
                  (setq-local eat-line-input-send-function
                              #'lzy/org-agent--line-send)
                  (when-let* ((proc (get-buffer-process buf)))
                    (set-process-query-on-exit-flag proc nil)))
              (cond
               ((lzy/org-agent--hc-local-p plist)
                (let ((name (lzy/org-agent--hc-name plist)))
                  (unless hc-attach-only
                    (lzy/org-agent--hc-start plist name full-cmd cwd))
                  (lzy/org-agent--hc-attach buf buffer-name name)))
               (t
                (eat-exec buf buffer-name "/usr/bin/env" nil
                          (list "sh" "-c" full-cmd))
                (when (plist-get entry :ahp)
                  (lzy/org-agent--ahp-watch-exit (get-buffer-process buf)
                                                 plist)))))))
        (unless (plist-get plist :initialized)
          (lzy/org-agent--mark-initialized (plist-get plist :marker)))
        (unless hc-attach-only
          (when-let ((post (plist-get entry :post-launch)))
            (when (fboundp post) (funcall post plist)))))
      buf)))

(defun lzy/org-agent--promote-heading ()
  "Promote the heading at point into an :AGENT: item.
No-op if the heading already carries the `:AGENT:' tag directly.
Otherwise: resolve AGENT_TYPE/AGENT_CWD from heading or inherited
properties, prompt only for what's missing, write them to the
heading, pre-fill AGENT_SESSION_ID when the registry type supports it,
add the :AGENT: tag, and flip TODO state to AGNT.

Errors if point is not on a heading."
  (unless (org-at-heading-p)
    (user-error "Not on a heading"))
  (unless (member "AGENT" (org-get-tags nil t))
    (let* ((existing-type (org-entry-get (point) "AGENT_TYPE" t))
           (existing-cwd  (org-entry-get (point) "AGENT_CWD" t))
           (existing-ahp-host (org-entry-get (point) "AGENT_AHP_HOST" t))
           (host (org-entry-get (point) "AGENT_HOST" t))
           (props (cond
                   ((and (equal existing-type "copilot-ahp") existing-ahp-host)
                    (list :type existing-type :ahp-host existing-ahp-host))
                   ((and existing-type existing-cwd)
                    (list :type existing-type
                          :cwd (if host
                                   (lzy/org-agent--remote-cwd host existing-cwd)
                                 (directory-file-name
                                  (expand-file-name existing-cwd)))))
                   (t (lzy/org-agent--prompt-for-properties
                       existing-type existing-cwd host))))
           (type (plist-get props :type))
           (cwd  (plist-get props :cwd))
           (ahp-host (plist-get props :ahp-host)))
      (org-entry-put (point) "AGENT_TYPE" type)
      (when cwd
        (org-entry-put (point) "AGENT_CWD" cwd))
      (when ahp-host
        (org-entry-put (point) "AGENT_AHP_HOST" ahp-host))
      (when host
        (org-entry-put (point) "AGENT_HOST" host))
      (when (and (plist-get (cdr (assq (intern type) lzy/org-agent-types))
                            :pre-fill-id)
                 (not (org-entry-get (point) "AGENT_SESSION_ID")))
        (org-entry-put (point) "AGENT_SESSION_ID"
                       (lzy/org-agent--capture-uuid)))
      (org-toggle-tag "AGENT" 'on)
      (let ((org-after-todo-state-change-hook nil)
            (org-log-done nil))
        (org-todo "AGNT")))))

;; ---------------------------------------------------------------------------
;; Automatic clocking for agent items
;;
;; Opening an agent or cycling to its buffer clocks in on its :AGENT:
;; heading.  Such "auto" clocks are remembered so they can be clocked out
;; when Emacs loses focus; clocks started by hand are never touched.

(defvar lzy/org-agent--auto-clock-marker nil
  "Marker of the :AGENT: heading last clocked in automatically, or nil.")

(defun lzy/org-agent--heading-pos (marker)
  (org-with-point-at marker (org-back-to-heading t) (point)))

(defun lzy/org-agent--clocking-at-p (marker)
  "Non-nil if the running clock is on the heading at MARKER."
  (and (org-clocking-p)
       (markerp org-clock-marker)
       (marker-buffer org-clock-marker)
       (markerp marker)
       (eq (marker-buffer org-clock-marker) (marker-buffer marker))
       (= (lzy/org-agent--heading-pos org-clock-marker)
          (lzy/org-agent--heading-pos marker))))

(defun lzy/org-agent--auto-clock-in (marker)
  "Clock in on the :AGENT: heading at MARKER, keeping its TODO state.
The running clock (if any) is clocked out by `org-clock-in'.  Skipped
when MARKER is already the running clock, since some Org versions
prompt on \"clock in again\".  Errors are reported, not signalled."
  (condition-case err
      (when (and (markerp marker) (marker-buffer marker))
        (unless (lzy/org-agent--clocking-at-p marker)
          (let ((org-clock-in-switch-to-state nil)
                (org-clock-out-switch-to-state nil))
            (org-with-point-at marker (org-clock-in))))
        (setq lzy/org-agent--auto-clock-marker (copy-marker marker)))
    (error (message "lzy-org-agent: clock-in failed: %s"
                    (error-message-string err)))))

(defun lzy/org-agent--clock-out-agent ()
  "Clock out if the running clock is on an :AGENT: heading."
  (when (and (org-clocking-p) (markerp org-clock-marker)
             (marker-buffer org-clock-marker)
             (ignore-errors
               (org-with-point-at org-clock-marker
                 (member "AGENT" (org-get-tags nil t)))))
    (condition-case err
        (let ((org-clock-out-switch-to-state nil))
          (org-clock-out))
      (error (message "lzy-org-agent: clock-out failed: %s"
                      (error-message-string err))))))

(defun lzy/org-agent--clock-for-buffer (buffer)
  "Move the clock to the :AGENT: item of agent BUFFER.
Clocks in on its heading, or clocks out of a running agent clock when
BUFFER has no item."
  (let ((marker (ignore-errors (lzy/org-agent--marker-for-buffer buffer))))
    (if marker
        (lzy/org-agent--auto-clock-in marker)
      (lzy/org-agent--clock-out-agent))))

(defun lzy/org-agent--clock-out-on-focus-loss ()
  "Clock out an auto clock-in when no Emacs frame has focus.
Installed on `after-focus-change-function'."
  (when (and lzy/org-agent--auto-clock-marker
             (not (seq-some #'frame-focus-state (frame-list))))
    (when (lzy/org-agent--clocking-at-p lzy/org-agent--auto-clock-marker)
      (condition-case err
          (let ((org-clock-out-switch-to-state nil))
            (org-clock-out))
        (error (message "lzy-org-agent: clock-out failed: %s"
                        (error-message-string err)))))
    (setq lzy/org-agent--auto-clock-marker nil)))

(add-function :after after-focus-change-function
              #'lzy/org-agent--clock-out-on-focus-loss)

(defun lzy/org-agent--open-at-heading (&optional background)
  "Open or relaunch the agent for the :AGENT: item at point.
- If the agent buffer exists and its process is alive, pop to it in an
  MRU non-sidebar window.
- If the buffer exists but the process is dead, rename it to
  `*…:dead-HHMMSS*' (preserving its scrollback for inspection) and
  fall through to relaunch.
- Otherwise, launch a fresh session.

With BACKGROUND, start the session without displaying or selecting its
buffer and without clocking in; a fresh session sends the heading's
text as the initial prompt without the preview/edit step, and an
already-running session is left alone.

If the heading at point is not yet an :AGENT: item, it is promoted
first via `lzy/org-agent--promote-heading' (gathers properties from
inheritance, prompts only for what's missing, adds the :AGENT: tag,
flips TODO state to AGNT).

If AGENT_CWD is unset, local agents use `default-directory'; remote
agents require an explicit host-native directory."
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
         (target-window (lzy/org-agent--mru-window))
         (hc-live (and (not alive)
                       (lzy/org-agent--hc-local-p plist)
                       (lzy/org-agent--hc-live-p
                        (lzy/org-agent--hc-stored-name plist)))))
    (when (plist-get plist :host)
      (unless (eq (plist-get plist :type) 'copilot)
        (user-error "AGENT_HOST currently supports Copilot only (not %s)"
                    (plist-get plist :type)))
      (unless (plist-get plist :cwd)
        (let ((cwd (lzy/org-agent--read-remote-cwd (plist-get plist :host))))
          (org-entry-put (point) "AGENT_CWD" cwd)
          (when (buffer-file-name)
            (let ((save-silently t)) (save-buffer)))
          (setq plist (plist-put plist :cwd cwd))))
      (unless (plist-get plist :session-id)
        (let ((id (lzy/org-agent--capture-uuid)))
          (org-entry-put (point) "AGENT_SESSION_ID" id)
          (when (buffer-file-name)
            (let ((save-silently t)) (save-buffer)))
          (setq plist (plist-put plist :session-id id)))))
    (when (and (plist-get (cdr (assq (plist-get plist :type)
                                     lzy/org-agent-types))
                          :ahp)
               (not (plist-get plist :ahp-host)))
      (let ((host (lzy/org-agent--read-ahp-host)))
        (org-entry-put (point) "AGENT_AHP_HOST" host)
        (when (buffer-file-name)
          (let ((save-silently t)) (save-buffer)))
        (setq plist (plist-put plist :ahp-host host))))
    (when (and existing
               (get-buffer-process existing)
               (process-live-p (get-buffer-process existing))
               (or (plist-get plist :host)
                   (with-current-buffer existing
                     lzy/org-agent--connected-session))
               (not (equal (with-current-buffer existing
                             lzy/org-agent--connected-session)
                           (cons (plist-get plist :host)
                                 (plist-get plist :session-id)))))
      (user-error "Agent buffer is connected to another host or session; detach it before reopening"))
    (when (and (plist-get plist :host)
               (not (plist-get plist :initialized))
               (lzy/org-agent--remote-check plist))
      (lzy/org-agent--mark-initialized (plist-get plist :marker))
      (setq plist (plist-put plist :initialized t)))
    ;; Pick the destination window: prefer the MRU non-sidebar window
    ;; if it exists; reuse the selected window when it isn't the
    ;; sidebar or otherwise dedicated; otherwise split the sidebar to
    ;; create a fresh window on the right (mirrors `org-agenda-goto'
    ;; when the agenda buffer is the only visible window).  We force
    ;; the buffer into this chosen window via `set-window-buffer'
    ;; instead of relying on `display-buffer', which would consult
    ;; `display-buffer-alist' and may pick a different window or split
    ;; one.
    (let ((dest (unless background
                  (or target-window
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
                      (split-window sidebar sw 'right))))))
      (cond
       ((and alive background))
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
        ;; A live hc terminal means the session is still running: only
        ;; reattach, without checks or an initial prompt.
        (unless (or (plist-get plist :host) hc-live)
          (let ((cwd (plist-get plist :cwd))
                (binary (lzy/org-agent--resolve-binary plist)))
            (when (and cwd (not (file-directory-p cwd)))
              (user-error "AGENT_CWD does not exist: %s" cwd))
            (when (and binary (not (executable-find binary)))
              (user-error "Agent binary %S not on PATH (set AGENT_CMD on the heading or install the %s CLI)"
                          binary (plist-get plist :type)))))
        ;; Fresh launches: preview/edit the initial prompt before any
        ;; window setup, so aborting (C-c C-k) leaves no orphan buffer.
        ;; `recursive-edit' inside --read-initial-prompt blocks here.
        ;; An abort signals quit and unwinds the whole command.
        (unless (or (plist-get plist :initialized) hc-live)
          (let* ((default (lzy/org-agent--initial-prompt-default plist))
                 (prompt (if background
                             default
                           (lzy/org-agent--read-initial-prompt default))))
            (lzy/org-agent--save-initial-prompt plist prompt)
            (setq plist (plist-put plist :initial-prompt prompt))))
        ;; Pre-display the (about-to-be-created) buffer in DEST so
        ;; `--launch's display-buffer fallback doesn't fire and pick
        ;; a different window via `display-buffer-alist'.
        (let ((buf (get-buffer-create buffer-name)))
          (when dest
            (set-window-buffer dest buf)
            (select-window dest)))
        (lzy/org-agent--launch (if background
                                   (plist-put plist :background t)
                                 plist))
        (when (window-live-p dest)
          (select-window dest)))))
    ;; Clock in on the :AGENT: heading without changing its TODO state.
    ;; Done after launch/pop so any user-visible failure surfaces first,
    ;; but clock-in itself must not break agent open.
    (unless background
      (lzy/org-agent--auto-clock-in (plist-get plist :marker)))))

;;;###autoload
(defun lzy/org-agent-open ()
  "Open or relaunch the coding agent for the item at point.
In an Org agenda buffer, follow the line's source marker first. Otherwise,
point must be on an Org heading. Promotion and launch behavior is implemented
by `lzy/org-agent--open-at-heading'."
  (interactive)
  (if (derived-mode-p 'org-agenda-mode)
      (let ((marker (or (org-get-at-bol 'org-marker)
                        (org-get-at-bol 'org-hd-marker))))
        (unless marker (user-error "No agenda item at point"))
        (org-with-point-at marker
          (lzy/org-agent--open-at-heading)))
    (lzy/org-agent--open-at-heading)))

(defun lzy/org-agent--kill-session (plist)
  "Shut down the agent session described by PLIST.
For local agents, sends `/exit' + RET to EAT, force-kills the buffer
after two seconds and deletes its local state file.  A session on the
hc backend gets `/exit' through `hc send' when no buffer is attached,
and its hc terminal is ended and removed after two seconds.  For remote
Copilot, sends `/exit' to the tmux pane, terminates any remaining
remote session after two seconds, and closes the SSH buffer.

Codex does not support `/exit' as a slash command; for codex sessions
the string is harmless (echoed as a prompt at worst) and the force-kill
still cleans up.

Returns non-nil if a buffer or remote session was killed, or a local
state file was deleted.

The watcher's filter ignores `deleted' events, so removing the state
file does not retrigger `--apply-state'."
  (let* ((buffer-name (plist-get plist :buffer-name))
         (session-id (plist-get plist :session-id))
         (buf (get-buffer buffer-name))
         (hc-name (and (lzy/org-agent--hc-local-p plist)
                       (lzy/org-agent--hc-stored-name plist)))
         (hc-live (lzy/org-agent--hc-live-p hc-name))
         (did-something nil))
    (when (plist-get plist :host)
      (setq did-something (lzy/org-agent--remote-stop plist)))
    ;; An hc session may be running with no buffer attached.
    (when hc-live
      (setq did-something t)
      (unless (and (buffer-live-p buf) (get-buffer-process buf))
        (lzy/org-agent--hc-call "send" hc-name "/exit"))
      (run-at-time 2 nil #'lzy/org-agent--hc-stop hc-name))
    (when (buffer-live-p buf)
      (setq did-something t)
      (if (plist-get plist :host)
          (with-current-buffer buf
            (let ((kill-buffer-query-functions nil))
              (kill-buffer buf)))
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
               (kill-buffer buf)))))))
    ;; Known limitation: if :type is 'codex and :session-id is nil
    ;; (kill happened during the post-launch UUID-capture window), a
    ;; pending capture sentinel may still write a session-id for a
    ;; now-dead session. Recovery: lzy/org-agent-relink-codex.
    ;; State file deletion is independent of buffer state — even if the
    ;; terminal crashed and the buffer is already gone, the state file
    ;; may remain.
    (when (and session-id (not (plist-get plist :host)))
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
`lzy/org-agent-open' uses the agent's existing session ID to resume.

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
;; A capture template that prompts for agent type + cwd and inserts an
;; :AGENT: heading with the right properties. Registry types with
;; `:pre-fill-id' get a fresh AGENT_SESSION_ID. Codex leaves it absent;
;; `lzy/org-agent--capture-codex-session-id' fills it in after codex has
;; chosen its own id (invoked via the registry's `:post-launch' slot).

(defun lzy/org-agent--capture-uuid ()
  "Return a fresh UUID for agent types that pre-fill session IDs."
  (require 'org-id)
  (org-id-uuid))

(defun lzy/org-agent--ahp-host-candidates ()
  "Return devbox SSH aliases from `lzy/org-agent-ahp-port-mapping-file'."
  (let ((file (expand-file-name lzy/org-agent-ahp-port-mapping-file)))
    (when (file-readable-p file)
      (sort (mapcar (lambda (entry) (format "devbox-%s" (car entry)))
                    (json-read-file file))
            #'string<))))

(defun lzy/org-agent--ahp-last-host ()
  "Return the host picked last time, or \"local\"."
  (let ((file lzy/org-agent-ahp-last-host-file))
    (or (and (file-readable-p file)
             (let ((host (string-trim
                          (with-temp-buffer
                            (insert-file-contents file)
                            (buffer-string)))))
               (and (not (string-empty-p host)) host)))
        "local")))

(defun lzy/org-agent--read-ahp-host (&optional allow-local)
  "Read a Copilot host: an SSH alias, or \"local\" when ALLOW-LOCAL.
Offers the devboxes from `lzy/org-agent-ahp-port-mapping-file' and
defaults to the previous answer, which is saved for next time."
  (let* ((last (lzy/org-agent--ahp-last-host))
         (choices (append (and allow-local '("local"))
                          (lzy/org-agent--ahp-host-candidates)))
         (default (if (or allow-local (not (equal last "local")))
                      last
                    (car choices)))
         (host (string-trim
                (completing-read (format-prompt "Run on" default)
                                 choices nil nil nil nil default))))
    (when (string-empty-p host)
      (user-error "No host chosen"))
    (when (and (equal host "local") (not allow-local))
      (user-error "copilot-ahp items need an AHP host, not local"))
    (make-directory (file-name-directory lzy/org-agent-ahp-last-host-file) t)
    (with-temp-file lzy/org-agent-ahp-last-host-file
      (insert host "\n"))
    host))

(defun lzy/org-agent--prompt-for-properties (&optional type-default cwd-default host)
  "Prompt for AGENT_TYPE and AGENT_CWD; return plist (:type :cwd :ahp-host).
TYPE-DEFAULT seeds the completing-read default when it names a registry type.
CWD-DEFAULT seeds the directory prompt; falls back to `default-directory'.
When HOST is non-nil, read a directory on that host and store its
host-native path; see `lzy/org-agent--read-remote-cwd'.

Without HOST, a Copilot type also asks where to run: \"local\" keeps a
local `copilot' item; a devbox makes a `copilot-ahp' item on that AHP
host, whose session runs in the host's directory, so no directory is
read and :cwd is nil."
  (let* ((type-names (mapcar (lambda (entry) (symbol-name (car entry)))
                             lzy/org-agent-types))
         (configured-default (symbol-name lzy/org-agent-default-type))
         (td (cond
              ((member type-default type-names) type-default)
              ((member configured-default type-names) configured-default)
              (t (car type-names))))
         (type (completing-read "Agent type: "
                                type-names nil t td))
         (ahp-host (and (not host)
                        (member type '("copilot" "copilot-ahp"))
                        (let ((picked (lzy/org-agent--read-ahp-host t)))
                          (unless (equal picked "local") picked))))
         (type (cond (ahp-host "copilot-ahp")
                     ((equal type "copilot-ahp") "copilot")
                     (t type)))
         (cwd (cond
               (ahp-host nil)
               (host (lzy/org-agent--read-remote-cwd host cwd-default))
               (t (directory-file-name
                   (expand-file-name
                    (read-directory-name
                     "Working directory: "
                     (or (and cwd-default
                              (file-name-as-directory
                               (expand-file-name cwd-default)))
                         default-directory))))))))
    (list :type type :cwd cwd :ahp-host ahp-host)))

(defun lzy/org-agent--inherit-from-anchor (property)
  "Walk up the outline from `lzy/--agenda-capture-anchor' and return the
first non-nil value of PROPERTY (without org's own inheritance), or nil
if no ancestor (including the anchor heading itself) sets it. Falls back
to a file-wide #+PROPERTY value. Returns nil when the anchor is unset,
dead, or no longer on a heading."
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
            (or found (org-entry-get anchor property t))))))))

(defvar lzy/org-agent--launch-after-capture nil
  "Non-nil while an agent capture is in flight.
Set by `lzy/org-agent--capture-template-string'; consumed by
`lzy/org-agent--launch-captured'.")

(defvar org-note-abort)
(defvar org-capture-last-stored-marker)

(defun lzy/org-agent--launch-captured ()
  "Start the session of a just-captured :AGENT: item in the background.
Runs from `org-capture-after-finalize-hook'.  Does nothing for aborted
captures, non-agent captures, or when the stored entry is not an
:AGENT: heading."
  (when lzy/org-agent--launch-after-capture
    (setq lzy/org-agent--launch-after-capture nil)
    (let ((m org-capture-last-stored-marker))
      (when (and (not org-note-abort)
                 (markerp m) (marker-buffer m))
        (condition-case err
            (org-with-point-at m
              (org-back-to-heading t)
              (when (member "AGENT" (org-get-tags nil t))
                (lzy/org-agent--open-at-heading 'background)
                (message "Started agent in background: %s"
                         (plist-get (lzy/org-agent--at-point) :buffer-name))))
          (error (message "lzy-org-agent: starting captured agent failed: %s"
                          (error-message-string err))))))))

(add-hook 'org-capture-after-finalize-hook #'lzy/org-agent--launch-captured)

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
         (inherited-host (lzy/org-agent--inherit-from-anchor "AGENT_HOST"))
         (props (lzy/org-agent--prompt-for-properties
                 inherited-type inherited-cwd inherited-host))
         (type  (plist-get props :type))
         (cwd   (plist-get props :cwd))
         (ahp-host (plist-get props :ahp-host))
         (uuid  (if (plist-get (cdr (assq (intern type) lzy/org-agent-types))
                               :pre-fill-id)
                    (lzy/org-agent--capture-uuid)
                  "")))
    ;; Set last, so a prompt aborted with C-g does not leave it armed.
    (setq lzy/org-agent--launch-after-capture t)
    (format "* AGNT %%? :AGENT:
:PROPERTIES:
:AGENT_TYPE: %s
%s%s%s:END:
"
            type
            (if cwd (format ":AGENT_CWD: %s\n" cwd) "")
            (cond
             (ahp-host (format ":AGENT_AHP_HOST: %s\n" ahp-host))
             (inherited-host (format ":AGENT_HOST: %s\n" inherited-host))
             (t ""))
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
;; Copilot status: events.jsonl -> org keyword
;;
;; Copilot CLI has no Claude-style hook we install, but it appends every
;; event to `<session-state-dir>/<session-id>/events.jsonl'.  A timer polls
;; the files of local copilot :AGENT: items (stat only; the tail is read
;; when the mtime changes) and flips AGNT <-> INPT from the last events.

(defcustom lzy/org-agent-copilot-session-state-dir
  (expand-file-name "~/.copilot/session-state/")
  "Directory where Copilot CLI keeps per-session `events.jsonl' logs."
  :type 'directory
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-copilot-poll-interval 10
  "Seconds between polls of Copilot `events.jsonl' files; nil disables."
  :type '(choice (const :tag "Disabled" nil) number)
  :group 'lzy/org-agent)

(defconst lzy/org-agent--copilot-settle-seconds 2
  "Minimum age of the event log before an idle verdict is trusted.
Autopilot emits `assistant.turn_end' immediately followed by the next
`assistant.turn_start'; waiting avoids flickering to INPT in between.")

(defconst lzy/org-agent--copilot-tail-bytes 65536
  "Bytes read from the end of `events.jsonl' to decide the state.")

(defvar lzy/org-agent--copilot-mtimes (make-hash-table :test #'equal)
  "Session id -> mtime of `events.jsonl' when it was last applied.")

(defvar lzy/org-agent--copilot-timer nil
  "Timer running `lzy/org-agent--copilot-poll'.")

(defun lzy/org-agent--copilot-events-path (session-id)
  (expand-file-name (concat session-id "/events.jsonl")
                    lzy/org-agent-copilot-session-state-dir))

(defun lzy/org-agent--copilot-read-events (path)
  "Return the events parsed from the tail of PATH, newest first.
The last line is ignored until it is newline-terminated, because Copilot
may be mid-write (possibly mid UTF-8 character); unparsable lines are
skipped."
  (condition-case nil
      (with-temp-buffer
        (let* ((size (file-attribute-size (file-attributes path)))
               (beg (max 0 (- size lzy/org-agent--copilot-tail-bytes)))
               (coding-system-for-read 'utf-8)
               (events nil))
          (insert-file-contents path nil beg size)
          (goto-char (point-min))
          ;; A truncated read starts mid-line; drop the partial line.
          (when (> beg 0) (forward-line 1))
          (while (and (not (eobp))
                      (< (line-end-position) (point-max)))
            (let ((line (buffer-substring-no-properties
                         (point) (line-end-position))))
              (unless (string-empty-p line)
                (condition-case nil
                    (push (json-parse-string line :object-type 'alist)
                          events)
                  (json-error nil))))
            (forward-line 1))
          events))
    (file-error nil)))

(defun lzy/org-agent--copilot-state-from-events (events)
  "Return \"INPT\", \"AGNT\" or nil for EVENTS (newest first).
INPT means Copilot is waiting for the user: the last turn ended, the
session just started, or an `ask_user' call is still open.  nil means
the session shut down or the state is unknown."
  (let ((completed nil)
        (active nil))
    (catch 'state
      (dolist (e events)
        (let* ((type (alist-get 'type e))
               (data (alist-get 'data e))
               (call-id (and (listp data) (alist-get 'toolCallId data))))
          (pcase type
            ("tool.execution_complete"
             (push call-id completed)
             (setq active t))
            ("tool.execution_start"
             (when (and (not (member call-id completed))
                        (equal (alist-get 'toolName data) "ask_user"))
               (throw 'state "INPT"))
             (setq active t))
            ((or "assistant.turn_end" "session.task_complete" "abort"
                 "session.error" "session.start" "session.resume")
             (throw 'state (if active "AGNT" "INPT")))
            ((or "user.message" "assistant.turn_start" "assistant.message"
                 "subagent.started" "session.compaction_start")
             (throw 'state "AGNT"))
            ("session.shutdown" (throw 'state nil)))))
      nil)))

(defun lzy/org-agent--copilot-apply (session-id marker)
  "Recompute and apply the state of copilot SESSION-ID at MARKER.
Only AGNT/INPT headings are touched, so DONE and other keywords stay."
  (let* ((path (lzy/org-agent--copilot-events-path session-id))
         (mtime (file-attribute-modification-time (file-attributes path))))
    (when (and mtime
               (not (equal mtime (gethash session-id
                                          lzy/org-agent--copilot-mtimes))))
      (let ((state (lzy/org-agent--copilot-state-from-events
                    (lzy/org-agent--copilot-read-events path))))
        (unless (and (equal state "INPT")
                     (< (float-time (time-since mtime))
                        lzy/org-agent--copilot-settle-seconds))
          (puthash session-id mtime lzy/org-agent--copilot-mtimes)
          (when (and state
                     (member (org-with-point-at marker (org-get-todo-state))
                             '("AGNT" "INPT")))
            (lzy/org-agent--apply-state session-id state)))))))

(defun lzy/org-agent--copilot-poll ()
  "Apply the state of every local copilot :AGENT: item whose log changed."
  (condition-case err
      (progn
        (unless lzy/org-agent--marker-cache
          (lzy/org-agent--rebuild-marker-cache))
        (dolist (entry (copy-sequence lzy/org-agent--marker-cache))
          (let ((m (cdr entry)))
            (when (and (lzy/org-agent--live-marker-p m)
                       (equal (org-entry-get m "AGENT_TYPE" t) "copilot")
                       (not (org-entry-get m "AGENT_HOST" t))
                       ;; hc reports this session's status itself.
                       (not (gethash (car entry)
                                     lzy/org-agent--hc-reported)))
              (lzy/org-agent--copilot-apply (car entry) m)))))
    (error (message "lzy-org-agent copilot poll: %S" err))))

(defun lzy/org-agent--start-copilot-poller ()
  "Start (or restart) the Copilot status poll timer."
  (when lzy/org-agent--copilot-timer
    (cancel-timer lzy/org-agent--copilot-timer))
  (setq lzy/org-agent--copilot-timer
        (and lzy/org-agent-copilot-poll-interval
             (run-with-timer lzy/org-agent-copilot-poll-interval
                             lzy/org-agent-copilot-poll-interval
                             #'lzy/org-agent--copilot-poll))))

(lzy/org-agent--start-copilot-poller)

;; ---------------------------------------------------------------------------
;; hc status: `hc events' -> org keyword
;;
;; Terminals started by the hc backend carry the label org_session=<id>.
;; One `hc events --json' process follows every terminal, including those
;; on machines added with `hc machine add'.  The program's own status
;; report (OSC 7501) flips the item's heading: working -> AGNT, and idle,
;; done, blocked or error -> INPT once it has held for
;; `lzy/org-agent-hc-settle-seconds'.  Only AGNT/INPT headings change.
;; Sessions with an hc status are skipped by the events.jsonl poller.

(defcustom lzy/org-agent-hc-settle-seconds 2
  "Seconds a non-working hc status must hold before the item flips to INPT.
Autopilot can report a turn end immediately followed by the next turn;
waiting avoids flickering to INPT in between."
  :type 'number
  :group 'lzy/org-agent)

(defvar lzy/org-agent--hc-events-proc nil
  "The `hc events' process feeding item states, or nil.")

(defvar lzy/org-agent--hc-sessions (make-hash-table :test #'equal)
  "hc terminal address -> AGENT_SESSION_ID from its org_session label.")

(defvar lzy/org-agent--hc-pending (make-hash-table :test #'equal)
  "AGENT_SESSION_ID -> timer that will apply a settling INPT.")

(defun lzy/org-agent--hc-keyword (status)
  "Return the org keyword for hc STATUS (an alist), or nil."
  (pcase (alist-get 'state status)
    ("working" "AGNT")
    ((or "idle" "done" "blocked" "error") "INPT")))

(defun lzy/org-agent--hc-apply (session-id keyword)
  "Set the AGNT/INPT heading of SESSION-ID to KEYWORD."
  (remhash session-id lzy/org-agent--hc-pending)
  (condition-case err
      (let ((marker (lzy/org-agent--marker-for-session session-id)))
        (when (and marker
                   (member (org-with-point-at marker (org-get-todo-state))
                           '("AGNT" "INPT")))
          (lzy/org-agent--apply-state session-id keyword)))
    (error (message "lzy-org-agent hc status: %S" err))))

(defun lzy/org-agent--hc-set-state (session-id keyword)
  "Record that hc reports SESSION-ID and move its heading toward KEYWORD.
AGNT applies at once; INPT applies after `lzy/org-agent-hc-settle-seconds'
unless a working report arrives first."
  (puthash session-id t lzy/org-agent--hc-reported)
  (when-let* ((timer (gethash session-id lzy/org-agent--hc-pending)))
    (cancel-timer timer)
    (remhash session-id lzy/org-agent--hc-pending))
  (if (equal keyword "INPT")
      (puthash session-id
               (run-at-time lzy/org-agent-hc-settle-seconds nil
                            #'lzy/org-agent--hc-apply session-id keyword)
               lzy/org-agent--hc-pending)
    (lzy/org-agent--hc-apply session-id keyword)))

(defun lzy/org-agent--hc-note-terminal (address terminal)
  "Map ADDRESS to the org_session label in TERMINAL data; return the ID."
  (when-let* ((session-id (alist-get 'org_session
                                     (alist-get 'labels terminal))))
    (puthash address session-id lzy/org-agent--hc-sessions)
    session-id))

(defun lzy/org-agent--hc-handle (message)
  "Apply one decoded `hc events' MESSAGE: a snapshot or an event."
  (if (assq 'terminals message)
      (dolist (terminal (alist-get 'terminals message))
        (let ((session-id (lzy/org-agent--hc-note-terminal
                           (alist-get 'address terminal) terminal)))
          (when-let* ((session-id)
                      ((equal (alist-get 'state terminal) "live"))
                      (keyword (lzy/org-agent--hc-keyword
                                (alist-get 'status terminal))))
            (lzy/org-agent--hc-set-state session-id keyword))))
    (let* ((params (alist-get 'params message))
           (address (alist-get 'terminal params))
           (data (alist-get 'data params)))
      (when (assq 'labels data)
        (lzy/org-agent--hc-note-terminal address data))
      (pcase (alist-get 'type params)
        ("status"
         (when-let* ((session-id (gethash address lzy/org-agent--hc-sessions))
                     (keyword (lzy/org-agent--hc-keyword
                               (alist-get 'status data))))
           (lzy/org-agent--hc-set-state session-id keyword)))
        ((or "finished" "removed")
         (when-let* ((session-id (gethash address lzy/org-agent--hc-sessions)))
           (remhash session-id lzy/org-agent--hc-reported))
         (remhash address lzy/org-agent--hc-sessions))))))

(defun lzy/org-agent--hc-events-filter (proc output)
  "Decode the complete JSON lines in OUTPUT from `hc events' PROC."
  (let ((text (concat (process-get proc :partial) output))
        (start 0))
    (while (string-match "\n" text start)
      (let ((line (substring text start (match-beginning 0))))
        (setq start (match-end 0))
        (unless (string-empty-p line)
          (condition-case err
              (lzy/org-agent--hc-handle
               (json-parse-string line :object-type 'alist
                                  :array-type 'list :null-object nil))
            (error (message "lzy-org-agent hc events: %S" err))))))
    (process-put proc :partial (substring text start))))

(defun lzy/org-agent--hc-events-sentinel (proc _event)
  "Restart `hc events' ten seconds after PROC ends, unless it was stopped."
  (unless (or (process-live-p proc) (process-get proc :stopped))
    (run-at-time 10 nil #'lzy/org-agent--start-hc-events)))

(defun lzy/org-agent--start-hc-events ()
  "Start (or restart) the `hc events' process for the hc backend.
Does nothing in batch Emacs or when the hc backend is not in use."
  (when (process-live-p lzy/org-agent--hc-events-proc)
    (process-put lzy/org-agent--hc-events-proc :stopped t)
    (delete-process lzy/org-agent--hc-events-proc))
  (clrhash lzy/org-agent--hc-sessions)
  (setq lzy/org-agent--hc-events-proc
        (and (not noninteractive)
             (eq lzy/org-agent-local-backend 'hc)
             (file-executable-p lzy/org-agent-hc-program)
             (make-process :name "lzy-org-agent-hc-events"
                           :command (list lzy/org-agent-hc-program
                                          "events" "--json")
                           :connection-type 'pipe
                           :noquery t
                           :filter #'lzy/org-agent--hc-events-filter
                           :sentinel #'lzy/org-agent--hc-events-sentinel))))

(lzy/org-agent--start-hc-events)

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

;; ---------------------------------------------------------------------------
;; Cycling through agent session buffers
;; ---------------------------------------------------------------------------

(defun lzy/org-agent--session-buffers ()
  "Return live agent session buffers (`*agent:' prefix), sorted by name.
Sorting by name keeps the cycle order stable as buffers are visited."
  (sort (seq-filter (lambda (b) (string-prefix-p "*agent:" (buffer-name b)))
                    (buffer-list))
        (lambda (a b) (string< (buffer-name a) (buffer-name b)))))

(defun lzy/org-agent--cycle-in (bufs n)
  "Switch to the buffer N steps from the current one in BUFS, wrapping.
When the current buffer is not in BUFS, forward starts at the first
buffer and backward at the last.  The org clock follows: it moves to
the target's :AGENT: item.  Returns the target buffer."
  (let* ((len (length bufs))
         (idx (seq-position bufs (current-buffer))))
    (let ((target (nth (mod (if idx (+ idx n) (if (> n 0) (1- n) n)) len)
                       bufs)))
      (switch-to-buffer target)
      (lzy/org-agent--clock-for-buffer target)
      target)))

;;;###autoload
(defun lzy/org-agent-cycle-buffer (&optional n)
  "Switch to the agent session buffer N steps away, wrapping around.
Positive N moves forward, negative N moves backward.  When the current
buffer is not an agent buffer, forward starts at the first agent buffer
and backward at the last."
  (interactive "p")
  (let ((bufs (lzy/org-agent--session-buffers)))
    (unless bufs
      (user-error "No agent session buffers"))
    (lzy/org-agent--cycle-in bufs (or n 1))))

;;;###autoload
(defun lzy/org-agent-next-buffer (&optional n)
  "Switch to the next agent session buffer, wrapping around.
With prefix N, move N buffers forward."
  (interactive "p")
  (lzy/org-agent-cycle-buffer (or n 1)))

;;;###autoload
(defun lzy/org-agent-prev-buffer (&optional n)
  "Switch to the previous agent session buffer, wrapping around.
With prefix N, move N buffers backward."
  (interactive "p")
  (lzy/org-agent-cycle-buffer (- (or n 1))))

(defun lzy/org-agent--waiting-buffers ()
  "Return live agent buffers whose :AGENT: heading is INPT, sorted by name.
Sessions without a buffer are skipped."
  (unless lzy/org-agent--marker-cache
    (lzy/org-agent--rebuild-marker-cache))
  (let (bufs)
    (dolist (entry lzy/org-agent--marker-cache)
      (let ((m (cdr entry)))
        (when (lzy/org-agent--live-marker-p m)
          (when-let* ((name (org-with-point-at m
                              (and (equal (org-get-todo-state) "INPT")
                                   (ignore-errors
                                     (plist-get (lzy/org-agent--at-point)
                                                :buffer-name)))))
                      (buf (get-buffer name)))
            (cl-pushnew buf bufs)))))
    (sort bufs (lambda (a b) (string< (buffer-name a) (buffer-name b))))))

;;;###autoload
(defun lzy/org-agent-cycle-waiting-buffer (&optional n)
  "Switch to the INPT agent buffer N steps away, wrapping around.
Only sessions waiting for input that have a live buffer are visited.
Positive N moves forward, negative N moves backward."
  (interactive "p")
  (let ((bufs (lzy/org-agent--waiting-buffers)))
    (unless bufs
      (user-error "No agent session buffers waiting for input"))
    (lzy/org-agent--cycle-in bufs (or n 1))))

;;;###autoload
(defun lzy/org-agent-next-waiting-buffer (&optional n)
  "Switch to the next agent buffer waiting for input, wrapping around.
With prefix N, move N buffers forward."
  (interactive "p")
  (lzy/org-agent-cycle-waiting-buffer (or n 1)))

;;;###autoload
(defun lzy/org-agent-prev-waiting-buffer (&optional n)
  "Switch to the previous agent buffer waiting for input, wrapping around.
With prefix N, move N buffers backward."
  (interactive "p")
  (lzy/org-agent-cycle-waiting-buffer (- (or n 1))))

(defun lzy/org-agent--marker-for-buffer (buffer)
  "Return the marker of the :AGENT: heading whose agent buffer is BUFFER."
  (unless lzy/org-agent--marker-cache
    (lzy/org-agent--rebuild-marker-cache))
  (let ((name (buffer-name buffer)))
    (seq-some (lambda (entry)
                (let ((m (cdr entry)))
                  (and (lzy/org-agent--live-marker-p m)
                       (equal name
                              (org-with-point-at m
                                (ignore-errors
                                  (plist-get (lzy/org-agent--at-point)
                                             :buffer-name))))
                       m)))
              lzy/org-agent--marker-cache)))

;;;###autoload
(defun lzy/org-agent-done-current-buffer ()
  "Mark the :AGENT: item of the current agent buffer DONE and close it.
Marking DONE runs `lzy/org-agent-done-hook', which by default shuts the
session down via `lzy/org-agent-done-close-buffer'; if that function
was removed from the hook, the session is shut down here instead.
The window then moves to the next agent buffer and the clock follows
it, so the clocked task (and anything showing it, such as the
sketchybar item) names the session now on screen."
  (interactive)
  (let ((buffer (current-buffer))
        (marker (lzy/org-agent--marker-for-buffer (current-buffer))))
    (unless marker
      (user-error "No :AGENT: item found for buffer %s" (buffer-name)))
    (let ((plist (org-with-point-at marker (lzy/org-agent--at-point))))
      (org-with-point-at marker
        (org-todo "DONE")
        (when (buffer-file-name)
          (let ((save-silently t)) (save-buffer))))
      (unless (memq #'lzy/org-agent-done-close-buffer lzy/org-agent-done-hook)
        (lzy/org-agent--kill-session plist))
      (let ((bufs (lzy/org-agent--session-buffers)))
        (when (and (eq (window-buffer) buffer) (cdr bufs))
          (with-current-buffer buffer
            (lzy/org-agent--cycle-in bufs 1))))
      (message "Marked DONE and closing: %s" (plist-get plist :buffer-name)))))

;; ---------------------------------------------------------------------------
;; Jump to the last "Task complete" in a Copilot buffer
;;
;; Copilot draws a full-screen TUI, so the eat buffer holds only the
;; visible screen and there is no Emacs-side scrollback to search.  We
;; scroll the TUI itself: PageDown to the bottom, PageUp until the marker
;; line is on screen (the lowest match is the latest), then
;; mouse-wheel steps (3 lines each) to bring it to the top.
;; Reaching the bottom is detected by a PageDown that changes nothing.

(defconst lzy/org-agent--task-complete-re "^ *● Task complete"
  "Regexp for the line Copilot prints when a task completes.")

(defcustom lzy/org-agent-term-change-timeout 0.15
  "Seconds to wait for a local agent TUI to redraw after a key before
assuming the key was a no-op (e.g. PageDown at the bottom).  Local
Copilot redraws start within ~60ms.  Remote (SSH) sessions wait at
least 0.5s.  Too small a value makes the bottom look reached early."
  :type 'number
  :group 'lzy/org-agent)

(defun lzy/org-agent--term-send (string)
  "Send STRING to the eat terminal and wait for the screen to settle."
  (eat-term-send-string eat-terminal string)
  (let ((tick (buffer-modified-tick))
        (deadline (+ (float-time)
                     (if lzy/org-agent--connected-session
                         (max 0.5 lzy/org-agent-term-change-timeout)
                       lzy/org-agent-term-change-timeout))))
    (while (and (= tick (buffer-modified-tick)) (< (float-time) deadline))
      (sit-for 0.02))
    ;; Output may arrive in several chunks; wait until it stops.
    (while (progn (setq tick (buffer-modified-tick))
                  (sit-for 0.05)
                  (/= tick (buffer-modified-tick))))))

(defun lzy/org-agent--task-complete-row ()
  "Return the screen row of the last \"Task complete\" line, or nil."
  (save-excursion
    (goto-char (point-max))
    (and (re-search-backward lzy/org-agent--task-complete-re nil t)
         (line-number-at-pos))))

(defun lzy/org-agent--screen ()
  (buffer-substring-no-properties (point-min) (point-max)))

;;;###autoload
(defun lzy/org-agent-scroll-to-last-task-complete ()
  "Scroll the agent TUI so its latest \"Task complete\" line is at the top.
Scrolls to the bottom of the history first, so an older match already
on screen is not mistaken for the latest; then scrolls up by pages
until a match is visible (the lowest one on screen is the latest), and
by mouse-wheel steps until it is within the top rows of the timeline
\(or the bottom of the history is reached)."
  (interactive)
  (unless (and (derived-mode-p 'eat-mode) (bound-and-true-p eat-terminal))
    (user-error "Not in an agent terminal buffer"))
  (let ((pages 0) (moved t))
    ;; Copilot's scrollbar thumb is too coarse to tell "at the bottom"
    ;; from "a few pages up", so PageDown until the screen stops changing.
    (while (and moved (< pages 500))
      (let ((before (lzy/org-agent--screen)))
        (lzy/org-agent--term-send "\e[6~")
        (setq pages (1+ pages)
              moved (not (equal before (lzy/org-agent--screen)))))))
  (let ((pages 0))
    (while (not (lzy/org-agent--task-complete-row))
      (let ((before (lzy/org-agent--screen)))
        (lzy/org-agent--term-send "\e[5~")
        (setq pages (1+ pages))
        (when (or (equal before (lzy/org-agent--screen)) (> pages 500))
          (user-error "No \"Task complete\" found")))))
  (let ((wheel-down "\e[<65;10;10M")
        (steps 0) (done nil))
    ;; Batch most of the wheel steps (3 rows each) in one send, leaving
    ;; the line a few rows below the top so the header height need not be
    ;; known; single steps finish the job.
    (let ((batch (max 0 (/ (- (lzy/org-agent--task-complete-row) 6) 3))))
      (when (> batch 0)
        (let ((before (lzy/org-agent--screen)))
          (lzy/org-agent--term-send
           (apply #'concat (make-list batch wheel-down)))
          (setq done (equal before (lzy/org-agent--screen))))))
    (while (not done)
      (let ((before (lzy/org-agent--screen)))
        (lzy/org-agent--term-send wheel-down)
        (setq steps (1+ steps))
        (cond
         ((not (lzy/org-agent--task-complete-row))
          ;; Scrolled past the top: step back so it is the first row.
          (lzy/org-agent--term-send "\e[<64;10;10M")
          (setq done t))
         ((or (equal before (lzy/org-agent--screen)) (> steps 500))
          (setq done t))))))
  (message "Scrolled to last Task complete (row %s)"
           (lzy/org-agent--task-complete-row)))

;; ---------------------------------------------------------------------------
;; Global prefix key for agent buffer navigation

(defvar lzy/org-agent-prefix-map
  (let ((m (make-sparse-keymap)))
    (define-key m (kbd "i") #'lzy/org-agent-next-waiting-buffer)
    (define-key m (kbd "n") #'lzy/org-agent-next-buffer)
    (define-key m (kbd "l") #'lzy/org-agent-scroll-to-last-task-complete)
    m)
  "Keymap bound globally under `lzy/org-agent-prefix-key'.")

(defun lzy/org-agent--set-prefix-key (sym key)
  "Rebind `lzy/org-agent-prefix-map' globally from the old KEY of SYM."
  (when (and (boundp sym) (symbol-value sym)
             (eq (lookup-key global-map (kbd (symbol-value sym)))
                 lzy/org-agent-prefix-map))
    (global-unset-key (kbd (symbol-value sym))))
  (set-default sym key)
  (when key
    (global-set-key (kbd key) lzy/org-agent-prefix-map)))

(defcustom lzy/org-agent-prefix-key "<kp-5>"
  "Global prefix key (in `kbd' syntax) for `lzy/org-agent-prefix-map'.
PREFIX i jumps to the next agent buffer waiting for input, PREFIX n to
the next agent buffer, and PREFIX l scrolls to the latest \"Task
complete\".  Set via `customize' or `setopt' so the
binding moves; nil disables it."
  :type '(choice (const :tag "None" nil) string)
  :set #'lzy/org-agent--set-prefix-key
  :group 'lzy/org-agent)

(defcustom lzy/org-agent-alt-prefix-key "C-c j"
  "Second global prefix key for `lzy/org-agent-prefix-map'.
Defaults to a user-reserved `C-c LETTER' key that no loaded mode binds.
Set via `customize' or `setopt' so the binding moves; nil disables it."
  :type '(choice (const :tag "None" nil) string)
  :set #'lzy/org-agent--set-prefix-key
  :group 'lzy/org-agent)

(provide 'lzy-org-agent)

;;; lzy-org-agent.el ends here
