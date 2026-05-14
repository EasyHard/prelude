;;; lzy-org-timezone-tests.el -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'lzy-org-timezone)

(ert-deftest lzy/org-tz--strip-no-token ()
  (should (equal (lzy/org-tz--strip "tomorrow 3pm")
                 '("tomorrow 3pm" . nil))))

(ert-deftest lzy/org-tz--strip-suffix ()
  (should (equal (lzy/org-tz--strip "tomorrow 3pm PT")
                 '("tomorrow 3pm" . "PT"))))

(ert-deftest lzy/org-tz--strip-prefix ()
  (should (equal (lzy/org-tz--strip "PT tomorrow 3pm")
                 '("tomorrow 3pm" . "PT"))))

(ert-deftest lzy/org-tz--strip-prefix-wins-over-suffix ()
  (should (equal (lzy/org-tz--strip "ET tomorrow 3pm PT")
                 '("tomorrow 3pm PT" . "ET"))))

(ert-deftest lzy/org-tz--strip-longest-first ()
  "PST must match as a single token, not as PT + trailing S."
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 PST")
                 '("2026-06-01 09:00" . "PST"))))

(ert-deftest lzy/org-tz--strip-utc-offset-positive ()
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 UTC+8")
                 '("2026-06-01 09:00" . "UTC+8"))))

(ert-deftest lzy/org-tz--strip-utc-offset-with-minutes ()
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 UTC+8:30")
                 '("2026-06-01 09:00" . "UTC+8:30"))))

(ert-deftest lzy/org-tz--strip-utc-offset-negative ()
  (should (equal (lzy/org-tz--strip "2026-06-01 09:00 UTC-5")
                 '("2026-06-01 09:00" . "UTC-5"))))

(ert-deftest lzy/org-tz--strip-whitespace-tolerant ()
  (should (equal (lzy/org-tz--strip "  tomorrow 3pm   PT  ")
                 '("tomorrow 3pm" . "PT"))))

(ert-deftest lzy/org-tz--strip-does-not-eat-non-token ()
  "Trailing 'PM' is not a TZ token; leave the string alone."
  (should (equal (lzy/org-tz--strip "tomorrow 3 PM")
                 '("tomorrow 3 PM" . nil))))

(ert-deftest lzy/org-tz--strip-token-must-be-whitespace-separated ()
  "A trailing PT glued to a word is not a token."
  (should (equal (lzy/org-tz--strip "appointmentPT")
                 '("appointmentPT" . nil))))

(ert-deftest lzy/org-tz--strip-is-case-sensitive ()
  "Lowercase token must NOT match. Docstring on lzy/org-tz-alist promises case-sensitive matching."
  (should (equal (lzy/org-tz--strip "tomorrow 3pm pt")
                 '("tomorrow 3pm pt" . nil)))
  (should (equal (lzy/org-tz--strip "tomorrow 3pm Pt")
                 '("tomorrow 3pm Pt" . nil))))

(ert-deftest lzy/org-tz--local-default-token-prefers-short-form ()
  "When system TZ matches an entry in the preference list, return the short form."
  (cl-letf (((symbol-function 'current-time-zone)
             (lambda (&optional _time _zone)
               '(-25200 "PDT"))))  ; matches PT (LA)
    (let ((lzy/org-tz-default-preference '("PT" "MT" "CT" "ET"))
          (lzy/org-tz-alist '(("PT" . "America/Los_Angeles")
                              ("PDT" . "America/Los_Angeles"))))
      (should (equal (lzy/org-tz--local-default-token) "PT")))))

(ert-deftest lzy/org-tz--local-default-token-falls-back-to-utc-offset ()
  "When no preference matches, build a UTC+N token from the offset."
  (cl-letf (((symbol-function 'current-time-zone)
             (lambda (&optional _time _zone)
               '(32400 "JST"))))  ; +9, no JST in alist
    (let ((lzy/org-tz-default-preference '("PT" "MT" "CT" "ET"))
          (lzy/org-tz-alist '(("PT" . "America/Los_Angeles"))))
      (should (equal (lzy/org-tz--local-default-token) "UTC+9")))))

(ert-deftest lzy/org-tz--local-default-token-negative-offset ()
  (cl-letf (((symbol-function 'current-time-zone)
             (lambda (&optional _time _zone)
               '(-18000 "EST"))))
    (let ((lzy/org-tz-default-preference nil)
          (lzy/org-tz-alist nil))
      (should (equal (lzy/org-tz--local-default-token) "UTC-5")))))

(ert-deftest lzy/org-tz--advice-passthrough-when-inactive ()
  "When capture flag is nil, args are returned unchanged."
  (let ((lzy/org-tz--capture-active nil)
        (lzy/org-tz--captured nil))
    (should (equal (lzy/org-tz--filter-read-date-args
                    '("tomorrow 3pm PT" nil nil))
                   '("tomorrow 3pm PT" nil nil)))
    (should (null lzy/org-tz--captured))))

(ert-deftest lzy/org-tz--advice-strips-when-active ()
  (let ((lzy/org-tz--capture-active t)
        (lzy/org-tz--captured nil))
    (should (equal (lzy/org-tz--filter-read-date-args
                    '("tomorrow 3pm PT" nil nil))
                   '("tomorrow 3pm" nil nil)))
    (should (equal lzy/org-tz--captured "PT"))))

(ert-deftest lzy/org-tz--advice-respects-feature-disabled ()
  "When feature is disabled globally, advice is a no-op even if active flag is t."
  (let ((lzy/org-tz-feature-enabled nil)
        (lzy/org-tz--capture-active t)
        (lzy/org-tz--captured nil))
    (should (equal (lzy/org-tz--filter-read-date-args
                    '("tomorrow 3pm PT" nil nil))
                   '("tomorrow 3pm PT" nil nil)))
    (should (null lzy/org-tz--captured))))

(require 'org)

(defun lzy/org-tz--with-temp-org-buffer (body)
  "Run BODY inside a fresh org-mode buffer positioned on a TODO entry."
  (with-temp-buffer
    (let ((org-startup-folded nil))
      (org-mode)
      (insert "* TODO test item\n")
      (goto-char (point-min))
      (funcall body))))

(ert-deftest lzy/org-tz--schedule-writes-property-from-token ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled t))
       (org-schedule nil "2026-06-01 09:00 PT")
       (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT"))))))

(ert-deftest lzy/org-tz--schedule-writes-local-default-when-no-token ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (cl-letf (((symbol-function 'lzy/org-tz--local-default-token)
                (lambda () "PT")))
       (let ((lzy/org-tz-feature-enabled t))
         (org-schedule nil "2026-06-01 09:00")
         (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT")))))))

(ert-deftest lzy/org-tz--deadline-writes-deadline-tz ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled t))
       (org-deadline nil "2026-06-01 09:00 ET")
       (should (equal (org-entry-get nil "DEADLINE_TZ") "ET"))
       (should (null (org-entry-get nil "SCHEDULED_TZ")))))))

(ert-deftest lzy/org-tz--schedule-remove-deletes-property ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled t))
       (org-schedule nil "2026-06-01 09:00 PT")
       (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT"))
       (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
         (org-schedule '(4)))
       (should (null (org-entry-get nil "SCHEDULED_TZ")))))))

(ert-deftest lzy/org-tz--feature-disabled-skips-property-write ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled nil))
       (org-schedule nil "2026-06-01 09:00 PT")
       (should (null (org-entry-get nil "SCHEDULED_TZ")))))))

(ert-deftest lzy/org-tz--reschedule-without-token-overwrites-with-default ()
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (cl-letf (((symbol-function 'lzy/org-tz--local-default-token)
                (lambda () "PT")))
       (let ((lzy/org-tz-feature-enabled t))
         (org-schedule nil "2026-06-01 09:00 ET")
         (should (equal (org-entry-get nil "SCHEDULED_TZ") "ET"))
         (org-schedule nil "2026-06-02 09:00")
         (should (equal (org-entry-get nil "SCHEDULED_TZ") "PT")))))))

(ert-deftest lzy/org-tz--cookie-edit-preserves-existing-tz ()
  "Double C-u (warning-cookie edit) must not clobber SCHEDULED_TZ."
  (lzy/org-tz--with-temp-org-buffer
   (lambda ()
     (let ((lzy/org-tz-feature-enabled t))
       (org-schedule nil "2026-06-01 09:00 ET")
       (should (equal (org-entry-get nil "SCHEDULED_TZ") "ET"))
       ;; '(16) edits the warning cookie in place; it does NOT prompt for
       ;; a new date. The around advice must not overwrite SCHEDULED_TZ.
       (cl-letf (((symbol-function 'read-string)
                  (lambda (&rest _) "-1d")))
         (org-schedule '(16)))
       (should (equal (org-entry-get nil "SCHEDULED_TZ") "ET"))))))

(provide 'lzy-org-timezone-tests)
