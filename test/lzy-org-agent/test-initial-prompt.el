;;; test-initial-prompt.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)
(require 'org-capture)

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

(ert-deftest lzy-org-agent-initial-prompt-default-strips-planning-in-body ()
  "Planning-style lines (CLOSED:/SCHEDULED:/DEADLINE:) that end up in
the body — e.g. after a refile leaves CLOSED: behind, or planning
appears after the property drawer — must be stripped from the prompt."
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
CLOSED: [2026-05-13 Wed]
SCHEDULED: <2026-05-15 Fri>
DEADLINE: <2026-05-20 Wed>
Real body line
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s "Foo\n\nReal body line")))))

(ert-deftest lzy-org-agent-initial-prompt-default-keeps-prose-mentions ()
  "Body lines that contain DEADLINE/SCHEDULED/CLOSED as part of prose
(not at line start followed by `:') must NOT be stripped."
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
The DEADLINE for this is tight
We need to handle the CLOSED state
"
    (let* ((plist (lzy/org-agent--at-point))
           (s (lzy/org-agent--initial-prompt-default plist)))
      (should (equal s
                     "Foo\n\nThe DEADLINE for this is tight\nWe need to handle the CLOSED state")))))

(defun lzy-org-agent-test--initial-child-body ()
  "Return the body of the direct `Initial' child below point's heading."
  (let ((parent-level (org-current-level))
        (subtree-end (save-excursion (org-end-of-subtree t))))
    (save-excursion
      (forward-line 1)
      (catch 'found
        (while (re-search-forward org-heading-regexp subtree-end t)
          (org-back-to-heading t)
          (when (and (= (org-current-level) (1+ parent-level))
                     (equal (org-get-heading t t t t) "Initial"))
            (org-end-of-meta-data t)
            (let ((start (point))
                  (end (save-excursion (outline-next-heading) (point))))
              (throw 'found
                     (string-trim
                      (buffer-substring-no-properties start end)))))
          (forward-line 1))))))

(ert-deftest lzy-org-agent-save-initial-prompt-moves-item-body ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
Existing item body
** Existing child
Child body
"
    (let ((plist (lzy/org-agent--at-point))
          (prompt "Foo\n\nExisting item body"))
      (lzy/org-agent--save-initial-prompt plist prompt)
      (should (equal (lzy-org-agent-test--initial-child-body) prompt))
      (org-end-of-meta-data t)
      (should (looking-at-p "\\*\\* Initial[ \t]+:IgnoreOnTodoSidebar:$"))
      (should (= 1 (how-many "^\\*\\* Initial[ \t]+:IgnoreOnTodoSidebar:$"
                             (point-min) (point-max))))
      (should (save-excursion
                (goto-char (point-min))
                (re-search-forward "^\\*\\* Existing child$" nil t))))))

(ert-deftest lzy-org-agent-save-initial-prompt-stores-typed-input ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
"
    (let ((plist (lzy/org-agent--at-point))
          (prompt "User typed this prompt"))
      (lzy/org-agent--save-initial-prompt plist prompt)
      (should (equal (lzy-org-agent-test--initial-child-body) prompt)))))

(ert-deftest lzy-org-agent-save-initial-prompt-updates-existing-child ()
  (lzy-org-agent--with-temp-org
      "* AGNT Foo :AGENT:
:PROPERTIES:
:AGENT_TYPE: claude
:AGENT_CWD: ~/tmp
:END:
** Initial :KEEP:
Old prompt
"
    (let ((plist (lzy/org-agent--at-point)))
      (lzy/org-agent--save-initial-prompt plist "New prompt")
      (should (equal (lzy-org-agent-test--initial-child-body) "New prompt"))
      (should (= 1 (how-many "^\\*\\* Initial[ \t]+:KEEP:IgnoreOnTodoSidebar:$"
                             (point-min) (point-max))))
      (lzy/org-agent--save-initial-prompt plist "Retried prompt")
      (should (equal (lzy-org-agent-test--initial-child-body) "Retried prompt"))
      (should (= 1 (how-many "^\\*\\* Initial[ \t]+:KEEP:IgnoreOnTodoSidebar:$"
                             (point-min) (point-max)))))))

(ert-deftest lzy-org-agent-save-initial-prompt-persists-to-file ()
  (let ((tmp (make-temp-file "lzy-agent-initial-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* AGNT Foo :AGENT:\n"
                    ":PROPERTIES:\n"
                    ":AGENT_TYPE: claude\n"
                    ":AGENT_CWD: ~/tmp\n"
                    ":END:\n"
                    "Original body\n"))
          (let ((buf (find-file-noselect tmp)))
            (with-current-buffer buf
              (org-mode)
              (goto-char (point-min))
              (lzy/org-agent--save-initial-prompt
               (lzy/org-agent--at-point)
               "Submitted prompt"))
            (kill-buffer buf))
          (with-temp-buffer
            (insert-file-contents tmp)
            (should (re-search-forward "^\\*\\* Initial[ \t]+:IgnoreOnTodoSidebar:$" nil t))
            (should (re-search-forward "^Submitted prompt$" nil t))
            (should-not (save-excursion
                          (goto-char (point-min))
                          (re-search-forward "^Original body$" nil t)))))
      (when (file-exists-p tmp) (delete-file tmp)))))

(ert-deftest lzy-org-agent-build-cli-args-appends-initial-prompt-fresh ()
  (let* ((entry (cdr (assq 'claude lzy/org-agent-types)))
         (plist '(:type claude :session-id "sid-1" :initialized nil
                  :initial-prompt "hello world"))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should (equal (car (last args)) "hello world"))
    (should (member "sid-1" args))))

(ert-deftest lzy-org-agent-build-cli-args-omits-prompt-on-resume ()
  "Resume launches must not receive the initial prompt — even if the
plist somehow carries one."
  (let* ((entry (cdr (assq 'claude lzy/org-agent-types)))
         (plist '(:type claude :session-id "sid-1" :initialized t
                  :initial-prompt "should not appear"))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should-not (member "should not appear" args))))

(ert-deftest lzy-org-agent-build-cli-args-empty-prompt-no-op ()
  (let* ((entry (cdr (assq 'codex lzy/org-agent-types)))
         (plist '(:type codex :session-id nil :initialized nil
                  :initial-prompt ""))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should (equal args '()))))

(ert-deftest lzy-org-agent-build-cli-args-prompt-after-agent-args ()
  "If AGENT_ARGS adds flags, the prompt still comes last so it's the
agent CLI's positional initial input."
  (let* ((entry (cdr (assq 'claude lzy/org-agent-types)))
         (plist '(:type claude :session-id "sid-1" :initialized nil
                  :args "--foo bar"
                  :initial-prompt "the prompt"))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should (equal (car (last args)) "the prompt"))
    (should (member "bar" args))))

(ert-deftest lzy-org-agent-build-cli-args-copilot-prefixes-initial-prompt ()
  "Copilot treats a bare positional prompt as a subcommand, so interactive
launches must pass the initial prompt through `-i'."
  (let* ((entry (cdr (assq 'copilot lzy/org-agent-types)))
         (plist '(:type copilot
                  :session-id "00000000-0000-4000-8000-000000000000"
                  :initialized nil
                  :initial-prompt "hello"))
         (args (lzy/org-agent--build-cli-args entry plist)))
    (should (equal (last args 2) '("-i" "hello")))))

(ert-deftest lzy-org-agent-initial-prompt-retries-saved-child ()
  (lzy-org-agent--with-temp-org
      "* AGNT Remote :AGENT:
:PROPERTIES:
:AGENT_TYPE: copilot
:AGENT_CWD: /tmp
:END:
** Initial :IgnoreOnTodoSidebar:
First prompt edited before SSH dropped
"
    (should (equal (lzy/org-agent--initial-prompt-default
                    (lzy/org-agent--at-point))
                   "First prompt edited before SSH dropped"))))

(provide 'test-initial-prompt)

(defmacro lzy-org-agent-test--with-agent-capture (launched &rest body)
  "Run BODY with an agent capture template targeting a temp file.
Launches are recorded in LAUNCHED (a symbol bound to a list) instead of
started."
  (declare (indent 1))
  `(let* ((tmp (make-temp-file "lzy-org-agent-capture-" nil ".org"))
          (,launched nil)
          (org-todo-keywords '((sequence "AGNT(g)" "INPT(p)" "|" "DONE")))
          (org-capture-templates
           `(("c" "Coding agent" entry (file ,tmp)
              (function lzy/org-agent--capture-template-string))))
          (lzy/org-agent--launch-after-capture nil))
     (unwind-protect
         (cl-letf (((symbol-function 'lzy/org-agent--prompt-for-properties)
                    (lambda (&rest _)
                      (list :type "copilot" :cwd temporary-file-directory)))
                   ((symbol-function 'lzy/org-agent--resolve-binary)
                    (lambda (_) "sh"))
                   ((symbol-function 'lzy/org-agent--read-initial-prompt)
                    (lambda (_) (error "Preview must not be shown")))
                   ((symbol-function 'lzy/org-agent--auto-clock-in)
                    (lambda (_) (error "Must not clock in")))
                   ((symbol-function 'lzy/org-agent--launch)
                    (lambda (plist) (push plist ,launched))))
           ,@body)
       (when-let* ((b (find-buffer-visiting tmp)))
         (with-current-buffer b (set-buffer-modified-p nil))
         (kill-buffer b))
       (delete-file tmp))))

(ert-deftest lzy-org-agent-capture-starts-session-in-background ()
  (lzy-org-agent-test--with-agent-capture launched
    (let ((windows (window-list)))
      (org-capture nil "c")
      (insert "Fix the flaky test")
      (org-capture-finalize)
      (should (= (length launched) 1))
      (let ((plist (car launched)))
        (should (plist-get plist :background))
        (should (equal (plist-get plist :initial-prompt) "Fix the flaky test"))
        (should (equal (plist-get plist :buffer-name)
                       "*agent:copilot:Fix the flaky test*"))
        (should-not (get-buffer-window (plist-get plist :buffer-name) t)))
      (should (equal (window-list) windows))
      (should-not lzy/org-agent--launch-after-capture)
      (when-let* ((b (get-buffer "*agent:copilot:Fix the flaky test*")))
        (kill-buffer b)))))

(ert-deftest lzy-org-agent-capture-abort-does-not-start-session ()
  (lzy-org-agent-test--with-agent-capture launched
    (org-capture nil "c")
    (insert "Never mind")
    (org-capture-kill)
    (should-not launched)
    (should-not lzy/org-agent--launch-after-capture)))
