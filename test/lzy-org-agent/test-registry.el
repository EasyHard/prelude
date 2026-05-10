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
