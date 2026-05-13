;;; lzy-org-timezone-tests.el -*- lexical-binding: t -*-

(require 'ert)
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

(provide 'lzy-org-timezone-tests)
