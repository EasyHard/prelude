;;; modules/lzy-org-sidebar.el -*- lexical-binding: t -*-
;; Adapter + helper functions for the ORG Todo sidebar.

(require 'org)
(require 'lzy-org-sidebar-classify)

(defvar lzy/org-todo-sidebar-buffer-name)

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

(defun lzy/keep-leaf-for-section (keyset today)
  "Agenda skip-function: keep heading only if it itself classifies
into KEYSET. TODAY is `(time-to-days nil)'.

DONE/CANCELLED subtrees are skipped wholesale (no qualifying descendant
should appear under a finished branch). Non-qualifying non-DONE
headings are skipped at the line level so qualifying descendants are
still reached. Returns nil to keep, a buffer position to skip to
(standard skip-function contract)."
  (cond
   ((member (org-get-todo-state) lzy/sidebar--done-kws)
    (save-excursion (org-end-of-subtree t)))
   ((memq (lzy/sidebar--classify-at-point today) keyset)
    nil)
   (t (line-end-position))))

(defun lzy/agenda-level-indent ()
  "Return 2 spaces per outline level, used in `org-agenda-prefix-format'."
  (make-string (* 2 (1- (or (org-current-level) 1))) ?\s))

(defvar lzy/sidebar--current-keyset nil
  "Section keyset for the agenda block currently being rendered.
Bound dynamically by each block's skip-function and read by
`lzy/sidebar-prefix' to decide leaf-vs-context for the prefix label.")

(defvar lzy/sidebar--current-today nil
  "Absolute integer day for today, bound for the duration of one
agenda-redo pass. Avoids recomputing per line.")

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

(defun lzy/sidebar--ancestor-titles-here ()
  "Return ancestor titles for the heading at point, root-first.
Parent of point is the last element. Returns nil at depth 1.
Titles have TODO state, tags, priority cookie, and comment marker
stripped via `org-get-heading'."
  (save-excursion
    (let (titles)
      (while (org-up-heading-safe)
        (push (org-get-heading t t t t) titles))
      titles)))

(defun lzy/sidebar-prefix ()
  "Prefix string for the sidebar agenda line at point.
Every line that reaches this function is a qualifying leaf in the
current section (parent-context lines are reconstructed later by the
grouping pass). Shape: \"<indent><label> \" if a label exists,
\"<indent>\" otherwise. The grouping pass strips the leading indent
and re-adds 2 spaces under a path-header line when applicable."
  (let* ((today (or lzy/sidebar--current-today (time-to-days nil)))
         (key   (lzy/sidebar--classify-at-point today))
         (indent (lzy/agenda-level-indent))
         (label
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
            (_ ""))))
    (if (string-empty-p label)
        indent
      (concat indent label " "))))

(defface lzy/sidebar-path-face
  '((t (:inherit default)))
  "Face for path-header lines in the ORG Todo sidebar.
Inherits `default' so path-headers visually read as plain agenda
items rather than section headers.")

(defun lzy/sidebar--section-bounds-list ()
  "Return ((HDR-START . NEXT-START) ...) for every section block in the
current agenda buffer. NEXT-START is `point-max' for the last section.
Sections are detected by the `org-agenda-structural-header' text
property -- same mechanism as `--hide-empty-blocks'."
  (let (heads)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when (get-text-property (point) 'org-agenda-structural-header)
          (push (point) heads))
        (forward-line 1)))
    (setq heads (nreverse heads))
    (when heads
      (let ((next (append (cdr heads) (list (point-max))))
            pairs)
        (while heads
          (push (cons (car heads) (car next)) pairs)
          (setq heads (cdr heads)
                next  (cdr next)))
        (nreverse pairs)))))

(defun lzy/sidebar--line-leaf-marker ()
  "Return `org-hd-marker' for the line at point, or nil for non-leaf lines."
  (get-text-property (line-beginning-position) 'org-hd-marker))

(defun lzy/sidebar--ancestor-titles-at-marker (m)
  "Visit marker M in its source buffer and return ancestor titles
root-first. Caller must ensure M is a live marker with a live buffer."
  (when (and (markerp m) (marker-buffer m))
    (with-current-buffer (marker-buffer m)
      (save-excursion
        (goto-char m)
        (lzy/sidebar--ancestor-titles-here)))))

(defun lzy/sidebar--parent-marker-at-marker (m)
  "Return a marker for the immediate parent of M in its source buffer,
or nil if M is at depth 1."
  (when (and (markerp m) (marker-buffer m))
    (with-current-buffer (marker-buffer m)
      (save-excursion
        (goto-char m)
        (when (org-up-heading-safe)
          (point-marker))))))

(defun lzy/sidebar--indent-inherit-props ()
  "Text properties at point with `display' filtered out.
Used to propertize inserted indent characters so they carry the agenda
line's `org-marker'/`org-hd-marker'/face/etc., but do NOT inherit the
`display' override that org-indent puts on leaf content characters
(otherwise the inserted space would render as a virtual character
instead of as a plain space)."
  (let ((plist (text-properties-at (point)))
        result)
    (while plist
      (let ((key (car plist))
            (val (cadr plist)))
        (unless (eq key 'display)
          (setq result (cons val (cons key result)))))
      (setq plist (cddr plist)))
    (nreverse result)))

(defun lzy/sidebar--rewrite-section-grouping (body-start body-end)
  "Within BODY-START..BODY-END, group consecutive leaf lines sharing an
ancestor path under a single path-header line. Leaf lines under a
header get a 2-space indent prepended; depth-1 leaves are left flush."
  (save-excursion
    (let ((prev-path 'unset)
          (end-marker (copy-marker body-end t)))
      (goto-char body-start)
      (while (< (point) end-marker)
        (let* ((m (lzy/sidebar--line-leaf-marker))
               (path (and m (lzy/sidebar--ancestor-titles-at-marker m))))
          (cond
           ;; Non-leaf line (separator, blank, etc.): leave as-is, reset prev.
           ((null m)
            (setq prev-path 'unset))
           ;; Depth-1 leaf: no header, no indent. Reset prev so a later same-path
           ;; group still emits a header.
           ((null path)
            (setq prev-path 'unset))
           ;; Leaf with non-empty path. If it differs from prev, emit a header.
           ((not (equal path prev-path))
            (let ((parent-marker (lzy/sidebar--parent-marker-at-marker m))
                  (header-text (mapconcat #'identity path "/")))
              (forward-line 0)
              (delete-region (point)
                             (progn (skip-chars-forward " \t") (point)))
              ;; Indent inherits the leaf's text properties so org-agenda's
              ;; `org-get-at-bol' finds `org-marker' / `org-hd-marker' for
              ;; agenda commands invoked on grouped leaves.
              (insert (apply #'propertize "  "
                             (lzy/sidebar--indent-inherit-props)))
              (forward-line 0)
              (insert (propertize header-text
                                  'face 'lzy/sidebar-path-face
                                  'org-hd-marker parent-marker
                                  'lzy/sidebar-path-header t)
                      "\n")
              (setq prev-path path)))
           (t
            (forward-line 0)
            (delete-region (point)
                           (progn (skip-chars-forward " \t") (point)))
            (insert (apply #'propertize "  " (text-properties-at (point))))
            (setq prev-path path))))
        (forward-line 1))
      (set-marker end-marker nil))))

(defun lzy/org-todo-sidebar--group-by-ancestor-path ()
  "Post-process the sidebar agenda buffer: group leaves by ancestor path.
Hooked to `org-agenda-finalize-hook' with depth -50 so it runs before
`--hide-empty-blocks'.

Sections are rewritten back-to-front so that inserts in later sections
do not invalidate earlier sections' cached integer bounds. (Same trick
as `--hide-empty-blocks', which deletes blocks back-to-front for the
same reason.)"
  (when (equal (buffer-name) lzy/org-todo-sidebar-buffer-name)
    (let ((inhibit-read-only t)
          (bounds-list (nreverse (lzy/sidebar--section-bounds-list))))
      (dolist (bounds bounds-list)
        (let* ((hdr-start (car bounds))
               (next-start (cdr bounds))
               (body-start (save-excursion
                             (goto-char hdr-start)
                             (line-beginning-position 2))))
          (lzy/sidebar--rewrite-section-grouping body-start next-start))))))

(provide 'lzy-org-sidebar)
