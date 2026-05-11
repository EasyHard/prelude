;;; test/lzy-org/test-sidebar-keep-or-ancestor.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar-classify)
(require 'lzy-org-sidebar)

;; Register the HOLD/NEXT keywords so `org-get-todo-state' recognises them
;; in temp buffers — same gotcha as test-sidebar-at-point.el.
(setq org-todo-keywords
      '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|" "DONE(d)" "CANCELLED(c)")))

(defun t/skip-result (org-text headline-search keyset)
  "Position point at heading matching HEADLINE-SEARCH in ORG-TEXT,
call the skip-function with KEYSET. Returns nil (keep) or a position
(skip-end). We just care about nil-vs-non-nil."
  (with-temp-buffer
    (setq-local org-todo-keywords
                '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|"
                            "DONE(d)" "CANCELLED(c)")))
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward headline-search)
    (org-back-to-heading t)
    (let ((today (time-to-days nil)))
      (lzy/keep-todo-or-ancestor-for-section keyset today))))

(ert-deftest keep-when-self-matches ()
  (should (null (t/skip-result
                 "* TODO Foo :REFILE:\n"
                 "Foo" '(:refile)))))

(ert-deftest skip-when-no-self-or-descendant-matches ()
  ;; "* TODO Foo" classifies as :todos. Asking for :refile -> skip.
  (should (t/skip-result
           "* TODO Foo\n"
           "Foo" '(:refile))))

(ert-deftest keep-parent-when-descendant-matches ()
  ;; Parent has no REFILE tag; child does. Parent must be kept as context.
  (should (null (t/skip-result
                 (concat "* Project\n"
                         "** TODO Sub :REFILE:\n")
                 "Project" '(:refile)))))

(ert-deftest overdue-keyset-keeps-either-flavor ()
  (let* ((yesterday (format-time-string "%Y-%m-%d"
                                        (time-subtract nil (days-to-time 1)))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nDEADLINE: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nSCHEDULED: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))))
