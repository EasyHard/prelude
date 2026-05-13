;;; lzy-org-timezone.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; Timezone support for org schedule/deadline input.
;; Parses a TZ token (PT, MT, UTC+N, etc.) from the start or end of the
;; user's input, strips it before org parses the timestamp, and persists
;; it as SCHEDULED_TZ / DEADLINE_TZ on the item.
;;
;; Entire feature is guarded by `lzy/org-tz-feature-enabled'.
;;;;;;;;;;;;;;;;;

;;; Code:

(require 'org)

(defgroup lzy/org-tz nil
  "Timezone support for org schedule/deadline."
  :group 'org)

(defvar lzy/org-tz-feature-enabled t
  "Master toggle for org timezone parsing and persistence.
When non-nil, parse TZ tokens from schedule/deadline input and persist
them as SCHEDULED_TZ / DEADLINE_TZ properties.  When nil, all advice
short-circuits to the original org behavior.")

(defvar lzy/org-tz-alist
  '(("PT"  . "America/Los_Angeles")
    ("PST" . "America/Los_Angeles")
    ("PDT" . "America/Los_Angeles")
    ("MT"  . "America/Denver")
    ("MST" . "America/Denver")
    ("MDT" . "America/Denver")
    ("CT"  . "America/Chicago")
    ("CST" . "America/Chicago")
    ("CDT" . "America/Chicago")
    ("ET"  . "America/New_York")
    ("EST" . "America/New_York")
    ("EDT" . "America/New_York")
    ("UTC" . "UTC")
    ("GMT" . "UTC"))
  "Alist mapping TZ abbreviation to canonical IANA name.
Extend to add JST, CET, etc. Matching is case-sensitive and longest-first
so PST is preferred over PT.")

(defvar lzy/org-tz-default-preference '("PT" "MT" "CT" "ET")
  "Preferred short-form tokens when no TZ is supplied in user input.
Searched in order; first whose canonical name matches the system local TZ
wins. Falls back to a computed UTC+N token if no preference matches.")

(provide 'lzy-org-timezone)
;;; lzy-org-timezone.el ends here
