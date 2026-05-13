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

(defun lzy/org-tz--system-canonical ()
  "Best-effort canonical name for the system local TZ.
Maps the current `current-time-zone' abbreviation through `lzy/org-tz-alist'."
  (let ((abbrev (cadr (current-time-zone))))
    (or (cdr (assoc abbrev lzy/org-tz-alist))
        abbrev)))

(defun lzy/org-tz--local-default-token ()
  "Return the preferred short-form token for the system local TZ.
Falls back to UTC+N (or UTC-N) computed from `current-time-zone' when no
entry in `lzy/org-tz-default-preference' resolves to the same canonical name."
  (let* ((canonical (lzy/org-tz--system-canonical))
         (match (seq-find
                 (lambda (tok)
                   (equal (cdr (assoc tok lzy/org-tz-alist)) canonical))
                 lzy/org-tz-default-preference)))
    (or match
        (let* ((offset-seconds (car (current-time-zone)))
               (hours (/ offset-seconds 3600))
               (minutes (/ (% (abs offset-seconds) 3600) 60))
               (sign (if (>= hours 0) "+" "-")))
          (if (zerop minutes)
              (format "UTC%s%d" sign (abs hours))
            (format "UTC%s%d:%02d" sign (abs hours) minutes))))))

(defvar lzy/org-tz--capture-active nil
  "Non-nil only while inside `lzy/org-tz' advice around `org-schedule' or
`org-deadline'.  Gates `lzy/org-tz--filter-read-date-args' so unrelated
callers of `org-read-date-analyze' (e.g. `org-time-stamp', `org-capture')
are not affected.")

(defvar lzy/org-tz--captured nil
  "TZ token (as string) captured during the current schedule/deadline call.
Reset to nil at the start of each schedule/deadline call.")

(defun lzy/org-tz--filter-read-date-args (args)
  "Filter ARGS passed to `org-read-date-analyze'.
The first element is the date string typed by the user (or supplied
programmatically).  When capture is active and the feature is enabled,
strip a leading or trailing TZ token off that string and stash it in
`lzy/org-tz--captured'."
  (if (and lzy/org-tz-feature-enabled
           lzy/org-tz--capture-active
           (stringp (car args)))
      (let* ((stripped (lzy/org-tz--strip (car args)))
             (clean (car stripped))
             (tok (cdr stripped)))
        (when tok
          (setq lzy/org-tz--captured tok))
        (cons clean (cdr args)))
    args))

(advice-add 'org-read-date-analyze :filter-args
            #'lzy/org-tz--filter-read-date-args)

(defun lzy/org-tz--property-name (kind)
  "Property name for KIND, one of \\='schedule or \\='deadline."
  (pcase kind
    ('schedule "SCHEDULED_TZ")
    ('deadline "DEADLINE_TZ")
    (_ (error "Unknown TZ kind: %S" kind))))

(defun lzy/org-tz--remove-arg-p (arg)
  "Return non-nil when ARG indicates a remove operation.
`org-schedule' and `org-deadline' treat a single C-u prefix (i.e. (4)) as
\"remove the timestamp\"."
  (equal arg '(4)))

(defun lzy/org-tz--around-schedule-or-deadline (kind orig &rest args)
  "Common around wrapper.  KIND is \\='schedule or \\='deadline.
ORIG is the original function symbol; ARGS are the call's arguments.
A double-C-u prefix arg (16) is a warning-cookie edit on the existing
timestamp; it does not change the date and must not touch the TZ property."
  (cond
   ((not lzy/org-tz-feature-enabled)
    (apply orig args))
   ((equal (car args) '(16))
    (apply orig args))
   (t
    (let ((lzy/org-tz--capture-active t)
          (lzy/org-tz--captured nil)
          (prop (lzy/org-tz--property-name kind))
          (remove-p (lzy/org-tz--remove-arg-p (car args))))
      (prog1 (apply orig args)
        (cond
         (remove-p
          (org-entry-delete nil prop))
         (t
          (org-entry-put nil prop
                         (or lzy/org-tz--captured
                             (lzy/org-tz--local-default-token))))))))))

(defun lzy/org-tz--around-schedule (orig &rest args)
  (apply #'lzy/org-tz--around-schedule-or-deadline 'schedule orig args))

(defun lzy/org-tz--around-deadline (orig &rest args)
  (apply #'lzy/org-tz--around-schedule-or-deadline 'deadline orig args))

(advice-add 'org-schedule :around #'lzy/org-tz--around-schedule)
(advice-add 'org-deadline :around #'lzy/org-tz--around-deadline)

(provide 'lzy-org-timezone)
;;; lzy-org-timezone.el ends here
