;;; test/lzy-org/test-sidebar-prefix.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar-classify)
(require 'lzy-org-sidebar)

(setq org-todo-keywords
      '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|" "DONE(d)" "CANCELLED(c)")))

(defun t/prefix-at (org-text headline-search keyset)
  (with-temp-buffer
    (setq-local org-todo-keywords
                '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|"
                            "DONE(d)" "CANCELLED(c)")))
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward headline-search)
    (org-back-to-heading t)
    (let ((lzy/sidebar--current-keyset keyset)
          (lzy/sidebar--current-today  (time-to-days nil)))
      (lzy/sidebar-prefix))))

(ert-deftest prefix-leaf-todos-no-label ()
  ;; "Todos" section: no label, just indent. Level-1 heading -> "" indent.
  (should (equal "" (t/prefix-at "* TODO Foo\n" "Foo" '(:todos)))))

(ert-deftest prefix-parent-context-no-label ()
  ;; Parent line in a Refile section: classification is :none/headline, keyset
  ;; is :refile -> parent-context -> empty (no label).
  (should (equal ""
                 (t/prefix-at
                  (concat "* Parent\n"
                          "** TODO Sub :REFILE:\n")
                  "Parent" '(:refile)))))

(ert-deftest prefix-deadline-week-shows-days ()
  (let* ((day (format-time-string "%Y-%m-%d"
                                  (time-add nil (days-to-time 3)))))
    (should (equal "[3d] "
                   (t/prefix-at
                    (format "* TODO Foo\nDEADLINE: <%s>\n" day)
                    "Foo" '(:deadline-week))))))

(ert-deftest prefix-today-with-time-shows-hhmm ()
  (let* ((day (format-time-string "%Y-%m-%d")))
    (should (equal "[14:30] "
                   (t/prefix-at
                    (format "* TODO Foo\nSCHEDULED: <%s 14:30>\n" day)
                    "Foo" '(:today))))))

(ert-deftest prefix-today-without-time-no-label ()
  (let* ((day (format-time-string "%Y-%m-%d")))
    (should (equal ""
                   (t/prefix-at
                    (format "* TODO Foo\nSCHEDULED: <%s>\n" day)
                    "Foo" '(:today))))))

(ert-deftest prefix-overdue-deadline-shows-d ()
  (let* ((day (format-time-string "%Y-%m-%d"
                                  (time-subtract nil (days-to-time 2)))))
    (should (equal "[d] "
                   (t/prefix-at
                    (format "* TODO Foo\nDEADLINE: <%s>\n" day)
                    "Foo" '(:overdue-deadline :overdue-sched))))))

(ert-deftest prefix-next-3mo-shows-mm-dd ()
  (let* ((target (time-add nil (days-to-time 60)))
         (day    (format-time-string "%Y-%m-%d" target))
         (mmdd   (format-time-string "%m-%d" target)))
    (should (equal (format "[%s] " mmdd)
                   (t/prefix-at
                    (format "* TODO Foo\nDEADLINE: <%s>\n" day)
                    "Foo" '(:next-3mo))))))
