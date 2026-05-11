;;; test/lzy-org/test-sidebar-ancestor-titles.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'lzy-org-sidebar)

(setq org-todo-keywords
      '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|" "DONE(d)" "CANCELLED(c)")))

(defun t/ancestor-titles (org-text headline-search)
  "Visit the heading matching HEADLINE-SEARCH in ORG-TEXT and return
its ancestor titles (root-first, parent at end of list)."
  (with-temp-buffer
    (setq-local org-todo-keywords
                '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|"
                            "DONE(d)" "CANCELLED(c)")))
    (insert org-text)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward headline-search)
    (org-back-to-heading t)
    (lzy/sidebar--ancestor-titles-here)))

(ert-deftest ancestor-titles-depth-1 ()
  (should (equal (t/ancestor-titles "* TODO Foo\n" "Foo") nil)))

(ert-deftest ancestor-titles-depth-2 ()
  (should (equal (t/ancestor-titles
                  (concat "* Project Alpha\n"
                          "** TODO Sub :REFILE:\n")
                  "Sub")
                 '("Project Alpha"))))

(ert-deftest ancestor-titles-depth-3 ()
  (should (equal (t/ancestor-titles
                  (concat "* Root\n"
                          "** Middle\n"
                          "*** TODO Leaf :REFILE:\n")
                  "Leaf")
                 '("Root" "Middle"))))

(ert-deftest ancestor-titles-strips-todo-tags-priority ()
  ;; Parent has TODO state, priority cookie, and tags. The path should
  ;; contain only the bare title text.
  (should (equal (t/ancestor-titles
                  (concat "* TODO [#A] Phase one :WORK:\n"
                          "** TODO Child :REFILE:\n")
                  "Child")
                 '("Phase one"))))

(provide 'test-sidebar-ancestor-titles)
