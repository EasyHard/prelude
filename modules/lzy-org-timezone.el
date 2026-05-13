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

(defun lzy/org-tz--abbrev-regexp ()
  "Return alternation regex of all known abbreviations, longest-first.
Built fresh each call so user extensions to `lzy/org-tz-alist' are picked up."
  (let ((abbrevs (sort (mapcar #'car lzy/org-tz-alist)
                       (lambda (a b) (> (length a) (length b))))))
    (regexp-opt abbrevs)))

(defun lzy/org-tz--token-regexp ()
  "Return regex matching a single TZ token (no anchors, no whitespace)."
  (concat "\\(?:"
          "\\(?:UTC\\|GMT\\)[+-][0-9]+\\(?::[0-9]+\\)?"
          "\\|"
          (lzy/org-tz--abbrev-regexp)
          "\\)"))

(defun lzy/org-tz--strip (str)
  "Return cons (CLEAN-STR . TZ-TOKEN-or-nil).
Recognizes a TZ token at the start or end of STR, separated from the rest by
whitespace (or anchoring the trimmed string when it stands alone at one end).
If both ends match, the prefix wins and the suffix is left in place.
Matching is case-sensitive: `pt' will not match `PT'.
Surrounding whitespace on the returned CLEAN-STR is trimmed."
  (let* ((trimmed (string-trim str))
         (tok (lzy/org-tz--token-regexp))
         (prefix-re (concat "\\`" tok "\\(?:[ \t]+\\|\\'\\)"))
         (suffix-re (concat "\\(?:[ \t]+\\|\\`\\)" tok "\\'"))
         (case-fold-search nil))
    (cond
     ((string-match prefix-re trimmed)
      (cons (string-trim (substring trimmed (match-end 0)))
            (string-trim (match-string 0 trimmed))))
     ((string-match suffix-re trimmed)
      (cons (string-trim (substring trimmed 0 (match-beginning 0)))
            (string-trim (match-string 0 trimmed))))
     (t (cons trimmed nil)))))

(provide 'lzy-org-timezone)
;;; lzy-org-timezone.el ends here
