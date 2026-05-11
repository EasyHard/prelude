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
      (lzy/keep-leaf-for-section keyset today))))

(ert-deftest keep-when-self-matches ()
  (should (null (t/skip-result
                 "* TODO Foo :REFILE:\n"
                 "Foo" '(:refile)))))

(ert-deftest skip-when-self-does-not-match ()
  ;; "* TODO Foo" classifies as :todos. Asking for :refile -> skip.
  (should (t/skip-result
           "* TODO Foo\n"
           "Foo" '(:refile))))

(ert-deftest skip-parent-even-when-descendant-matches ()
  ;; New contract: the keep-leaf predicate ONLY keeps qualifying leaves.
  ;; A non-qualifying parent is skipped even if a descendant qualifies --
  ;; the grouping pass reconstructs the parent path on rendered leaves.
  (should (t/skip-result
           (concat "* Project\n"
                   "** TODO Sub :REFILE:\n")
           "Project" '(:refile))))

(ert-deftest overdue-keyset-keeps-either-flavor ()
  (let* ((yesterday (format-time-string "%Y-%m-%d"
                                        (time-subtract nil (days-to-time 1)))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nDEADLINE: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))
    (should (null (t/skip-result
                   (format "* TODO Foo\nSCHEDULED: <%s>\n" yesterday)
                   "Foo" '(:overdue-deadline :overdue-sched))))))

(ert-deftest skip-done-self ()
  ;; A DONE heading never qualifies, even if it matches via tags/keys.
  (should (t/skip-result
           "* DONE Old :REFILE:\n"
           "Old" '(:refile))))
