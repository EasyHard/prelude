;;; modules/lzy-org-sidebar.el -*- lexical-binding: t -*-
;; Adapter + helper functions for the ORG Todo sidebar.

(require 'org)
(require 'lzy-org-sidebar-classify)

(defun lzy/sidebar--parse-date (s)
  "Parse an org SCHEDULED/DEADLINE timestamp string S to absolute days.
Returns nil if S is nil."
  (when s
    (org-time-string-to-absolute s)))

(defun lzy/sidebar--scheduled-time-at-point ()
  "Return (HH . MM) if SCHEDULED at point has a time component, else nil."
  (let ((s (org-entry-get nil "SCHEDULED")))
    (when (and s (string-match "[0-9]\\{2\\}:[0-9]\\{2\\}" s))
      (let ((tm (match-string 0 s)))
        (cons (string-to-number (substring tm 0 2))
              (string-to-number (substring tm 3 5)))))))

(defun lzy/sidebar--classify-at-point (today)
  "Classify the org heading at point. TODAY is `(time-to-days nil)'.

Returns one of the section keys defined by `lzy/sidebar-classify'."
  (let* ((kw    (org-get-todo-state))
         (tags  (org-get-tags))
         (sched (lzy/sidebar--parse-date (org-entry-get nil "SCHEDULED")))
         (dead  (lzy/sidebar--parse-date (org-entry-get nil "DEADLINE"))))
    ;; Note: classifier arg order is (kw tags DEAD SCHED today).
    (lzy/sidebar-classify kw tags dead sched today)))

(defun lzy/keep-todo-or-ancestor-for-section (keyset today)
  "Agenda skip-function: keep heading if it or a descendant classifies
into KEYSET. TODAY is `(time-to-days nil)'.

DONE/CANCELLED subtrees are skipped wholesale -- a finished heading
never appears, even as a parent-context line for a TODO descendant.
Returns nil to keep the heading, or `subtree-end' to skip the whole
subtree (standard agenda skip-function contract)."
  (let ((subtree-end (save-excursion (org-end-of-subtree t))))
    (cond
     ((member (org-get-todo-state) lzy/sidebar--done-kws)
      subtree-end)
     (t
      (let* ((self-key    (lzy/sidebar--classify-at-point today))
             (matches-self (memq self-key keyset))
             (matches-descendant
              (unless matches-self
                (save-excursion
                  (forward-line 1)
                  (let (found)
                    (while (and (not found)
                                (< (point) subtree-end)
                                (re-search-forward org-heading-regexp
                                                   subtree-end t))
                      (org-back-to-heading t)
                      (cond
                       ((member (org-get-todo-state) lzy/sidebar--done-kws)
                        (goto-char (org-end-of-subtree t)))
                       (t
                        (when (memq (lzy/sidebar--classify-at-point today)
                                    keyset)
                          (setq found t))
                        (forward-line 1))))
                    found)))))
        (if (or matches-self matches-descendant) nil subtree-end))))))

(defvar lzy/sidebar--current-keyset nil
  "Section keyset for the agenda block currently being rendered.
Bound dynamically by each block's skip-function and read by
`lzy/sidebar-prefix' to decide leaf-vs-context for the prefix label.")

(defvar lzy/sidebar--current-today nil
  "Absolute integer day for today, bound for the duration of one
agenda-redo pass. Avoids recomputing per line.")

(defun lzy/sidebar--plan-leaf-at-point-p (today)
  "Non-nil if the heading at point is a Planning leaf: carries the `:PLAN:'
tag (own or inherited) and classifies into a real sidebar section."
  (and (member "PLAN" (org-get-tags))
       (not (eq (lzy/sidebar--classify-at-point today) :none))))

(defun lzy/sidebar--has-plan-leaf-descendant-p (subtree-end today)
  "Non-nil if any descendant of point (up to SUBTREE-END) is a Planning
leaf per `lzy/sidebar--plan-leaf-at-point-p'. Skips DONE/CANCELLED
subtrees wholesale."
  (save-excursion
    (forward-line 1)
    (let (found)
      (while (and (not found)
                  (< (point) subtree-end)
                  (re-search-forward org-heading-regexp subtree-end t))
        (org-back-to-heading t)
        (cond
         ((member (org-get-todo-state) lzy/sidebar--done-kws)
          (goto-char (org-end-of-subtree t)))
         ((lzy/sidebar--plan-leaf-at-point-p today)
          (setq found t))
         (t (forward-line 1))))
      found)))

(defun lzy/keep-plan-tag-tree ()
  "Agenda skip-function for the Planning sidebar section.
Keeps headings that carry the `:PLAN:' tag (own or inherited) AND
classify into a real sidebar section, plus any ancestors needed as
parent-context. DONE/CANCELLED subtrees are skipped wholesale."
  (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
         (kw (org-get-todo-state))
         (today (or lzy/sidebar--current-today (time-to-days nil))))
    (cond
     ((member kw lzy/sidebar--done-kws) subtree-end)
     ((lzy/sidebar--plan-leaf-at-point-p today) nil)
     ((lzy/sidebar--has-plan-leaf-descendant-p subtree-end today) nil)
     (t subtree-end))))

(defun lzy/agenda-level-indent ()
  "Return 2 spaces per outline level, used in `org-agenda-prefix-format'."
  (make-string (* 2 (1- (or (org-current-level) 1))) ?\s))

(defun lzy/sidebar--qualifying-date (key)
  "Return absolute day for the date that drove classification KEY at point."
  (let ((sched (lzy/sidebar--parse-date (org-entry-get nil "SCHEDULED")))
        (dead  (lzy/sidebar--parse-date (org-entry-get nil "DEADLINE"))))
    (pcase key
      ((or :deadline-week :deadline-month) dead)
      ((or :sched-week :sched-month)        sched)
      (:next-3mo
       (cond ((and dead sched) (if (<= dead sched) dead sched))
             (dead) (sched)))
      (:far-future
       (cond ((and dead sched) (if (<= dead sched) dead sched))
             (dead) (sched)))
      (_ nil))))

(defun lzy/sidebar-prefix ()
  "Prefix string for the sidebar agenda line at point.
Shape: \"<indent><label> \" for leaves, \"<indent>\" for parent-context."
  (let* ((today (or lzy/sidebar--current-today (time-to-days nil)))
         (key   (lzy/sidebar--classify-at-point today))
         (indent (lzy/agenda-level-indent))
         (label
          (and (memq key lzy/sidebar--current-keyset)
               (pcase key
                 (:refile "")
                 (:todos  "")
                 (:hold   "")
                 (:today
                  (let ((hm (lzy/sidebar--scheduled-time-at-point)))
                    (if hm (format "[%02d:%02d]" (car hm) (cdr hm)) "")))
                 (:overdue-deadline "[d]")
                 (:overdue-sched    "[s]")
                 ((or :deadline-week :deadline-month
                      :sched-week :sched-month)
                  (let ((d (lzy/sidebar--qualifying-date key)))
                    (format "[%dd]" (- d today))))
                 ((or :next-3mo :far-future)
                  (let* ((d (lzy/sidebar--qualifying-date key))
                         (tm (org-time-from-absolute d)))
                    (format-time-string "[%m-%d]" tm)))
                 (_ "")))))
    (if (and label (not (string-empty-p label)))
        (concat indent label " ")
      indent)))

(provide 'lzy-org-sidebar)
