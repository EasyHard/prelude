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

Returns nil to keep the heading, or `subtree-end' to skip the whole
subtree (standard agenda skip-function contract)."
  (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
         (self-key    (lzy/sidebar--classify-at-point today))
         (matches-self (memq self-key keyset))
         (matches-descendant
          (unless matches-self
            (save-excursion
              (forward-line 1)
              (let ((found nil))
                (while (and (not found)
                            (< (point) subtree-end)
                            (re-search-forward org-heading-regexp subtree-end t))
                  (save-excursion
                    (org-back-to-heading t)
                    (when (memq (lzy/sidebar--classify-at-point today) keyset)
                      (setq found t))))
                found)))))
    (if (or matches-self matches-descendant) nil subtree-end)))

(provide 'lzy-org-sidebar)
