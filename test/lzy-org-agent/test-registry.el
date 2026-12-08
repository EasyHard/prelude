;;; test-registry.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(ert-deftest lzy-org-agent-types-has-supported-agents ()
  (should (assq 'copilot lzy/org-agent-types))
  (should (assq 'claude lzy/org-agent-types))
  (should (assq 'codex lzy/org-agent-types)))

(ert-deftest lzy-org-agent-default-type-is-copilot ()
  (should (eq lzy/org-agent-default-type 'copilot)))

(ert-deftest lzy-org-agent-eat-disables-line-numbers-after-global-mode ()
  (require 'eat)
  (let ((was-enabled (bound-and-true-p global-display-line-numbers-mode)))
    (unwind-protect
        (progn
          (global-display-line-numbers-mode 1)
          (with-temp-buffer
            (rename-buffer "*agent:line-number-test*" t)
            (eat-mode)
            (should-not (bound-and-true-p display-line-numbers-mode)))
          (with-temp-buffer
            (rename-buffer "*eat:line-number-test*" t)
            (eat-mode)
            (should (bound-and-true-p display-line-numbers-mode))))
      (unless was-enabled
        (global-display-line-numbers-mode -1)))))

(ert-deftest lzy-org-agent-types-copilot-fields ()
  (let ((entry (cdr (assq 'copilot lzy/org-agent-types)))
        (expected '("copilot" "--session-id" :id
                    "--mode" "autopilot"
                    "--yolo"
                    "--model" "claude-opus-5.5"
                    "--context" "long_context"
                    "--reasoning-effort" "medium")))
    (should (equal (plist-get entry :binary) "agency"))
    (should (eq (plist-get entry :pre-fill-id) t))
    (should (equal (plist-get entry :launch-fresh) expected))
    (should (equal (plist-get entry :launch-resume) expected))
    (should (equal (plist-get entry :initial-prompt-args) '("-i")))
    (should (eq (plist-get entry :status-watcher) nil))))

(ert-deftest lzy-org-agent-types-claude-fields ()
  (let ((entry (cdr (assq 'claude lzy/org-agent-types))))
    (should (equal (plist-get entry :binary) "claude"))
    (should (eq (plist-get entry :pre-fill-id) t))
    (should (equal (plist-get entry :launch-fresh)
                   '("--session-id" :id "--dangerously-skip-permissions")))
    (should (equal (plist-get entry :launch-resume)
                   '("--resume" :id "--dangerously-skip-permissions")))
    (should (null (plist-get entry :initial-prompt-args)))
    (should (eq (plist-get entry :status-watcher) t))))

(ert-deftest lzy-org-agent-types-codex-fields ()
  (let ((entry (cdr (assq 'codex lzy/org-agent-types))))
    (should (equal (plist-get entry :binary) "codex"))
    (should (eq (plist-get entry :pre-fill-id) nil))
    (should (equal (plist-get entry :launch-fresh) '()))
    (should (equal (plist-get entry :launch-resume) '("resume" :id)))
    (should (null (plist-get entry :initial-prompt-args)))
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
                 :initial-prompt-args :post-launch :ensure-hooks
                 :status-watcher :redraw-key))
      (should (plist-member entry k)))))

(ert-deftest lzy-org-agent-prompt-defaults-to-copilot ()
  (let ((lzy/org-agent-ahp-last-host-file (make-temp-name "/tmp/lzy-no-last-host-"))
        initial-input)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt _collection &optional _predicate
                        _require-match initial _hist def &rest _)
                 (unless initial-input (setq initial-input initial))
                 (or initial def)))
              ((symbol-function 'read-directory-name)
               (lambda (&rest _) "/tmp/")))
      (unwind-protect
          (should (equal (plist-get (lzy/org-agent--prompt-for-properties)
                                    :type)
                         "copilot"))
        (ignore-errors (delete-file lzy/org-agent-ahp-last-host-file)))
      (should (equal initial-input "copilot")))))

(provide 'test-registry)
