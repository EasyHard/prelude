;;; test-hc-status.el -*- lexical-binding: t -*-
(require 'ert)
(require 'cl-lib)
(require 'lzy-org-agent)

(defmacro lzy-org-agent-test--with-hc-state (applied &rest body)
  "Run BODY with fresh hc tables; APPLIED collects (ID KEYWORD) applies.
Settling timers fire at once."
  (declare (indent 1))
  `(let ((lzy/org-agent--hc-sessions (make-hash-table :test #'equal))
         (lzy/org-agent--hc-reported (make-hash-table :test #'equal))
         (lzy/org-agent--hc-pending (make-hash-table :test #'equal))
         (,applied nil))
     (cl-letf (((symbol-function 'lzy/org-agent--hc-apply)
                (lambda (id kw) (push (list id kw) ,applied)))
               ((symbol-function 'run-at-time)
                (lambda (_secs _repeat fn &rest args) (apply fn args) nil)))
       ,@body)))

(defun lzy-org-agent-test--hc-line (json)
  (json-parse-string json :object-type 'alist :array-type 'list
                     :null-object nil))

(ert-deftest lzy-org-agent-hc-keyword-mapping ()
  (should (equal (lzy/org-agent--hc-keyword '((state . "working"))) "AGNT"))
  (dolist (s '("idle" "done" "blocked" "error"))
    (should (equal (lzy/org-agent--hc-keyword `((state . ,s))) "INPT")))
  (should-not (lzy/org-agent--hc-keyword nil)))

(ert-deftest lzy-org-agent-hc-snapshot-applies-labelled-live-terminals ()
  (lzy-org-agent-test--with-hc-state applied
    (lzy/org-agent--hc-handle
     (lzy-org-agent-test--hc-line
      (concat "{\"seq\":1,\"terminals\":["
              "{\"address\":\"t1\",\"state\":\"live\",\"labels\":{\"org_session\":\"s1\"},"
              "\"status\":{\"app\":\"copilot\",\"state\":\"working\"}},"
              "{\"address\":\"box/t2\",\"state\":\"live\",\"labels\":{\"org_session\":\"s2\"},"
              "\"status\":{\"app\":\"copilot\",\"state\":\"done\"}},"
              "{\"address\":\"t3\",\"state\":\"finished\",\"labels\":{\"org_session\":\"s3\"},"
              "\"status\":{\"state\":\"working\"}},"
              "{\"address\":\"t4\",\"state\":\"live\",\"labels\":{},"
              "\"status\":{\"state\":\"working\"}}]}")))
    (should (equal (reverse applied) '(("s1" "AGNT") ("s2" "INPT"))))
    (should (gethash "s1" lzy/org-agent--hc-reported))
    (should-not (gethash "s3" lzy/org-agent--hc-reported))
    (should (equal (gethash "box/t2" lzy/org-agent--hc-sessions) "s2"))))

(ert-deftest lzy-org-agent-hc-status-events-follow-created-label ()
  (lzy-org-agent-test--with-hc-state applied
    (dolist (line
             '("{\"method\":\"event\",\"params\":{\"terminal\":\"t9\",\"type\":\"created\",\"data\":{\"address\":\"t9\",\"labels\":{\"org_session\":\"s9\"},\"status\":null}}}"
               "{\"method\":\"event\",\"params\":{\"terminal\":\"t9\",\"type\":\"status\",\"data\":{\"status\":{\"state\":\"working\"}}}}"
               "{\"method\":\"event\",\"params\":{\"terminal\":\"t9\",\"type\":\"status\",\"data\":{\"status\":{\"state\":\"blocked\",\"kind\":\"permission\"}}}}"
               "{\"method\":\"event\",\"params\":{\"terminal\":\"t9\",\"type\":\"status\",\"data\":{\"status\":null}}}"
               "{\"method\":\"event\",\"params\":{\"terminal\":\"t5\",\"type\":\"status\",\"data\":{\"status\":{\"state\":\"working\"}}}}"))
      (lzy/org-agent--hc-handle (lzy-org-agent-test--hc-line line)))
    (should (equal (reverse applied) '(("s9" "AGNT") ("s9" "INPT"))))
    (lzy/org-agent--hc-handle
     (lzy-org-agent-test--hc-line
      "{\"method\":\"event\",\"params\":{\"terminal\":\"t9\",\"type\":\"finished\",\"data\":{\"exit_code\":0}}}"))
    (should-not (gethash "t9" lzy/org-agent--hc-sessions))
    (should-not (gethash "s9" lzy/org-agent--hc-reported))))

(ert-deftest lzy-org-agent-hc-working-cancels-settling-input ()
  (let ((lzy/org-agent--hc-reported (make-hash-table :test #'equal))
        (lzy/org-agent--hc-pending (make-hash-table :test #'equal))
        (applied nil)
        (lzy/org-agent-hc-settle-seconds 60))
    (cl-letf (((symbol-function 'lzy/org-agent--hc-apply)
               (lambda (id kw) (push (list id kw) applied))))
      (lzy/org-agent--hc-set-state "s1" "INPT")
      (should (timerp (gethash "s1" lzy/org-agent--hc-pending)))
      (lzy/org-agent--hc-set-state "s1" "AGNT")
      (should-not (gethash "s1" lzy/org-agent--hc-pending))
      (should (equal applied '(("s1" "AGNT")))))))

(ert-deftest lzy-org-agent-hc-filter-handles-split-lines ()
  (let ((proc (start-process "lzy-test-cat" nil "cat"))
        (seen nil))
    (unwind-protect
        (cl-letf (((symbol-function 'lzy/org-agent--hc-handle)
                   (lambda (m) (push (alist-get 'seq m) seen))))
          (lzy/org-agent--hc-events-filter proc "{\"seq\":1}\n{\"se")
          (lzy/org-agent--hc-events-filter proc "q\":2}\n")
          (should (equal (reverse seen) '(1 2))))
      (delete-process proc))))

(ert-deftest lzy-org-agent-hc-apply-only-touches-agnt-inpt ()
  (with-temp-buffer
    (org-mode)
    (insert "* DONE task :AGENT:\n:PROPERTIES:\n:AGENT_SESSION_ID: s1\n:END:\n")
    (let ((marker (copy-marker (point-min)))
          (applied nil))
      (cl-letf (((symbol-function 'lzy/org-agent--marker-for-session)
                 (lambda (_) marker))
                ((symbol-function 'lzy/org-agent--apply-state)
                 (lambda (id kw) (push (list id kw) applied))))
        (lzy/org-agent--hc-apply "s1" "INPT")
        (should-not applied)
        (goto-char (point-min))
        (let ((org-todo-keywords '((sequence "AGNT" "INPT" "|" "DONE"))))
          (org-mode)
          (org-todo "AGNT"))
        (lzy/org-agent--hc-apply "s1" "INPT")
        (should (equal applied '(("s1" "INPT"))))))))

(provide 'test-hc-status)
