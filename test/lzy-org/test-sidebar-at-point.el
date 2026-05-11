;;; test/lzy-org/test-sidebar-at-point.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar-classify)
(require 'lzy-org-sidebar)

;; Register the project's TODO keywords so that `org-get-todo-state'
;; recognises HOLD/NEXT/etc. inside the temp buffers below.
(setq org-todo-keywords
      '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|" "DONE(d)" "CANCELLED(c)")))

(defun t/sidebar-at-point (org-text)
  "Insert ORG-TEXT in a temp buffer, position at first heading,
return classify-at-point result."
  (with-temp-buffer
    (let ((org-todo-keywords
           '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|" "DONE(d)" "CANCELLED(c)"))))
      (insert org-text)
      (org-mode)
      (goto-char (point-min))
      (org-back-to-heading t)
      (let ((today (time-to-days nil)))
        (lzy/sidebar--classify-at-point today)))))

(ert-deftest at-point-classifies-refile ()
  (should (eq :refile
              (t/sidebar-at-point "* TODO Foo :REFILE:\n"))))

(ert-deftest at-point-classifies-todos ()
  (should (eq :todos
              (t/sidebar-at-point "* TODO Foo\n"))))

(ert-deftest at-point-classifies-today ()
  (let* ((today (format-time-string "%Y-%m-%d"))
         (text (format "* TODO Foo\nSCHEDULED: <%s>\n" today)))
    (should (eq :today (t/sidebar-at-point text)))))

(ert-deftest at-point-classifies-hold ()
  (should (eq :hold
              (t/sidebar-at-point "* HOLD Foo\n"))))

(ert-deftest at-point-rejects-done ()
  (should (eq :none
              (t/sidebar-at-point "* DONE Foo\n"))))
