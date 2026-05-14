;;; test-initial-prompt.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defmacro lzy-org-agent--with-temp-org (text &rest body)
  (declare (indent 1))
  `(with-temp-buffer
     (let ((org-todo-keywords '((sequence "AGNT(g)" "INPT(p)" "|" "DONE"))))
       (org-mode)
       (insert ,text)
       (goto-char (point-min))
       (re-search-forward "^\\*+ ")
       (beginning-of-line)
       ,@body)))

(ert-deftest lzy-org-agent-initial-prompt-default-with-body ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
Body line 1
Body line 2
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo\n\nBody line 1\nBody line 2")))))

(ert-deftest lzy-org-agent-initial-prompt-default-empty-body ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo")))))

(ert-deftest lzy-org-agent-initial-prompt-default-skips-logbook ()
  "Logbook/clock lines must not bleed into the prompt."
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
:LOGBOOK:
CLOCK: [2026-05-13 Wed 10:00]--[2026-05-13 Wed 10:05] =>  0:05
:END:
Real body
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo\n\nReal body")))))

(ert-deftest lzy-org-agent-initial-prompt-default-stops-at-next-heading ()
  "Body extraction must not include child headings."
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
Parent body
** Child heading
Child body should not appear
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo\n\nParent body")))))

(provide 'test-initial-prompt)
