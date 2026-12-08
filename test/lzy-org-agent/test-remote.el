;;; test-remote.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'eat)
(require 'lzy-org-agent)

(defmacro lzy-org-agent--with-remote-item (properties &rest body)
  "Run BODY at an agent heading whose drawer contains PROPERTIES."
  (declare (indent 1))
  `(with-temp-buffer
     (let ((org-todo-keywords '((sequence "AGNT" "INPT" "|" "DONE"))))
       (org-mode)
       (insert "* AGNT Remote :AGENT:\n:PROPERTIES:\n"
               ,properties ":END:\n")
       (goto-char (point-min))
       ,@body)))

(ert-deftest lzy-org-agent-remote-resolves-host-and-native-cwd ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/a repo\n"
    (let ((plist (lzy/org-agent--at-point)))
      (should (equal (plist-get plist :host) "devbox"))
      (should (equal (plist-get plist :cwd) "/srv/a repo")))))

(ert-deftest lzy-org-agent-remote-inherits-host ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n"
    (goto-char (point-max))
    (insert "** AGNT Child :AGENT:\n")
    (forward-line -1)
    (let ((plist (lzy/org-agent--at-point)))
      (should (equal (plist-get plist :host) "devbox"))
      (should (equal (plist-get plist :cwd) "/srv/repo")))))

(ert-deftest lzy-org-agent-remote-rejects-wrong-host-and-relative-cwd ()
  (should (equal (lzy/org-agent--remote-cwd "devbox"
                                            "/ssh:devbox:/srv/repo/")
                 "/srv/repo"))
  (should-error (lzy/org-agent--remote-cwd "devbox"
                                               "/ssh:other:/srv/repo/")
                :type 'user-error)
  (should-error (lzy/org-agent--remote-cwd "devbox" "repo")
                :type 'user-error)
  (should (equal (lzy/org-agent--remote-cwd "devbox" "C:\\src\\my repo\\")
                 "C:\\src\\my repo"))
  (should (equal (lzy/org-agent--remote-cwd "devbox" "D:/") "D:\\")))

(ert-deftest lzy-org-agent-remote-powershell-folder-is-typed ()
  (let (prompted)
    (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
               (lambda (_host) 'powershell))
              ((symbol-function 'read-directory-name)
               (lambda (&rest _) (error "TRAMP needs a POSIX shell")))
              ((symbol-function 'read-string)
               (lambda (_prompt default &rest _)
                 (setq prompted default)
                 "C:\\src\\repo")))
      (should (equal (lzy/org-agent--read-remote-cwd "devbox" "C:\\old")
                     "C:\\src\\repo"))
      (should (equal prompted "C:\\old")))))

(ert-deftest lzy-org-agent-remote-directory-picker-uses-tramp ()
  (let (initial)
    (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
               (lambda (_host) 'posix))
              ((symbol-function 'completing-read)
               (lambda (&rest _) "copilot"))
              ((symbol-function 'read-directory-name)
               (lambda (_prompt dir &rest _)
                 (setq initial dir)
                 "/ssh:devbox:/srv/repo/")))
      (should (equal (plist-get
                      (lzy/org-agent--prompt-for-properties
                       "copilot" "/srv/old" "devbox")
                      :cwd)
                     "/srv/repo"))
      (should (equal initial "/ssh:devbox:/srv/old/")))))

(ert-deftest lzy-org-agent-remote-open-prompts-for-missing-directory ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n:AGENT_INITIALIZED: t\n"
    (let ((origin (current-buffer))
          picked-cwd buffer)
      (unwind-protect
          (save-window-excursion
            (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
                       (lambda (_host) 'posix))
                      ((symbol-function 'read-directory-name)
                       (lambda (_prompt dir &rest _)
                         (should (equal dir "/ssh:devbox:/"))
                         "/ssh:devbox:/srv/new repo/"))
                      ((symbol-function 'lzy/org-agent--launch)
                       (lambda (plist)
                         (setq picked-cwd (plist-get plist :cwd))
                         (setq buffer (get-buffer-create
                                       (plist-get plist :buffer-name)))))
                      ((symbol-function 'org-clock-in)
                       (lambda (&rest _) nil)))
              (lzy/org-agent--open-at-heading)
              (should (equal picked-cwd "/srv/new repo"))
              (with-current-buffer origin
                (should (equal (org-entry-get (point) "AGENT_CWD")
                               "/srv/new repo")))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest lzy-org-agent-remote-reconnect-skips-initial-prompt ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n"
    (let ((origin (current-buffer))
          initialized buffer)
      (unwind-protect
          (save-window-excursion
            (cl-letf (((symbol-function 'lzy/org-agent--remote-check)
                       (lambda (&rest _) t))
                      ((symbol-function 'lzy/org-agent--read-initial-prompt)
                       (lambda (&rest _)
                         (error "Reattach should not prompt")))
                      ((symbol-function 'lzy/org-agent--launch)
                       (lambda (plist)
                         (setq initialized (plist-get plist :initialized))
                         (setq buffer (get-buffer-create
                                       (plist-get plist :buffer-name)))))
                      ((symbol-function 'org-clock-in)
                       (lambda (&rest _) nil)))
              (lzy/org-agent--open-at-heading)
              (should initialized)
              (with-current-buffer origin
                (should (equal (org-entry-get (point) "AGENT_INITIALIZED")
                               "t")))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest lzy-org-agent-remote-rejects-buffer-from-other-host ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n:AGENT_INITIALIZED: t\n"
    (let ((buffer (get-buffer-create "*agent:copilot:Remote*")))
      (unwind-protect
          (progn
            (with-current-buffer buffer
              (setq major-mode 'eat-mode)
              (setq lzy/org-agent--connected-session
                    '("other-host" . "different-session")))
            (cl-letf (((symbol-function 'get-buffer-process)
                       (lambda (&rest _) 'mock-process))
                      ((symbol-function 'process-live-p)
                       (lambda (&rest _) t)))
              (should-error (lzy/org-agent--open-at-heading)
                            :type 'user-error)))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest lzy-org-agent-remote-capture-preserves-inherited-host ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n"
    (let ((lzy/--agenda-capture-anchor (point-marker))
          prompt-args)
      (cl-letf (((symbol-function 'lzy/org-agent--prompt-for-properties)
                 (lambda (&rest args)
                   (setq prompt-args args)
                   '(:type "copilot" :cwd "/srv/repo")))
                ((symbol-function 'lzy/org-agent--capture-uuid)
                 (lambda () "new-session-id")))
        (let ((template (lzy/org-agent--capture-template-string)))
          (should (equal prompt-args '("copilot" "/srv/repo" "devbox")))
          (should (string-match-p ":AGENT_HOST: devbox" template)))))))

(ert-deftest lzy-org-agent-remote-ssh-errors-are-reported ()
  (cl-letf (((symbol-function 'executable-find)
             (lambda (_name) "/usr/bin/ssh"))
            ((symbol-function 'call-process)
             (lambda (_program _infile destination _display &rest _args)
               (with-current-buffer (car destination)
                 (insert "Permission denied"))
               255)))
    (should-error (lzy/org-agent--remote-call "devbox" "echo ok")
                  :type 'user-error)))

(ert-deftest lzy-org-agent-remote-check-creates-only-if-missing ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/a repo\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n"
    (let ((plist (plist-put (lzy/org-agent--at-point)
                            :initial-prompt "hello; /tmp/strange path"))
          scripts)
      (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
                 (lambda (_host) 'posix))
                ((symbol-function 'lzy/org-agent--remote-call)
                 (lambda (_host script &optional _input)
                   (push script scripts)
                   (if (string-match-p "tmux new-session" script)
                       "LZY-CREATED"
                     "LZY-READY"))))
        (should-not (lzy/org-agent--remote-check plist))
        (should-not (lzy/org-agent--remote-check plist t))
        (should (string-match-p "tmux new-session" (car scripts)))
        (should (string-match-p "copilot" (car scripts)))
        (should-not (string-match-p "agency" (car scripts)))
        (should (string-match-p "AGENT_CWD\\|/srv/" (car scripts)))))))

(ert-deftest lzy-org-agent-remote-check-reuses-live-session ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n"
    (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
               (lambda (_host) 'posix))
              ((symbol-function 'lzy/org-agent--remote-call)
               (lambda (_host _script &optional _input) "LZY-EXISTS")))
      (should (lzy/org-agent--remote-check (lzy/org-agent--at-point) t)))))

(ert-deftest lzy-org-agent-remote-detects-login-shell ()
  (dolist (case '(("LZYPOSIXbash" . posix)
                  ("LZYPOSIX" . powershell)
                  ("banner\nLZYPOSIX" . powershell)))
    (let ((lzy/org-agent--remote-platforms (make-hash-table :test #'equal))
          (calls 0))
      (cl-letf (((symbol-function 'lzy/org-agent--remote-call)
                 (lambda (_host _script &optional _input)
                   (setq calls (1+ calls))
                   (car case))))
        (should (eq (lzy/org-agent--remote-platform "h") (cdr case)))
        (should (eq (lzy/org-agent--remote-platform "h") (cdr case)))
        (should (= calls 1)))))
  (let ((lzy/org-agent--remote-platforms (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'lzy/org-agent--remote-call)
               (lambda (&rest _) "LZYPOSIX$0")))
      (should-error (lzy/org-agent--remote-platform "h") :type 'user-error))))

(ert-deftest lzy-org-agent-remote-powershell-start-uses-shared-psmux ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: C:\\src\\my repo\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n"
    (let* ((prompt "say \"hi\" to ‘me’\nline 2")
           (plist (plist-put (lzy/org-agent--at-point)
                             :initial-prompt prompt))
           sent)
      (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
                 (lambda (_host) 'powershell))
                ((symbol-function 'lzy/org-agent--remote-call)
                 (lambda (_host command &optional input)
                   (setq sent (list command input))
                   "LZY-CREATED")))
        (should-not (lzy/org-agent--remote-check plist t))
        (should (equal (car sent) lzy/org-agent--ps-decoder))
        (let* ((script (decode-coding-string
                        (base64-decode-string (cadr sent)) 'utf-8))
               (launcher
                (and (string-match "WriteAllText($launcher, (D '\\([^']+\\)')"
                                   script)
                     (decode-coding-string
                      (base64-decode-string (match-string 1 script)) 'utf-8)))
               (literals nil)
               (pos 0))
          (should (string-match-p "-L shared new-session -d -s \\$name pwsh.exe"
                                  script))
          (should (string-match-p "Win32_Process" script))
          (should launcher)
          (while (string-match "(D '\\([^']*\\)')" launcher pos)
            (push (decode-coding-string
                   (base64-decode-string (match-string 1 launcher)) 'utf-8)
                  literals)
            (setq pos (match-end 0)))
          (should (member "C:\\src\\my repo" literals))
          (should (member prompt literals))
          (should (member "copilot" literals))
          (should-not (member "agency" literals)))))))

(ert-deftest lzy-org-agent-remote-powershell-attach-uses-psmux ()
  (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
             (lambda (_host) 'powershell)))
    (should (string-prefix-p
             "psmux -L shared attach-session -t '=lzy-agent-"
             (lzy/org-agent--remote-attach-command
              '(:host "devbox" :session-id "sid"))))))

(ert-deftest lzy-org-agent-remote-tmux-survives-transport-exit ()
  (skip-unless (executable-find "tmux"))
  (let* ((root (make-temp-file (expand-file-name "lzy-tmux-" "/tmp") t))
         (socket-dir (expand-file-name "sockets" root))
         (cwd (expand-file-name "repo with spaces; and quotes'" root))
         (binary (expand-file-name "fake copilot" root))
         (pid-file (expand-file-name "agent.pid" root))
         (plist (list :type 'copilot :host "test-host" :cwd cwd
                      :cmd binary :session-id (org-id-uuid)
                      :initialized nil)))
    (unwind-protect
        (progn
          (make-directory socket-dir)
          (make-directory cwd)
          (with-temp-file binary
            (insert "#!/bin/sh\n"
                    "echo $$ > " (shell-quote-argument pid-file) "\n"
                    "exec sleep 60\n"))
          (set-file-modes binary #o755)
          (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
                     (lambda (_host) 'posix))
                    ((symbol-function 'lzy/org-agent--remote-call)
                     (lambda (_host script &optional _input)
                       (with-temp-buffer
                         (let* ((process-environment
                                 (cons (concat "TMUX_TMPDIR=" socket-dir)
                                       process-environment))
                                (status (call-process "/bin/sh" nil
                                                      (list (current-buffer) t)
                                                      nil "-c" script))
                                (output (string-trim (buffer-string))))
                           (unless (equal status 0)
                             (error "Simulated SSH failed: %s (%s)"
                                    output status))
                           output)))))
            (should-not (lzy/org-agent--remote-check plist t))
            (let ((deadline (+ (float-time) 3)))
              (while (and (not (file-exists-p pid-file))
                          (< (float-time) deadline))
                (sleep-for 0.05)))
            (should (file-exists-p pid-file))
            (let ((pid (with-temp-buffer
                         (insert-file-contents pid-file)
                         (buffer-string))))
              (should (lzy/org-agent--remote-check plist t))
              (should (equal pid
                             (with-temp-buffer
                               (insert-file-contents pid-file)
                               (buffer-string))))
              (should (lzy/org-agent--remote-stop plist))
              (should-not (lzy/org-agent--remote-check plist)))))
      (let ((process-environment (cons (concat "TMUX_TMPDIR=" socket-dir)
                                       process-environment)))
        (call-process "tmux" nil nil nil "kill-session" "-t"
                      (concat "=" (lzy/org-agent--remote-session-name plist))))
      (delete-directory root t))))

(ert-deftest lzy-org-agent-remote-attach-uses-local-ssh ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n:AGENT_INITIALIZED: t\n"
    (let ((plist (lzy/org-agent--at-point))
          called
          buffer)
      (unwind-protect
          (cl-letf (((symbol-function 'lzy/org-agent--remote-check)
                     (lambda (&rest _) nil))
                    ((symbol-function 'lzy/org-agent--remote-platform)
                     (lambda (_host) 'posix))
                    ((symbol-function 'eat-mode)
                     (lambda () (setq major-mode 'eat-mode)))
                    ((symbol-function 'eat-exec)
                     (lambda (buf _name program _startfile args)
                       (setq called (list program args default-directory))
                       buf)))
            (setq buffer (lzy/org-agent--launch plist))
            (should (equal (nth 2 called) user-emacs-directory))
            (should (equal (nth 1 (nth 1 called)) "--"))
            (should (equal (nth 2 (nth 1 called)) "devbox"))
            (should (string-match-p
                     "tmux attach-session"
                     (nth 3 (nth 1 called))))
            (should (eq (buffer-local-value 'eat-line-input-send-function
                                            buffer)
                        #'lzy/org-agent--line-send)))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (let ((kill-buffer-query-functions nil))
              (kill-buffer buffer))))))))

(ert-deftest lzy-org-agent-remote-line-send-submits-after-delay ()
  (with-temp-buffer
    (insert "fix it\nplease\n")
    (let ((eat-terminal 'term)
          (lzy/org-agent-line-submit-delay 0.3)
          sent timer)
      (cl-letf (((symbol-function 'eat-term-send-string)
                 (lambda (_term s) (push s sent)))
                ((symbol-function 'eat-term-end) (lambda (_term) (point-max)))
                ((symbol-function 'run-at-time)
                 (lambda (secs _repeat fn) (setq timer (cons secs fn)))))
        (lzy/org-agent--line-send)
        (should (equal sent '("fix it\nplease")))
        (should (equal (car timer) 0.3))
        (funcall (cdr timer))
        (should (equal sent '("\r" "fix it\nplease")))))))

(ert-deftest lzy-org-agent-term-submit-sends-from-agent-buffer ()
  (let ((agent (generate-new-buffer "*agent:test*"))
        sent-from timer)
    (unwind-protect
        (progn
          (with-current-buffer agent (setq-local eat-terminal 'term))
          (cl-letf (((symbol-function 'eat-term-send-string)
                     (lambda (_term _s) (push (current-buffer) sent-from)))
                    ((symbol-function 'run-at-time)
                     (lambda (_secs _repeat fn) (setq timer fn))))
            (with-temp-buffer
              (lzy/org-agent--term-submit agent "/model x")
              (funcall timer)))
          (should (equal sent-from (list agent agent))))
      (kill-buffer agent))))

(ert-deftest lzy-org-agent-remote-rejects-unsupported-agents ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: codex\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n"
    (should-error (lzy/org-agent--open-at-heading) :type 'user-error)
    (should-error (lzy/org-agent--remote-check
                   (lzy/org-agent--at-point) t)
                  :type 'user-error)))

(ert-deftest lzy-org-agent-remote-kill-stops-host-session ()
  (lzy-org-agent--with-remote-item
      ":AGENT_TYPE: copilot\n:AGENT_HOST: devbox\n:AGENT_CWD: /srv/repo\n:AGENT_SESSION_ID: 00000000-0000-4000-8000-000000000000\n"
    (let* ((plist (lzy/org-agent--at-point))
           (buffer (get-buffer-create (plist-get plist :buffer-name)))
           stopped)
      (unwind-protect
          (cl-letf (((symbol-function 'lzy/org-agent--remote-stop)
                     (lambda (_plist) (setq stopped t))))
            (should (lzy/org-agent--kill-session plist))
            (should stopped)
            (should-not (buffer-live-p buffer)))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(provide 'test-remote)
;;; test-remote.el ends here
