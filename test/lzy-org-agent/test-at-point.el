;;; test-at-point.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defmacro lzy-org-agent--with-temp-org (text &rest body)
  "Insert TEXT into a temp org buffer, position point on the first heading, run BODY.
Registers the project's `AGNT`/`INPT` workflow keywords so headings
written with those keywords are parsed correctly — without this,
`org-get-heading' leaves the keyword in the title and corrupts the
buffer-name expectations."
  (declare (indent 1))
  `(with-temp-buffer
     (let ((org-todo-keywords '((sequence "AGNT(g)" "INPT(p)" "|" "DONE"))))
       (org-mode)
       (insert ,text)
       (goto-char (point-min))
       (re-search-forward "^\\*+ ")
       (beginning-of-line)
       ,@body)))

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
                     "*agent:claude:Foo*")))))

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
      ;; Buffer name uses the heading's title, not the session id —
      ;; a session id may not exist yet for fresh codex items.
      (should (equal (plist-get plist :buffer-name)
                     "*agent:codex:Foo*")))))

(ert-deftest lzy-org-agent-at-point-not-on-agent-item ()
  (lzy-org-agent--with-temp-org
      "* TODO Plain item\n"
    (should-error (lzy/org-agent--at-point) :type 'user-error)))

(ert-deftest lzy-org-agent-at-point-initialized-flag ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:AGENT_SESSION_ID: deadbeef-aaaa-bbbb-cccc-111111111111
:AGENT_INITIALIZED: t
:END:
"
    (should (eq t (plist-get (lzy/org-agent--at-point) :initialized)))))

(ert-deftest lzy-org-agent-at-point-missing-type-errors ()
  "Without AGENT_TYPE, the resolver must signal `user-error', not silently
default to claude — silent defaults misroute the launcher."
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_CWD: ~/tmp
:END:
"
    (should-error (lzy/org-agent--at-point) :type 'user-error)))

(ert-deftest lzy-org-agent-at-point-inherits-type-from-parent ()
  "AGENT_TYPE inherits from parent — that's the whole point of
the inheritance setup; lock it in with a positive test."
  (lzy-org-agent--with-temp-org
      "* Project :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/Projects/foo
:END:
** AGNT Sub :AGENT:
:PROPERTIES:
:AGENT_SESSION_ID: aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
:END:
"
    ;; Move to the SECOND heading (the child) before resolving.
    (goto-char (point-min))
    (re-search-forward "^\\*\\* ")
    (beginning-of-line)
    (let ((plist (lzy/org-agent--at-point)))
      (should (eq (plist-get plist :type) 'claude))
      (should (string-suffix-p "Projects/foo" (plist-get plist :cwd))))))

(ert-deftest lzy-org-agent-at-point-session-id-does-not-inherit ()
  "AGENT_SESSION_ID is intentionally non-inheritable — the session-id ->
marker cache (later task) depends on this."
  (lzy-org-agent--with-temp-org
      "* Parent :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:AGENT_SESSION_ID: should-not-leak-to-child
:END:
** AGNT Child :AGENT:
:PROPERTIES:
:END:
"
    (goto-char (point-min))
    (re-search-forward "^\\*\\* ")
    (beginning-of-line)
    (should (null (plist-get (lzy/org-agent--at-point) :session-id)))))

(ert-deftest lzy-org-agent-at-point-rejects-inherited-tag ()
  "The :AGENT: tag itself must NOT inherit. A child without its own
:AGENT: tag should be rejected even if a parent is tagged."
  (lzy-org-agent--with-temp-org
      "* Parent :AGENT:
** TODO Plain child
"
    (goto-char (point-min))
    (re-search-forward "^\\*\\* ")
    (beginning-of-line)
    (should-error (lzy/org-agent--at-point) :type 'user-error)))

(ert-deftest lzy-org-agent-sanitize-title-basic ()
  "Sanitizer keeps human-readable text and strips characters that
would corrupt the `*agent:…*' buffer-name wrapping."
  (should (equal (lzy/org-agent--sanitize-title "Foo") "Foo"))
  (should (equal (lzy/org-agent--sanitize-title "  Foo  ") "Foo"))
  (should (equal (lzy/org-agent--sanitize-title "Foo *bar*") "Foo _bar_"))
  (should (equal (lzy/org-agent--sanitize-title "") "????????"))
  (should (equal (lzy/org-agent--sanitize-title nil) "????????")))

(ert-deftest lzy-org-agent-at-point-buffer-name-sanitizes-title ()
  "Asterisks in titles must not leak into the buffer name — they
would unbalance the `*agent:…*' wrappers and confuse buffer matching."
  (lzy-org-agent--with-temp-org
      "* AGNT Build *thing* :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
"
    (should (equal (plist-get (lzy/org-agent--at-point) :buffer-name)
                   "*agent:claude:Build _thing_*"))))

(provide 'test-at-point)
