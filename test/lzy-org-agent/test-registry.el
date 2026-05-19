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
    (should (equal (plist-get entry :launch-fresh)
                   '("--session-id" :id "--dangerously-skip-permissions")))
    (should (equal (plist-get entry :launch-resume)
                   '("--resume" :id "--dangerously-skip-permissions")))
    (should (eq (plist-get entry :status-watcher) t))))

(ert-deftest lzy-org-agent-types-codex-fields ()
  (let ((entry (cdr (assq 'codex lzy/org-agent-types))))
    (should (equal (plist-get entry :binary) "codex"))
    (should (eq (plist-get entry :pre-fill-id) nil))
    (should (equal (plist-get entry :launch-fresh) '()))
    (should (equal (plist-get entry :launch-resume) '("resume" :id)))
    (should (eq (plist-get entry :status-watcher) nil))))

(ert-deftest lzy-org-agent-types-launch-templates-mention-id ()
  "At least one of :launch-fresh or :launch-resume must include the
`:id' placeholder, otherwise the splice helper has nothing to substitute
the session id into."
  (dolist (entry (mapcar #'cdr lzy/org-agent-types))
    (should (or (memq :id (plist-get entry :launch-fresh))
                (memq :id (plist-get entry :launch-resume))))))

(ert-deftest lzy-org-agent-types-uniform-shape ()
  "Every registry entry must declare the full set of expected keys
(even when the value is nil), so callers don't need to defend against
missing-vs-nil."
  (dolist (entry (mapcar #'cdr lzy/org-agent-types))
    (dolist (k '(:binary :pre-fill-id :launch-fresh :launch-resume
                 :post-launch :ensure-hooks :status-watcher))
      (should (plist-member entry k)))))

(provide 'test-registry)
