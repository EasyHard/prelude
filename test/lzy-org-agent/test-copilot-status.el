;;; test-copilot-status.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defun lzy-org-agent-test--events (&rest specs)
  "Build an oldest-first event list from SPECS, return it newest first.
Each spec is TYPE or (TYPE TOOL-NAME CALL-ID)."
  (reverse
   (mapcar (lambda (s)
             (if (stringp s)
                 `((type . ,s) (data . nil))
               `((type . ,(nth 0 s))
                 (data . ((toolName . ,(nth 1 s)) (toolCallId . ,(nth 2 s)))))))
           specs)))

(ert-deftest lzy-org-agent-copilot-state-turn-end-is-input ()
  (should (equal (lzy/org-agent--copilot-state-from-events
                  (lzy-org-agent-test--events
                   "user.message" "assistant.turn_start" "assistant.message"
                   "assistant.turn_end" "session.usage_checkpoint"))
                 "INPT")))

(ert-deftest lzy-org-agent-copilot-state-working ()
  (should (equal (lzy/org-agent--copilot-state-from-events
                  (lzy-org-agent-test--events
                   "assistant.turn_end" "user.message" "assistant.turn_start"
                   "session.usage_record"))
                 "AGNT"))
  (should (equal (lzy/org-agent--copilot-state-from-events
                  (lzy-org-agent-test--events
                   "assistant.turn_end"
                   '("tool.execution_start" "bash" "t1")))
                 "AGNT"))
  ;; A tool finished but the model has not ended the turn yet.
  (should (equal (lzy/org-agent--copilot-state-from-events
                  (lzy-org-agent-test--events
                   "assistant.turn_end"
                   '("tool.execution_start" "bash" "t1")
                   '("tool.execution_complete" nil "t1")))
                 "AGNT")))

(ert-deftest lzy-org-agent-copilot-state-open-ask-user-is-input ()
  (should (equal (lzy/org-agent--copilot-state-from-events
                  (lzy-org-agent-test--events
                   "assistant.turn_start" "assistant.message"
                   '("tool.execution_start" "ask_user" "a1")))
                 "INPT"))
  (should (equal (lzy/org-agent--copilot-state-from-events
                  (lzy-org-agent-test--events
                   "assistant.turn_start"
                   '("tool.execution_start" "ask_user" "a1")
                   '("tool.execution_complete" nil "a1")))
                 "AGNT")))

(ert-deftest lzy-org-agent-copilot-state-shutdown-is-unknown ()
  (should-not (lzy/org-agent--copilot-state-from-events
               (lzy-org-agent-test--events
                "assistant.turn_end" "session.shutdown"))))

(ert-deftest lzy-org-agent-copilot-read-events-from-file ()
  (let ((f (make-temp-file "events" nil ".jsonl")))
    (unwind-protect
        (progn
          (with-temp-file f
            (insert "{\"type\":\"user.message\",\"data\":{}}\n"
                    "not json\n"
                    "{\"type\":\"assistant.turn_end\",\"data\":{}}\n"))
          (should (equal (mapcar (lambda (e) (alist-get 'type e))
                                 (lzy/org-agent--copilot-read-events f))
                         '("assistant.turn_end" "user.message")))
          (let ((lzy/org-agent--copilot-tail-bytes 50))
            (should (equal (mapcar (lambda (e) (alist-get 'type e))
                                   (lzy/org-agent--copilot-read-events f))
                           '("assistant.turn_end")))))
      (delete-file f))))

(ert-deftest lzy-org-agent-copilot-read-events-skips-partial-last-line ()
  "A line still being written (cut mid UTF-8 character) must be ignored."
  (let ((f (make-temp-file "events" nil ".jsonl")))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'no-conversion))
            (with-temp-file f
              (set-buffer-multibyte nil)
              (insert "{\"type\":\"assistant.turn_end\",\"data\":{}}\n"
                      "{\"type\":\"user.message\",\"data\":{\"c\":\"\342\200")))
          (should (equal (mapcar (lambda (e) (alist-get 'type e))
                                 (lzy/org-agent--copilot-read-events f))
                         '("assistant.turn_end"))))
      (delete-file f))))
