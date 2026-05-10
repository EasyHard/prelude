;;; test-at-point.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defmacro lzy-org-agent--with-temp-org (text &rest body)
  "Insert TEXT into a temp org buffer, position point on the first heading, run BODY."
  (declare (indent 1))
  `(with-temp-buffer
     (org-mode)
     (insert ,text)
     (goto-char (point-min))
     (re-search-forward "^\\*+ ")
     (beginning-of-line)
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

(ert-deftest lzy-org-agent-short-id-handles-nil ()
  "`lzy/org-agent--short-id' returns the question-mark placeholder when
called with nil, so callers can build a buffer name even when no id
exists yet."
  (should (equal (lzy/org-agent--short-id nil) "????????"))
  (should (equal (lzy/org-agent--short-id "abc") "abc"))
  (should (equal (lzy/org-agent--short-id "abcdefghij") "abcdefgh")))

(provide 'test-at-point)
