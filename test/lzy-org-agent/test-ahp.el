;;; test-ahp.el -*- lexical-binding: t -*-
(require 'ert)
(require 'org)
(require 'eat)
(require 'lzy-org-agent)

(defconst lzy-org-agent-test--ahp-entry
  (cdr (assq 'copilot-ahp lzy/org-agent-types)))

(ert-deftest lzy-org-agent-ahp-fresh-args-match-copilot-approval-and-model ()
  (let ((args (lzy/org-agent--build-cli-args
               lzy-org-agent-test--ahp-entry
               (list :ahp-env "env-1" :log-dir "/tmp/logs"
                     :initial-prompt "do the thing"))))
    (should (equal (seq-take args 5)
                   '("--experimental" "--environment" "env-1"
                     "--log-dir" "/tmp/logs")))
    (should (equal (nthcdr 5 args) lzy/org-agent--copilot-flags))
    ;; The prompt is typed after `/model', never passed on the command line.
    (should-not (member "do the thing" args))))

(ert-deftest lzy-org-agent-ahp-resume-args ()
  (let ((args (lzy/org-agent--build-cli-args
               lzy-org-agent-test--ahp-entry
               (list :ahp-env "env-1" :session-id "abc" :initialized t))))
    (should (equal (seq-take args 5)
                   '("--experimental" "--environment" "env-1"
                     "--resume" "abc")))
    (should-not (member "--log-dir" args))))

(ert-deftest lzy-org-agent-ahp-missing-environment-errors ()
  (should-error (lzy/org-agent--build-cli-args
                 lzy-org-agent-test--ahp-entry (list :log-dir "/tmp/logs"))
                :type 'user-error))

(ert-deftest lzy-org-agent-ahp-session-id-from-client-log ()
  (let ((dir (make-temp-file "lzy-ahp-test" t)))
    (unwind-protect
        (progn
          (should-not (lzy/org-agent--ahp-session-from-logs dir))
          (with-temp-file (expand-file-name "process-1-2.log" dir)
            (insert "2026-11-17T23:09:04.712Z [INFO] [rust:ahp_relay::relay_runtime] "
                    "relay createSession {\"uri\":\"ahp-session:/4ca9d6a0-5014-4e00-9d80-8642d43e7f9e\"}\n"))
          (should (equal (lzy/org-agent--ahp-session-from-logs dir)
                         "4ca9d6a0-5014-4e00-9d80-8642d43e7f9e"))
          (should-not (lzy/org-agent--ahp-model-set-p
                       dir "4ca9d6a0-5014-4e00-9d80-8642d43e7f9e" "claude-opus-5.5"))
          (with-temp-file (expand-file-name "process-1-2.log" dir)
            (insert "relay updated draft model {\"uri\":\"ahp-session:/4ca9d6a0-5014-4e00-9d80-8642d43e7f9e\",\"model\":\"claude-opus-5.5\"}\n"))
          (should (lzy/org-agent--ahp-model-set-p
                   dir "4ca9d6a0-5014-4e00-9d80-8642d43e7f9e" "claude-opus-5.5")))
      (delete-directory dir t))))

(ert-deftest lzy-org-agent-ahp-post-launch-records-id-then-model-then-prompt ()
  (let ((dir (make-temp-file "lzy-ahp-test" t))
        (term-buf (generate-new-buffer "*agent:copilot-ahp:test*"))
        timers sent)
    (unwind-protect
        (with-temp-buffer
          (org-mode)
          (insert "* AGNT Task :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: copilot-ahp\n:END:\n")
          (goto-char (point-min))
          (with-temp-file (expand-file-name "process-1-2.log" dir)
            (insert "relay createSession {\"uri\":\"ahp-session:/11111111-2222-3333-4444-555555555555\"}\n"
                    (format "relay updated draft model {\"uri\":\"ahp-session:/11111111-2222-3333-4444-555555555555\",\"model\":\"%s\"}\n"
                            (lzy/org-agent--copilot-model))))
          (with-current-buffer term-buf (insert "\n remote C:/src\n"))
          (cl-letf (((symbol-function 'run-at-time)
                     (lambda (_secs _repeat fn &rest args)
                       (setq timers (append timers (list (cons fn args))))))
                    ((symbol-function 'process-live-p) (lambda (_) t))
                    ((symbol-function 'lzy/org-agent--term-submit)
                     (lambda (_buf text &optional then)
                       (push text sent)
                       (when then (funcall then)))))
            (lzy/org-agent--ahp-post-launch
             (list :log-dir dir :buffer-name (buffer-name term-buf)
                   :marker (point-marker) :initial-prompt "fix it"))
            (while timers
              (let ((timer (pop timers)))
                (apply (car timer) (cdr timer)))))
          (should (equal (org-entry-get (point) "AGENT_SESSION_ID")
                         "11111111-2222-3333-4444-555555555555"))
          (should (equal (reverse sent)
                         (list (concat "/model " (lzy/org-agent--copilot-model))
                               "fix it"))))
      (kill-buffer term-buf)
      (delete-directory dir t))))

(ert-deftest lzy-org-agent-ahp-post-launch-skips-resume ()
  (let (scheduled)
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (&rest _) (setq scheduled t))))
      (lzy/org-agent--ahp-post-launch (list :buffer-name "*x*")))
    (should-not scheduled)))

(ert-deftest lzy-org-agent-ahp-env-is-cached-per-host ()
  (let ((lzy/org-agent--ahp-envs (make-hash-table :test #'equal))
        (lookups 0))
    (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
               (lambda (_host) 'powershell))
              ((symbol-function 'lzy/org-agent--remote-call)
               (lambda (_host _cmd &optional _input)
                 (cl-incf lookups)
                 "registered with Mission Control {\"env_id\":\"29ca71ae-1982-4e30-8679-cb8301b80f85\"")))
      (should (equal (lzy/org-agent--ahp-env "devbox-host")
                     "29ca71ae-1982-4e30-8679-cb8301b80f85"))
      (lzy/org-agent--ahp-env "devbox-host")
      (should (= lookups 1))
      (lzy/org-agent--ahp-env "devbox-host" t)
      (should (= lookups 2)))))

(ert-deftest lzy-org-agent-ahp-env-lookup-without-registration-errors ()
  (let ((lzy/org-agent--ahp-envs (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'lzy/org-agent--remote-platform)
               (lambda (_host) 'posix))
              ((symbol-function 'lzy/org-agent--remote-call)
               (lambda (&rest _) "")))
      (should-error (lzy/org-agent--ahp-env "devbox-host") :type 'user-error))))

(defun lzy-org-agent-test--ahp-exit (buffer-text new-env plist)
  "Run the exit handler on a failed client whose screen shows BUFFER-TEXT.
The SSH lookup returns NEW-ENV.  Return the plist passed to a relaunch."
  (let ((buf (generate-new-buffer "*agent:copilot-ahp:exit*"))
        relaunched)
    (unwind-protect
        (progn
          (with-current-buffer buf (insert buffer-text))
          (cl-letf (((symbol-function 'process-status) (lambda (_) 'exit))
                    ((symbol-function 'process-exit-status) (lambda (_) 1))
                    ((symbol-function 'process-buffer) (lambda (_) buf))
                    ((symbol-function 'lzy/org-agent--ahp-env)
                     (lambda (_host &optional _refresh) new-env))
                    ((symbol-function 'lzy/org-agent--launch)
                     (lambda (p) (setq relaunched p))))
            (lzy/org-agent--ahp-handle-exit 'proc plist)))
      (kill-buffer buf))
    relaunched))

(ert-deftest lzy-org-agent-ahp-invalid-env-relaunches-once-with-new-id ()
  (let* ((gone "Error: Environment 'old' no longer exists. It may have been deleted or expired.")
         (plist (list :ahp-host "devbox-host" :ahp-env "old"))
         (retry (lzy-org-agent-test--ahp-exit gone "new" plist)))
    (should (equal (plist-get retry :ahp-env) "new"))
    (should (plist-get retry :ahp-retried))
    ;; A relaunch that fails the same way is not retried again.
    (should-not (lzy-org-agent-test--ahp-exit gone "newer" retry))
    ;; Nothing to retry when the host still reports the same ID.
    (should-not (lzy-org-agent-test--ahp-exit gone "old" plist))
    ;; Other failures are left alone.
    (should-not (lzy-org-agent-test--ahp-exit "Error: something else" "new" plist))))

(defmacro lzy-org-agent-test--with-host-prompt (answers &rest body)
  "Run BODY answering `completing-read' with ANSWERS in order.
Each call's (PROMPT COLLECTION DEFAULT) is pushed onto `prompts';
`dirs-read' counts directory prompts.  The last-host file and the
port mapping point at temporary files."
  (declare (indent 1))
  `(let* ((tmp (make-temp-file "lzy-ahp-prompt" t))
          (lzy/org-agent-ahp-last-host-file (expand-file-name "last" tmp))
          (lzy/org-agent-ahp-port-mapping-file (expand-file-name "map.json" tmp))
          (answers ,answers)
          prompts (dirs-read 0))
     (unwind-protect
         (progn
           (with-temp-file lzy/org-agent-ahp-port-mapping-file
             (insert "{\"west-du\": {}, \"host\": {}}"))
           (cl-letf (((symbol-function 'completing-read)
                      (lambda (prompt collection &optional _pred _req _init _hist def &rest _)
                        (push (list prompt collection def) prompts)
                        (pop answers)))
                     ((symbol-function 'read-directory-name)
                      (lambda (&rest _) (cl-incf dirs-read) "/tmp/repo/")))
             ,@body))
       (delete-directory tmp t))))

(ert-deftest lzy-org-agent-ahp-prompt-devbox-makes-ahp-item-without-cwd ()
  (lzy-org-agent-test--with-host-prompt '("copilot" "devbox-host")
    (should (equal (lzy/org-agent--prompt-for-properties)
                   '(:type "copilot-ahp" :cwd nil :ahp-host "devbox-host")))
    (should (= dirs-read 0))
    ;; Devboxes from the port mapping are offered after "local".
    (should (equal (nth 1 (car prompts))
                   '("local" "devbox-host" "devbox-west-du")))
    (should (equal (lzy/org-agent--ahp-last-host) "devbox-host"))))

(ert-deftest lzy-org-agent-ahp-prompt-local-keeps-copilot-and-reads-cwd ()
  (lzy-org-agent-test--with-host-prompt '("copilot" "local")
    (should (equal (lzy/org-agent--prompt-for-properties)
                   '(:type "copilot" :cwd "/tmp/repo" :ahp-host nil)))
    (should (= dirs-read 1))))

(ert-deftest lzy-org-agent-ahp-prompt-defaults-to-last-host ()
  (lzy-org-agent-test--with-host-prompt '("copilot" "devbox-west-du"
                                          "copilot" "local")
    ;; Nothing picked yet: "local".
    (lzy/org-agent--prompt-for-properties)
    (should (equal (nth 2 (car prompts)) "local"))
    (lzy/org-agent--prompt-for-properties)
    (should (equal (nth 2 (car prompts)) "devbox-west-du"))))

(ert-deftest lzy-org-agent-ahp-prompt-skipped-for-other-types-and-ssh-hosts ()
  (lzy-org-agent-test--with-host-prompt '("claude")
    (lzy/org-agent--prompt-for-properties)
    (should (= (length prompts) 1)))
  (lzy-org-agent-test--with-host-prompt '("copilot")
    (cl-letf (((symbol-function 'lzy/org-agent--read-remote-cwd)
               (lambda (&rest _) "/srv/repo")))
      (should (equal (plist-get (lzy/org-agent--prompt-for-properties
                                 nil nil "devbox")
                                :type)
                     "copilot"))
      (should (= (length prompts) 1)))))

(ert-deftest lzy-org-agent-ahp-capture-template-writes-host-not-cwd ()
  (cl-letf (((symbol-function 'lzy/org-agent--prompt-for-properties)
             (lambda (&rest _)
               '(:type "copilot-ahp" :cwd nil :ahp-host "devbox-host")))
            ((symbol-function 'lzy/org-agent--inherit-from-anchor)
             (lambda (_) nil)))
    (let ((template (lzy/org-agent--capture-template-string)))
      (setq lzy/org-agent--launch-after-capture nil)
      (should (string-match-p ":AGENT_TYPE: copilot-ahp\n" template))
      (should (string-match-p ":AGENT_AHP_HOST: devbox-host\n" template))
      (should-not (string-match-p "AGENT_CWD\\|AGENT_SESSION_ID" template)))))
