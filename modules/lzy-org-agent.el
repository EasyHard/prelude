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

(provide 'lzy-org-agent)

;;; lzy-org-agent.el ends here
