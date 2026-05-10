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

(provide 'test-at-point)
