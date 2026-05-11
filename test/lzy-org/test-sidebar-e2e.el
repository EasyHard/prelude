;;; test/lzy-org/test-sidebar-e2e.el -*- lexical-binding: t -*-
;; End-to-end test for the 11-section ORG Todo sidebar agenda.
;; Builds a fixture org file, registers a copy of the "i" custom command
;; (we can't load lzy-org.el wholesale in batch), runs the agenda, and
;; asserts each fixture heading appears under the expected section with
;; the expected prefix label.

(require 'ert)
(require 'cl-lib)
(require 'org)
(require 'org-agenda)
(require 'lzy-org-sidebar-classify)
(require 'lzy-org-sidebar)

;; lzy/sidebar--block-skip lives in lzy-org.el; provide a local copy so we
;; don't need to load all of lzy-org.el (which pulls in many other deps).
(unless (fboundp 'lzy/sidebar--block-skip)
  (defun lzy/sidebar--block-skip (keyset)
    (setq lzy/sidebar--current-keyset keyset
          lzy/sidebar--current-today  (time-to-days nil))
    (lzy/keep-leaf-for-section keyset lzy/sidebar--current-today)))

;; `lzy/org-todo-sidebar-buffer-name' is defined with a value in
;; lzy-org.el (not loaded in batch); lzy-org-sidebar.el only forward-declares
;; it. Give it a value here so the grouping hook's buffer-name gate works.
(unless (and (boundp 'lzy/org-todo-sidebar-buffer-name)
             lzy/org-todo-sidebar-buffer-name)
  (setq lzy/org-todo-sidebar-buffer-name "*ORG Todo Sidebar*"))

;; The grouping hook is registered in lzy-org.el; mirror that here so
;; batch tests exercise the post-pass.
(add-hook 'org-agenda-finalize-hook
          #'lzy/org-todo-sidebar--group-by-ancestor-path
          -50)

(defun t/e2e-make-fixture-file ()
  "Write a temp org file with fixtures covering each sidebar section.
Returns the path."
  (let* ((tmp (make-temp-file "sidebar-e2e-" nil ".org"))
         (today     (format-time-string "%Y-%m-%d"))
         (in-3d     (format-time-string "%Y-%m-%d" (time-add nil (days-to-time 3))))
         (in-15d    (format-time-string "%Y-%m-%d" (time-add nil (days-to-time 15))))
         (in-60d    (format-time-string "%Y-%m-%d" (time-add nil (days-to-time 60))))
         (in-200d   (format-time-string "%Y-%m-%d" (time-add nil (days-to-time 200))))
         (yesterday (format-time-string "%Y-%m-%d"
                                        (time-subtract nil (days-to-time 1)))))
    (with-temp-file tmp
      (insert
       (format
        (concat
         "* TODO FIX1-refile-only :REFILE:\n"
         "* TODO FIX2-today-1430\nSCHEDULED: <%s 14:30>\n"
         "* TODO FIX3-overdue-deadline\nDEADLINE: <%s>\n"
         "* TODO FIX4-overdue-sched\nSCHEDULED: <%s>\n"
         "* TODO FIX5-todos-no-dates\n"
         "* TODO FIX6-deadline-week\nDEADLINE: <%s>\n"
         "* TODO FIX7-deadline-month\nDEADLINE: <%s>\n"
         "* TODO FIX8-sched-week\nSCHEDULED: <%s>\n"
         "* TODO FIX9-sched-month\nSCHEDULED: <%s>\n"
         "* TODO FIX10-next-3mo\nDEADLINE: <%s>\n"
         "* TODO FIX11-far-future\nDEADLINE: <%s>\n"
         "* HOLD FIX12-hold\n"
         "* DONE FIX13-done-must-not-appear\n")
        today yesterday yesterday in-3d in-15d in-3d in-15d in-60d in-200d)))
    tmp))

(defconst t/e2e-section-headers
  '("Refile"
    "Scheduled today"
    "Overdue"
    "Todos"
    "Deadline this week"
    "Deadline this month"
    "Scheduled this week"
    "Scheduled this month"
    "Deadline/Scheduled in next 3 months"
    "Far future"
    "Hold"))

(defun t/e2e-find-header (header)
  "Return start-of-line position of HEADER in current buffer, or nil."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward (concat "^" (regexp-quote header) "$") nil t)
      (line-beginning-position))))

(defun t/e2e-next-header-pos (after-pos)
  "Return position of the next known section header at line-start after
AFTER-POS, or `point-max' if none."
  (let ((best (point-max)))
    (dolist (h t/e2e-section-headers)
      (save-excursion
        (goto-char after-pos)
        (forward-line 1)
        (when (re-search-forward (concat "^" (regexp-quote h) "$") nil t)
          (let ((p (line-beginning-position)))
            (when (and (> p after-pos) (< p best))
              (setq best p))))))
    best))

(defun t/e2e-section-bounds (section-header)
  "Return (start . end) buffer positions for the body of SECTION-HEADER,
or nil if absent (pruned-or-not-rendered)."
  (let ((hdr (t/e2e-find-header section-header)))
    (when hdr
      (save-excursion
        (goto-char hdr)
        (let ((start (line-beginning-position 2))   ; line after header
              (end (t/e2e-next-header-pos hdr)))
          (cons start end))))))

(defun t/e2e-agenda-text-in-section (section-header heading-substring)
  "Return the agenda line containing HEADING-SUBSTRING under SECTION-HEADER,
or nil if not present in that section."
  (let ((bounds (t/e2e-section-bounds section-header)))
    (when bounds
      (save-excursion
        (goto-char (car bounds))
        (let (found)
          (while (and (not found) (< (point) (cdr bounds)))
            (let ((line (buffer-substring-no-properties
                         (line-beginning-position) (line-end-position))))
              (when (string-match-p (regexp-quote heading-substring) line)
                (setq found line)))
            (forward-line 1))
          found)))))

(defun t/e2e-run-agenda (tmp)
  "Set up fixtures and run the 11-block \"i\" agenda. TMP is the fixture path."
  (setq org-agenda-files (list tmp))
  (setq-default org-todo-keywords
                '((sequence "TODO(t)" "NEXT(n)" "HOLD(h)" "|"
                            "DONE(d)" "CANCELLED(c)")))
  ;; Replicate the 11-block "i" entry from lzy-org.el. Keep in sync if rules
  ;; change there.
  (setq org-agenda-custom-commands
        '(("i" "TODO sidebar with 11 sections"
           ((tags "LEVEL>0"
                  ((org-agenda-overriding-header "Refile")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:refile))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Scheduled today")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:today))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Overdue")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda ()
                      (lzy/sidebar--block-skip
                       '(:overdue-deadline :overdue-sched))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Todos")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:todos))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Deadline this week")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:deadline-week))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Deadline this month")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:deadline-month))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Scheduled this week")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:sched-week))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Scheduled this month")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:sched-month))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header
                    "Deadline/Scheduled in next 3 months")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:next-3mo))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Far future")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:far-future))))))
            (tags "LEVEL>0"
                  ((org-agenda-overriding-header "Hold")
                   (org-tags-match-list-sublevels t)
                   (org-agenda-sorting-strategy '(category-keep))
                   (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                   (org-agenda-skip-function
                    (lambda () (lzy/sidebar--block-skip '(:hold))))))))))
  (let ((org-agenda-buffer-name lzy/org-todo-sidebar-buffer-name))
    (org-agenda nil "i")))

(ert-deftest e2e-fixtures-land-in-expected-sections ()
  (let ((tmp (t/e2e-make-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer lzy/org-todo-sidebar-buffer-name)
            ;; Each (SECTION HEADING LABEL-SUBSTR) tuple: heading must appear
            ;; under section, and (if non-nil) line must contain label-substr.
            (dolist (case
                     '(("Refile"               "FIX1-refile-only"     nil)
                       ("Scheduled today"      "FIX2-today-1430"      "[14:30]")
                       ("Overdue"              "FIX3-overdue-deadline" "[d]")
                       ("Overdue"              "FIX4-overdue-sched"   "[s]")
                       ("Todos"                "FIX5-todos-no-dates"  nil)
                       ("Deadline this week"   "FIX6-deadline-week"   "[3d]")
                       ("Deadline this month"  "FIX7-deadline-month"  "[15d]")
                       ("Scheduled this week"  "FIX8-sched-week"      "[3d]")
                       ("Scheduled this month" "FIX9-sched-month"     "[15d]")
                       ("Deadline/Scheduled in next 3 months"
                        "FIX10-next-3mo" nil)
                       ("Far future"           "FIX11-far-future"     nil)
                       ("Hold"                 "FIX12-hold"           nil)))
              (let* ((section (nth 0 case))
                     (heading (nth 1 case))
                     (lbl     (nth 2 case))
                     (line    (t/e2e-agenda-text-in-section section heading)))
                (should line)
                (when lbl
                  (should (string-match-p (regexp-quote lbl) line)))))
            ;; DONE must not appear at all.
            (should-not (save-excursion
                          (goto-char (point-min))
                          (re-search-forward "FIX13-done-must-not-appear"
                                             nil t)))))
      (delete-file tmp))))

(defun t/e2e-make-grouped-fixture-file ()
  "Write a temp org file exercising the grouped-path rendering.
Non-TODO project headings act as parents; only the leaf TODOs qualify."
  (let ((tmp (make-temp-file "sidebar-e2e-grouped-" nil ".org"))
        (yesterday (format-time-string "%Y-%m-%d"
                                       (time-subtract nil (days-to-time 1)))))
    (with-temp-file tmp
      (insert
       (format
        (concat
         ;; Depth-1 leaf -- no path-header, no indent.
         "* TODO Top-only :REFILE:\n"
         ;; Two siblings under one non-TODO parent.
         "* Project Alpha\n"
         "** TODO Alpha-1 :REFILE:\n"
         "** TODO Alpha-2 :REFILE:\n"
         ;; Depth-3 -- two non-TODO ancestors, path-header has two segments.
         "* Project Beta\n"
         "** Phase one\n"
         "*** TODO Beta-1-1 :REFILE:\n"
         ;; Parent that is itself a qualifying TODO with a qualifying child.
         ;; Parent shows under its own path (depth-1, no header); child shows
         ;; under a path that includes the parent's title.
         "* TODO Gamma :REFILE:\n"
         "** TODO Gamma-child :REFILE:\n"
         ;; A nested TODO in a DIFFERENT section (Overdue) -- exercises the
         ;; cross-section path so the grouping pass must handle each section
         ;; independently without bleeding inserts across sections.
         "* Project Delta\n"
         "** TODO Delta-overdue\nDEADLINE: <%s>\n")
        yesterday)))
    tmp))

(defun t/e2e-section-lines (section-header)
  "Return the list of lines (as plain strings, no properties) inside
SECTION-HEADER's body, in buffer order."
  (let ((bounds (t/e2e-section-bounds section-header)))
    (when bounds
      (save-excursion
        (goto-char (car bounds))
        (let (lines)
          (while (< (point) (cdr bounds))
            (push (buffer-substring-no-properties
                   (line-beginning-position) (line-end-position))
                  lines)
            (forward-line 1))
          (nreverse lines))))))

(defun t/e2e-path-header-line-p (line text)
  "Non-nil if LINE is a path-header line whose text equals TEXT exactly.
Path-header lines carry the `lzy/sidebar-path-header' marker text
property in the live buffer, but the helpers in this file work with
plain strings -- so we use string equality as a proxy. Path headers
are rendered flush (no leading whitespace). TEXT must not contain
TODO keywords or tags."
  (string-equal line text))

(ert-deftest e2e-grouped-paths-rendering ()
  (let ((tmp (t/e2e-make-grouped-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer lzy/org-todo-sidebar-buffer-name)
            (let ((lines (t/e2e-section-lines "Refile")))
              (should lines)
              ;; Top-only is a depth-1 leaf: no path-header, no grouping-pass
              ;; indent (the line still has its agenda content, but no leading
              ;; whitespace).
              (let ((top (cl-position-if
                          (lambda (l) (string-match-p "Top-only" l))
                          lines)))
                (should top)
                (should-not (string-match-p "^[ \t]" (nth top lines))))
              ;; Path-header for "Project Alpha" appears as its own line.
              (let ((alpha-1 (cl-position-if
                              (lambda (l) (string-match-p "Alpha-1" l)) lines))
                    (alpha-2 (cl-position-if
                              (lambda (l) (string-match-p "Alpha-2" l)) lines))
                    (alpha-h (cl-position-if
                              (lambda (l)
                                (t/e2e-path-header-line-p l "Project Alpha"))
                              lines)))
                (should alpha-h)
                (should alpha-1)
                (should alpha-2)
                (should (< alpha-h alpha-1))
                (should (< alpha-1 alpha-2))
                ;; Indented leaves under the header -- exactly 2 spaces.
                (should (string-match-p "^  [^ ]" (nth alpha-1 lines)))
                (should (string-match-p "^  [^ ]" (nth alpha-2 lines))))
              ;; Depth-3 header carries both ancestor segments joined by "/".
              (should (cl-position-if
                       (lambda (l)
                         (t/e2e-path-header-line-p l "Project Beta/Phase one"))
                       lines))
              ;; Gamma is both a depth-1 leaf AND the parent of Gamma-child.
              ;; Expect: a leaf line containing "TODO Gamma ... :REFILE:",
              ;; followed by a path-header "Gamma", followed by the
              ;; indented Gamma-child leaf.
              (let ((gamma-leaf (cl-position-if
                                 (lambda (l)
                                   (and (string-match-p "Gamma" l)
                                        (string-match-p "TODO Gamma\\b" l)))
                                 lines))
                    (gamma-hdr (cl-position-if
                                (lambda (l)
                                  (t/e2e-path-header-line-p l "Gamma"))
                                lines))
                    (gamma-child (cl-position-if
                                  (lambda (l)
                                    (string-match-p "Gamma-child" l))
                                  lines)))
                (should gamma-leaf)
                (should gamma-hdr)
                (should gamma-child)
                (should (< gamma-leaf gamma-hdr))
                (should (< gamma-hdr gamma-child))
                (should (string-match-p "^  [^ ]" (nth gamma-child lines)))))))
      (delete-file tmp))))

(ert-deftest e2e-grouped-path-header-has-parent-marker ()
  "RET on a path-header line must jump to the immediate parent heading
(the LCA of the grouped leaves)."
  (let ((tmp (t/e2e-make-grouped-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer lzy/org-todo-sidebar-buffer-name)
            ;; Locate the Alpha path-header by its dedicated text property.
            ;; Path-header lines are rendered flush, so the property lives at
            ;; line-beginning-position.
            (goto-char (point-min))
            (let (header-pos)
              (while (and (not header-pos) (not (eobp)))
                (let ((bol (line-beginning-position)))
                  (when (and (get-text-property bol
                                                'lzy/sidebar-path-header)
                             (string-equal
                              (buffer-substring-no-properties
                               bol (line-end-position))
                              "Project Alpha"))
                    (setq header-pos bol)))
                (forward-line 1))
              (should header-pos)
              (let ((m (get-text-property header-pos 'org-hd-marker)))
                (should (markerp m))
                (with-current-buffer (marker-buffer m)
                  (save-excursion
                    (goto-char m)
                    (should (looking-at-p
                             "^\\* Project Alpha"))))))))
      (delete-file tmp))))

(ert-deftest e2e-grouped-leaf-bol-has-agenda-markers ()
  "Inserted group-indent characters must carry the agenda line's text
properties so `org-get-at-bol' (used by every agenda command) finds
`org-marker' and `org-hd-marker' on grouped leaf lines."
  (let ((tmp (t/e2e-make-grouped-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer lzy/org-todo-sidebar-buffer-name)
            (goto-char (point-min))
            (should (re-search-forward "Alpha-1" nil t))
            (forward-line 0)
            (should (markerp (get-text-property (point) 'org-hd-marker)))
            (should (markerp (get-text-property (point) 'org-marker)))))
      (delete-file tmp))))

(ert-deftest e2e-grouped-indent-does-not-inherit-display ()
  "The inserted 2-space indent must not inherit the `display' property
from the leaf content. Otherwise org-indent's virtual-character display
would replace the indent visually -- producing spurious characters
(e.g. an extra \"T\") at the start of grouped leaf lines."
  (let ((tmp (t/e2e-make-grouped-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer lzy/org-todo-sidebar-buffer-name)
            (goto-char (point-min))
            (should (re-search-forward "Alpha-1" nil t))
            (forward-line 0)
            (should-not (get-text-property (point) 'display))))
      (delete-file tmp))))

(ert-deftest e2e-no-duplicate-path-headers-across-sections ()
  "The grouping pass must process each section independently. Inserts in
one section must not corrupt the bounds of subsequent sections (a bug
that produces stacked duplicate path-headers above nested leaves in
later sections)."
  (let ((tmp (t/e2e-make-grouped-fixture-file)))
    (unwind-protect
        (progn
          (t/e2e-run-agenda tmp)
          (with-current-buffer (get-buffer lzy/org-todo-sidebar-buffer-name)
            (let ((delta-headers 0)
                  (alpha-headers 0)
                  (beta-headers 0))
              (save-excursion
                (goto-char (point-min))
                (while (not (eobp))
                  (when (get-text-property (line-beginning-position)
                                           'lzy/sidebar-path-header)
                    (let ((text (string-trim
                                 (buffer-substring-no-properties
                                  (line-beginning-position)
                                  (line-end-position)))))
                      (cond
                       ((string-equal text "Project Delta")
                        (cl-incf delta-headers))
                       ((string-equal text "Project Alpha")
                        (cl-incf alpha-headers))
                       ((string-equal text "Project Beta/Phase one")
                        (cl-incf beta-headers)))))
                  (forward-line 1)))
              ;; Each path-header should appear exactly once -- no
              ;; cross-section bleeding.
              (should (= 1 alpha-headers))
              (should (= 1 beta-headers))
              (should (= 1 delta-headers)))))
      (delete-file tmp))))

(provide 'test-sidebar-e2e)
