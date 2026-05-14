;;; prelude-org.el --- Emacs Prelude: org-mode configuration.
;;
;; Copyright © 2011-2023 Bozhidar Batsov
;;
;; Author: Bozhidar Batsov <bozhidar@batsov.com>
;; URL: https://github.com/bbatsov/prelude

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Some basic configuration for org-mode.

;;; License:

;; This program is free software; you can redistribute it and/or
;; modify it under the terms of the GNU General Public License
;; as published by the Free Software Foundation; either version 3
;; of the License, or (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs; see the file COPYING.  If not, write to the
;; Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
;; Boston, MA 02110-1301, USA.

;;; Code:

(require 'org)
(require 'org-clock)
(require 'org-habit)

;;;;;;;; Run the following to setup in maxos
;; defaults write com.google.Chrome ExternalProtocolDialogShowAlwaysOpenCheckbox -bool true
;; https://github.com/xuchunyang/setup-org-protocol-on-mac
;; also it is possible to setup service so that quick capture can be used in any right click
(require 'org-protocol)
;;;;;;;;;

(add-to-list 'auto-mode-alist '("\\.org\\'" . org-mode))


(global-set-key (kbd"<f8>") 'org-agenda)
(global-set-key "\C-ca" 'org-agenda)
(global-set-key "\C-cb" 'org-switchb)
(global-set-key (kbd "C-c c") 'org-capture)

;; The following setting is different from the document so that you
;; can override the document org-agenda-files by setting your
;; org-agenda-files in the variable org-user-agenda-files
;;
(setq sharedorg-directory (expand-file-name "org/" shared-directory))
(setq zennote-directory (expand-file-name "telegram-bot/" sharedorg-directory))

;; (if (boundp 'org-user-agenda-files)
;;     (setq org-agenda-files org-user-agenda-files)
;;   (setq org-agenda-files (list sharedorg-directory "~/org" zennote-directory)))

;;(setq org-directory (list sharedorg-directory (expand-file-name "life/" sharedorg-directory )))
;;(setq org-agenda-files (list sharedorg-directory (expand-file-name  "life/" sharedorg-directory)))
(require 'lzy-org-modern)

(setq org-log-done t)
(setq org-log-into-drawer t)

(defun zy/org-mark-quick ()
  "Set the Effort property to 0:05 if it is not already set to that value, and notify the user."
  (interactive)
  (let ((current-effort (org-entry-get nil "Effort")))
    (if (string= current-effort "0:05")
        (progn
          (org-entry-delete nil "Effort")
          (message "Effort is removed."))
      (progn
        (org-set-property "Effort" "0:05")
        (message "Set effort to mark this as quick task")))))

(defun zy/org-mark-meeting ()
  (interactive)
  (org-set-tags "Meeting"))

(defun zy/org-mark-fixed ()
  (interactive)
  (org-set-tags "Fixed"))

(defun zy/org-mark-important ()
  "Set Priority to A if it is not already set to that value, and notify the user."
  (interactive)
  (let ((current-priority (org-entry-get nil "PRI")))
    (if (string= current-priority "A")
        (progn
          (org-entry-delete nil "PRI")
          (message "PRI is removed."))
      (progn
        (org-set-property "PRI" "A")
        (message "Set PRI to mark this as important task")))))



(defun lzy-org-mode-defaults ()
  (let ((oldmap (cdr (assoc 'prelude-mode minor-mode-map-alist)))
        (newmap (make-sparse-keymap)))
    ;; Set newmap to inherit from oldmap
    (set-keymap-parent newmap oldmap)
    ;; Key bindings to unset
    (dolist (key '("C-c +" "C-c -"))
      (define-key newmap (kbd key) nil))
    ;; Key bindings to set
    (let ((key-bindings '(("C-a" . org-beginning-of-line)
                          ("C-c m q" . zy/org-mark-quick)
                          ("C-c m m" . zy/org-mark-meeting)
                          ("C-c m i" . zy/org-mark-important)
                          ("C-c m f" . zy/org-mark-fixed)
                          ("<f9> q" . zy/org-mark-quick)
                          ("<f9> m" . zy/org-mark-meeting)
                          ("<f9> i" . zy/org-mark-important))))
      (dolist (binding key-bindings)
        (define-key newmap (kbd (car binding)) (cdr binding))))
    ;; Make minor-mode-overriding-map-alist local and update it
    (make-local-variable 'minor-mode-overriding-map-alist)
    (push `(prelude-mode . ,newmap) minor-mode-overriding-map-alist)))

;; Ensure the function is called when org-mode is loaded
(add-hook 'org-mode-hook 'lzy-org-mode-defaults)

;; Allow todo items to inherite priority from higher level
(defun my/org-inherited-priority (s)
  (cond
   ;; Priority cookie in this heading
   ((string-match org-priority-regexp s)
    (* 1000 (- org-priority-lowest
               (org-priority-to-value (match-string 2 s)))))
   ;; No priority cookie, but already at highest level
   ((not (org-up-heading-safe))
    (* 1000 (- org-priority-lowest org-priority-default)))
   ;; Look for the parent's priority
   (t
    (my/org-inherited-priority (org-get-heading)))))

(setq org-priority-get-priority-function #'my/org-inherited-priority)

(require 'lzy-org-agenda)
(require 'lzy-org-sidebar)

;;;;;;;;;;;;;; icalendar configuration ;;;;;;;;;;;
(setq org-icalendar-categories '(category))
(setq org-icalendar-use-scheduled '(todo-start event-if-todo-not-done))
(setq org-icalendar-with-timestamps 'active)
(setq org-agenda-default-appointment-duration 30)
(setq org-icalendar-scheduled-summary-prefix "")
(setq org-icalendar-deadline-summary-prefix "")
(defvar org-agenda-default-appointment-duration 30)
(defvar org-caldav-days-in-past 90)
;;;;;;; org-caldav configuration ;;;;;;;;;;
;; Note that org-caldav relies on icalendar generated .ics file
;; So the above configuration affects what gets publish
(prelude-require-package 'org-caldav)
;; calendar ID on server
;; Org filename where new entries from calendar stored
(setq org-caldav-inbox (expand-file-name "caldav-inbox.org" sharedorg-directory))
;; Additional Org files to check for calendar events
(setq org-caldav-files org-agenda-files)
;; Usually a good idea to set the timezone manually
(setq org-icalendar-timezone "America/Los_Angeles")

;;;;;;;;; The following is a mess and need some cleanup ;;;;;;;;;;;;

(defun bh/hide-other ()
  (interactive)
  (save-excursion
    (org-back-to-heading 'invisible-ok)
    (hide-other)
    (org-cycle)
    (org-cycle)
    (org-cycle)))

(defun bh/set-truncate-lines ()
  "Toggle value of truncate-lines and refresh window display."
  (interactive)
  (setq truncate-lines (not truncate-lines))
  ;; now refresh window display (an idiom from simple.el):
  (save-excursion
    (set-window-start (selected-window)
                      (window-start (selected-window)))))

(defun bh/make-org-scratch ()
  (interactive)
  (find-file "/tmp/publish/scratch.org")
  (gnus-make-directory "/tmp/publish"))

(defun bh/switch-to-scratch ()
  (interactive)
  (switch-to-buffer "*scratch*"))

(setq org-todo-keywords
      (quote ((sequence "TODO(t)" "NEXT(n)" "|" "DONE(d)")
              (sequence "WAITING(w@/!)" "HOLD(h@/!)" "|" "CANCELLED(c@/!)" "PHONE" "MEETING")
              (sequence "AGNT(g)" "INPT(p)" "|" "DONE"))))

(setq org-todo-keyword-faces
      (quote (("TODO" :foreground "red" :weight bold)
              ("NEXT" :foreground "blue" :weight bold)
              ("DONE" :foreground "forest green" :weight bold)
              ("WAITING" :foreground "orange" :weight bold)
              ("HOLD" :foreground "magenta" :weight bold)
              ("AGNT" :foreground "DeepSkyBlue" :weight bold)
              ("INPT" :foreground "deep pink" :weight bold)
              ("CANCELLED" :foreground "forest green" :weight bold)
              ("MEETING" :foreground "forest green" :weight bold)
              ("PHONE" :foreground "forest green" :weight bold))))

(setq org-use-fast-todo-selection t)

(setq org-treat-S-cursor-todo-selection-as-state-change nil)

(setq org-todo-state-tags-triggers
      (quote (("CANCELLED" ("CANCELLED" . t))
              ("WAITING" ("WAITING" . t))
              ("HOLD" ("WAITING") ("HOLD" . t))
              (done ("WAITING") ("HOLD"))
              ("TODO" ("WAITING") ("CANCELLED") ("HOLD"))
              ("NEXT" ("WAITING") ("CANCELLED") ("HOLD"))
              ("DONE" ("WAITING") ("CANCELLED") ("HOLD")))))

(setq org-directory sharedorg-directory)
(defun org-subfilepath (filename) (concat (file-name-as-directory org-directory) filename))
(setq org-default-notes-file (org-subfilepath "refile.org"))

;; I use C-c c to start capture mode
(global-set-key (kbd "C-c c") 'org-capture)

(defun zy/org-get-starttime-endtime (schedule-time-string)
  (when schedule-time-string
    (let ((start-time nil)
          (end-time nil)
          (sch-regexp "<\\(\\(\\([0-9]\\{4\\}\\)-\\([0-9]\\{2\\}\\)-\\([0-9]\\{2\\}\\) *\\([^]+0-9> -]*\\)\\) ?\\([0-9]\\{1,2\\}:[0-9]\\{2\\}\\)?\\)-\\([0-9:]+\\) ?[^>]*>"))
      (if (string-match sch-regexp schedule-time-string)
          (progn (setq start-time (match-string 1 schedule-time-string))
                 (setq end-time (concat (match-string 2 schedule-time-string) " " (match-string 8 schedule-time-string)))
                 (cons start-time end-time))
        (cons nil nil)))))

(defun zy/org-schedule-from-previous (diff-time)
  (when (and org-last-inserted-timestamp diff-time)
    (let ((schedule-time-end (cdr (zy/org-get-starttime-endtime org-last-inserted-timestamp))))
      (when schedule-time-end
        (org-schedule nil (concat schedule-time-end "+" diff-time))
        org-last-inserted-timestamp))))

(defun zy/org-schedule-from-previous-or-new (arg)
  (interactive "sEmpty of time range after previous activity")
  (let ((schedule-timestamp-from-previous (zy/org-schedule-from-previous arg)))
    (or schedule-timestamp-from-previous
        (progn (call-interactively 'org-schedule) org-last-inserted-timestamp))))

;; Capture templates for: TODO tasks, Notes, appointments, phone calls, meetings, and org-protocol
(setq org-capture-templates
      `(("t" "todo" entry (file ,(org-subfilepath "refile.org"))
         "* TODO %?\n%a\n" :clock-in t :clock-resume t)
        ("s" "SchedActivity" entry
         (file ,(org-subfilepath "diary.org"))
         "* TODO %?                  :SchedActivity: \n SCHEDULED: %(call-interactively 'zy/org-schedule-from-previous-or-new)")
        ("r" "respond" entry (file ,(org-subfilepath "refile.org"))
         "* NEXT Respond to %:from on %:subject\nSCHEDULED: %t\n%a\n" :clock-in t :clock-resume t :immediate-finish t)
        ("n" "note" entry (file ,(org-subfilepath "refile.org"))
         "* %? :NOTE:\n%a\n" :clock-in t :clock-resume t)
        ("u" "Work Mics Protocol" entry (file+headline ,(concat sharedorg-directory "work.org") "Misc")
         "* TODO %i\n"
         :empty-lines 1 :immediate-finish t)
        ("l" "Service Capture Protocol" entry (file ,(org-subfilepath "refile.org"))
         "* TODO %i \n\n  Source: %u\n"
         :empty-lines 1 :immediate-finish t)
        ("k" "Web Capture Protocol" entry (file ,(org-subfilepath "refile.org"))
         "* TODO %i \n URL: %a\n%?\nSource: %u\n"
         :empty-lines 1 :immediate-finish t)
        ("j" "Journal" entry (file+datetree ,(org-subfilepath "diary.org"))
         "* %?\n" :clock-in t :clock-resume t)
        ("o" "org-protocol" entry (file ,(org-subfilepath "refile.org"))
         "* TODO Review %c\n" :immediate-finish t)
        ("m" "Meeting" entry (file ,(org-subfilepath "refile.org"))
         "* MEETING with %? :MEETING:\n%U" :clock-in t :clock-resume t)
        ("p" "Phone call" entry (file ,(org-subfilepath "refile.org"))
         "* PHONE %? :PHONE:\n%U" :clock-in t :clock-resume t)
        ("h" "Habit" entry (file+headline ,(org-subfilepath "pp.org") "Habits")
         "* NEXT %?\n%a\nSCHEDULED: %(format-time-string \"%<<%Y-%m-%d %a .+1d/3d>>\")\n:PROPERTIES:\n:STYLE: habit\n:REPEAT_TO_STATE: NEXT\n:END:\n")
        ("c" "Coding agent" entry
         (file ,(org-subfilepath "refile.org"))
         (function lzy/org-agent--capture-template-string)
         :empty-lines 1)))

(setq org-capture-templates-work
      `(("x" "Templates for work.org captures")
        ("xc" "CRI" entry (file+headline ,(concat sharedorg-directory "work.org") "CRI")
         "* TODO %?%c\n\n" :clock-in t :clock-resume t)
        ("xm" "Mics" entry (file+headline ,(concat sharedorg-directory "work.org") "Misc")
         "* TODO %?%c\n\n" :clock-in t :clock-resume t)
        ("x2" "Sev2" entry (file+headline ,(concat sharedorg-directory "work.org") "Sev2 Livesite")
         "* TODO %?\n\n" :clock-in t :clock-resume t)))

(setq org-capture-templates (append org-capture-templates org-capture-templates-work))

(defun my/org-refile-to-journal ()
  "Refile an entry to journal file's date-tree"
  (interactive)
  (require 'org-datetree)
  (let ((journal (org- subfilepath "diary.org"))
        post-date)
    (setq post-date (or (org-entry-get (point) "TIMESTAMP_IA")
                        (org-entry-get (point) "TIMESTAMP")
                        (org-read-date nil nil "")))
    (setq post-date (nthcdr 3 (parse-time-string post-date)))
    (setq post-date (list (cadr post-date)
                          (car post-date)
                          (caddr post-date)))
    (org-cut-subtree)
    (with-current-buffer (or (find-buffer-visiting journal)
                             (find-file-noselect file))
      (save-excursion
        (org-datetree-file-entry-under (current-kill 0) post-date)
        (bookmark-set "org-refile-last-stored")))
    (message "Refiled to %s" journal)))

(defun my/org-agenda-refile-to-journal ()
  "Refile the item at point to journal."
  (interactive)
  (let* ((marker (or (org-get-at-bol 'org-hd-marker)
                     (org-agenda-error)))
         (buffer (marker-buffer marker))
         (pos (marker-position marker)))
    (with-current-buffer buffer
      (save-excursion
        (save-restriction
          (widen)
          (goto-char marker)
          ;; (Org-remove-subtree-entries-from-agenda)
          (my/org-refile-to-journal)))))
  (org-agenda-redo))




;; Remove empty LOGBOOK drawers on clock out
(defun bh/remove-empty-drawer-on-clock-out ()
  (interactive)
  (save-excursion
    (beginning-of-line)
    (org-remove-empty-drawer-at "LOGBOOK" (point))))

;; (add-hook 'org-clock-out-hook 'bh/remove-empty-drawer-on-clock-out 'append)

;; Targets include this file and any file contributing to the agenda - up to 9 levels deep
(setq org-refile-targets (quote ((nil :maxlevel . 9)
                                 (org-agenda-files :maxlevel . 9))))

;; Use full outline paths for refile targets - we file directly with IDO
(setq org-refile-use-outline-path t)

;; Targets complete directly with IDO
(setq org-outline-path-complete-in-steps nil)

;; Allow refile to create parent tasks with confirmation
(setq org-refile-allow-creating-parent-nodes (quote confirm))

;; Use IDO for both buffer and file completion and ido-everywhere to t
(setq org-completion-use-ido t)
;(setq ido-everywhere t)
(setq ido-max-directory-size 100000)
(ido-mode (quote both))
;; Use the current window when visiting files and buffers with ido
(setq ido-default-file-method 'selected-window)
(setq ido-default-buffer-method 'selected-window)
;; Use the current window for indirect buffer display
(setq org-indirect-buffer-display 'current-window)

;; Refile settings
;; Exclude DONE state tasks from refile targets
(defun bh/verify-refile-target ()
  "Exclude todo keywords with a done state from refile targets"
  (not (member (nth 2 (org-heading-components)) org-done-keywords)))

(setq org-refile-target-verify-function 'bh/verify-refile-target)

(prelude-require-package 'org-super-agenda)
(org-super-agenda-mode 1)

;; Do not dim blocked tasks
(setq org-agenda-dim-blocked-tasks nil)

;; Compact the block agenda view
(setq org-agenda-compact-blocks t)

(setq org-agenda-hide-tags-regexp
      "\\|DEDICATION")

(defun planning-list (date)
  `((agenda "" ((org-agenda-start-day ,date)))
    (tags-todo "POSTPONED/!"
               ((org-agenda-overriding-header (concat "Postponed Tasks"
                                                      (if bh/hide-scheduled-and-waiting-next-tasks
                                                          ""
                                                        " (including WAITING and SCHEDULED tasks)")))
                (org-tags-match-list-sublevels 'indented)
                (org-agenda-todo-ignore-scheduled 'future)))
    (tags-todo "DEDICATION-CANCELLED-WAITING-HOLD/!"
               ((org-agenda-overriding-header "Important Project Task")
                (org-agenda-skip-function 'bh/skip-project-tasks)
                (org-tags-match-list-sublevels t)
                ;; (org-agenda-todo-ignore-scheduled bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-todo-ignore-deadlines bh/hide-scheduled-and-waiting-next-tasks)
                ;; (org-agenda-todo-ignore-with-date bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-sorting-strategy
                 '(todo-state-down effort-up category-keep))))
    (tags-todo "QUICK-DEDICATION-REFILE-CANCELLED-WAITING-HOLD/!"
               ((org-agenda-overriding-header (concat "Quick Tasks"
                                                      (if bh/hide-scheduled-and-waiting-next-tasks
                                                          ""
                                                        " (including WAITING and SCHEDULED tasks)")))
                (org-agenda-skip-function 'bh/skip-project-tasks)
                (org-agenda-todo-ignore-scheduled bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-todo-ignore-deadlines bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-todo-ignore-with-date bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-sorting-strategy
                 '(todo-state-down category-down))))
    (tags-todo "-QUICK-DEDICATION-REFILE-CANCELLED-WAITING-HOLD/!"
               ((org-agenda-overriding-header (concat "Other Tasks"
                                                      (if bh/hide-scheduled-and-waiting-next-tasks
                                                          ""
                                                        " (including WAITING and SCHEDULED tasks)")))
                (org-agenda-skip-function 'bh/skip-project-tasks)
                (org-agenda-todo-ignore-scheduled bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-todo-ignore-deadlines bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-todo-ignore-with-date bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-sorting-strategy
                 '(todo-state-down category-down))))
    (tags-todo "-CANCELLED/!"
               ((org-agenda-overriding-header "Stuck Projects")
                (org-agenda-skip-function 'bh/skip-non-stuck-projects)
                (org-agenda-sorting-strategy
                 '(category-keep))))

    (tags-todo "-REFILE-CANCELLED-WAITING-HOLD/!"
               ((org-agenda-overriding-header (concat "Project Subtasks"
                                                      (if bh/hide-scheduled-and-waiting-next-tasks
                                                          ""
                                                        " (including WAITING and SCHEDULED tasks)")))
                (org-agenda-skip-function 'bh/skip-non-project-tasks)
                (org-agenda-todo-ignore-scheduled bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-todo-ignore-deadlines bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-todo-ignore-with-date bh/hide-scheduled-and-waiting-next-tasks)
                (org-agenda-sorting-strategy
                 '(category-keep))))

    ;; (tags "-REFILE/"
    ;;       ((org-agenda-overriding-header "Tasks to Archive")
    ;;        ;; (org-agenda-skip-function 'bh/skip-non-archivable-tasks)
    ;;        (org-tags-match-list-sublevels nil)))
    ))

(defun lzy/sidebar--block-skip (keyset)
  "Skip-function used by every sidebar block. Sets the dynvars KEYSET and
TODAY globally for the agenda redo pass so `lzy/sidebar-prefix' can read
them."
  (setq lzy/sidebar--current-keyset keyset
        lzy/sidebar--current-today  (time-to-days nil))
  (lzy/keep-todo-or-ancestor-for-section keyset lzy/sidebar--current-today))

(setq org-agenda-custom-commands
      '(("A" "Coding agents"
         ((tags "AGENT/-DONE"
                ((org-agenda-overriding-header "Coding agent sessions")
                 (org-agenda-prefix-format
                  '((tags . " %i %-30:c %-7s ")))))))
        ("i" "TODO sidebar with 12 sections"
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
                    (lzy/sidebar--block-skip '(:overdue-deadline :overdue-sched))))))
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
                ((org-agenda-overriding-header "Deadline/Scheduled in next 3 months")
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
                  (lambda () (lzy/sidebar--block-skip '(:hold))))))
          (tags "LEVEL>0"
                ((org-agenda-overriding-header "Planning")
                 (org-tags-match-list-sublevels t)
                 (org-agenda-sorting-strategy '(category-keep))
                 (org-agenda-prefix-format '((tags . "%(lzy/sidebar-prefix)")))
                 (org-agenda-skip-function
                  (lambda ()
                    (setq lzy/sidebar--current-keyset
                          '(:refile :hold :today :overdue-deadline
                                    :overdue-sched :todos :deadline-week
                                    :deadline-month :sched-week :sched-month
                                    :next-3mo :far-future)
                          lzy/sidebar--current-today (time-to-days nil))
                    (lzy/keep-plan-tag-tree)))))))
        ("p" "TODOs grouped by full outline path (super-agenda)"
         alltodo ""
         ((org-super-agenda-groups '((:auto-outline-path t)))
          (org-agenda-prefix-format '((todo . "    %i ")))
          (org-agenda-overriding-header "TODOs grouped by outline path")))))

(add-hook 'org-agenda-finalize-hook
          (lambda ()
            (setq lzy/sidebar--current-keyset nil
                  lzy/sidebar--current-today  nil)))

;; Persistent right-side panel that shows the `i' agenda view.
;; The sidebar buffer itself uses standard org-agenda bindings (q, g, RET, ...).
;; Two complementary minor modes carry sidebar bindings:
;; - `lzy/org-todo-sidebar-mode' is a *global* minor mode whose keymap holds
;;   hotkeys pressed *outside* the sidebar to control it (toggle, refresh,
;;   jump-to, etc.).
;; - `lzy/org-todo-sidebar-buffer-mode' is *buffer-local* and active only
;;   inside the sidebar buffer itself; its keymap holds bindings pressed
;;   *inside* the sidebar (e.g. C-c o to open the agent at point).
(defvar lzy/org-todo-sidebar-buffer-name "*ORG Todo Sidebar*"
  "Name of the buffer used by the ORG Todo sidebar.")

(defvar lzy/org-todo-sidebar-width 60
  "Width in columns of the ORG Todo sidebar window.")

(defun lzy/org-todo-sidebar--block-empty-p (body-start body-end)
  "Non-nil if region BODY-START..BODY-END contains only separators/blanks."
  (save-excursion
    (goto-char body-start)
    (let ((empty t))
      (while (and empty (< (point) body-end))
        (let ((line (buffer-substring-no-properties
                     (line-beginning-position) (line-end-position))))
          (unless (string-match-p "\\`[[:space:]=]*\\'" line)
            (setq empty nil)))
        (forward-line 1))
      empty)))

(defvar lzy/org-todo-sidebar--prunable-headers '("Refile" "Overdue")
  "Section headers that get pruned when their block is empty.
Other sections always render their header even when empty, so the
sidebar layout stays predictable.")

(defun lzy/org-todo-sidebar--hide-empty-blocks ()
  "In the sidebar, drop empty Refile/Overdue section headers.
Runs from `org-agenda-finalize-hook'. Other sections are never
pruned -- their header stays visible even when the body is empty."
  (when (equal (buffer-name) lzy/org-todo-sidebar-buffer-name)
    (let ((inhibit-read-only t)
          headers)
      (save-excursion
        (goto-char (point-min))
        (while (not (eobp))
          (when (get-text-property (point) 'org-agenda-structural-header)
            (push (point) headers))
          (forward-line 1))
        (push (point-max) headers)
        (setq headers (nreverse headers))
        (let (pairs)
          (let ((hs headers))
            (while (cdr hs)
              ;; Pushed in forward order so `pairs' ends up back-to-front,
              ;; which means deletions don't shift earlier block positions.
              (push (cons (car hs) (cadr hs)) pairs)
              (setq hs (cdr hs))))
          (dolist (blk pairs)
            (let* ((hdr-start (car blk))
                   (next-start (cdr blk))
                   (body-start (save-excursion
                                 (goto-char hdr-start)
                                 (line-beginning-position 2)))
                   (header-text (string-trim
                                 (buffer-substring-no-properties
                                  hdr-start
                                  (save-excursion
                                    (goto-char hdr-start)
                                    (line-end-position))))))
              (when (and (member header-text
                                 lzy/org-todo-sidebar--prunable-headers)
                         (lzy/org-todo-sidebar--block-empty-p body-start
                                                              next-start))
                (delete-region hdr-start next-start)))))))))

(add-hook 'org-agenda-finalize-hook #'lzy/org-todo-sidebar--hide-empty-blocks)

(defvar lzy/org-todo-sidebar-mode-map (make-sparse-keymap)
  "Keymap for `lzy/org-todo-sidebar-mode'.
Add more hotkeys here for controlling the ORG Todo sidebar.")

;; Bind via `define-key' (mutating the existing map) so reloading the file
;; actually updates bindings -- a `defvar' value form is only evaluated on
;; first load.
(define-key lzy/org-todo-sidebar-mode-map (kbd "<f7>")    #'lzy/org-todo-sidebar-focus)
(define-key lzy/org-todo-sidebar-mode-map (kbd "C-<tab>") #'lzy/org-todo-sidebar-focus)
(define-key lzy/org-todo-sidebar-mode-map (kbd "S-<f7>")  #'lzy/org-todo-sidebar-toggle)

(define-minor-mode lzy/org-todo-sidebar-mode
  "Global minor mode providing hotkeys to control the ORG Todo sidebar."
  :global t
  :lighter " OTS"
  :keymap lzy/org-todo-sidebar-mode-map)

(defvar lzy/org-todo-sidebar-buffer-mode-map (make-sparse-keymap)
  "Keymap active inside the sidebar buffer itself.
Distinct from `lzy/org-todo-sidebar-mode-map', which is global and
controls the sidebar from elsewhere.")

(define-key lzy/org-todo-sidebar-buffer-mode-map (kbd "C-c o")
            #'lzy/org-agenda-open-agent)

(define-minor-mode lzy/org-todo-sidebar-buffer-mode
  "Minor mode active in the ORG Todo sidebar agenda buffer."
  :keymap lzy/org-todo-sidebar-buffer-mode-map)

(defun lzy/org-todo-sidebar--enable-buffer-mode ()
  "Enable `lzy/org-todo-sidebar-buffer-mode' in the sidebar buffer.
Hooked on `org-agenda-finalize-hook'; no-op in other agenda buffers."
  (when (equal (buffer-name) lzy/org-todo-sidebar-buffer-name)
    (lzy/org-todo-sidebar-buffer-mode 1)))

(add-hook 'org-agenda-finalize-hook
          #'lzy/org-todo-sidebar--enable-buffer-mode)

(defun lzy/org-todo-sidebar--window ()
  "Return the visible sidebar window, or nil."
  (let ((buf (get-buffer lzy/org-todo-sidebar-buffer-name)))
    (and buf (get-buffer-window buf))))

(defun lzy/org-todo-sidebar--marker-at-line ()
  "Return the `org-hd-marker' / `org-marker' for the agenda line at point."
  (or (org-get-at-bol 'org-marker)
      (org-get-at-bol 'org-hd-marker)))

(defun lzy/org-todo-sidebar--find-marker-line (anchor)
  "Scan current buffer for an agenda line whose marker resolves to ANCHOR.
Returns BOL position of that line, or nil. Compares by underlying
buffer + heading position (markers may be different objects after a
rebuild)."
  (when (and anchor (markerp anchor) (marker-buffer anchor))
    (let ((target-buf (marker-buffer anchor))
          (target-pos (marker-position anchor))
          found)
      (save-excursion
        (goto-char (point-min))
        (while (and (not found) (not (eobp)))
          (let ((m (lzy/org-todo-sidebar--marker-at-line)))
            (when (and m (markerp m)
                       (eq (marker-buffer m) target-buf)
                       (= (marker-position m) target-pos))
              (setq found (line-beginning-position))))
          (forward-line 1)))
      found)))

(defun lzy/org-todo-sidebar-refresh ()
  "Rebuild the sidebar agenda, anchoring cursor on the underlying
heading marker so it survives both `org-agenda-redo-all' and the
empty-section finalize-hook deletions. No-op if the buffer doesn't exist."
  (interactive)
  (when-let ((buf (get-buffer lzy/org-todo-sidebar-buffer-name)))
    (let* ((win (get-buffer-window buf))
           (anchor (and win
                        (with-current-buffer buf
                          (save-excursion
                            (goto-char (window-point win))
                            (lzy/org-todo-sidebar--marker-at-line))))))
      (save-selected-window
        (when win (select-window win))
        (with-current-buffer buf
          (org-agenda-redo-all)
          (when anchor
            (when-let ((pos (lzy/org-todo-sidebar--find-marker-line anchor)))
              (goto-char pos)
              (when win (set-window-point win pos)))))))))

(defvar lzy/--suppress-sidebar-refresh nil
  "When non-nil, `lzy/org-todo-sidebar--refresh-on-save' is a no-op.
Set transiently around org-clock-in / org-clock-out via `:around'
advice: the save triggered by `org-save-all-org-buffers' inside the
clock hook chain otherwise rebuilds the sidebar mid-operation and
trashes cursor position. The sidebar still refreshes on the next
unrelated org save or on `lzy/org-todo-sidebar-focus'.")

(defun lzy/org-todo-sidebar--refresh-on-save ()
  "Refresh the sidebar after saving an org-agenda-files buffer.
Saves of org buffers outside `org-agenda-files' can't change what
the sidebar shows, so they're skipped to avoid needless rebuilds."
  (when (and (derived-mode-p 'org-mode)
             (not lzy/--suppress-sidebar-refresh)
             buffer-file-name
             (member (file-truename buffer-file-name)
                     (mapcar #'file-truename (org-agenda-files t))))
    (lzy/org-todo-sidebar-refresh)))

(add-hook 'after-save-hook #'lzy/org-todo-sidebar--refresh-on-save)

(define-advice org-clock-in (:around (orig &rest args) lzy/suppress-sidebar-refresh)
  (let ((lzy/--suppress-sidebar-refresh t))
    (apply orig args)))

(define-advice org-clock-out (:around (orig &rest args) lzy/suppress-sidebar-refresh)
  (let ((lzy/--suppress-sidebar-refresh t))
    (apply orig args)))

(defun lzy/org-todo-sidebar-show ()
  "Open the `i' agenda view in a persistent left-side window.
Does not steal focus. If the sidebar buffer already exists, it's
re-displayed and then refreshed via `lzy/org-todo-sidebar-refresh'
so the contents are up to date."
  (interactive)
  (save-selected-window
    (let ((display-buffer-alist
           (cons `(,(regexp-quote lzy/org-todo-sidebar-buffer-name)
                   (display-buffer-in-side-window)
                   (side . left)
                   (slot . 0)
                   (window-width . ,lzy/org-todo-sidebar-width)
                   (window-parameters . ((no-delete-other-windows . t)
                                         (no-other-window . t))))
                 display-buffer-alist)))
      (if (get-buffer lzy/org-todo-sidebar-buffer-name)
          (progn
            (display-buffer lzy/org-todo-sidebar-buffer-name)
            (lzy/org-todo-sidebar-refresh))
        (let ((org-agenda-buffer-name lzy/org-todo-sidebar-buffer-name)
              (org-agenda-window-setup 'current-window))
          (org-agenda nil "i"))))
    (when-let ((win (lzy/org-todo-sidebar--window)))
      (set-window-scroll-bars win 0 nil 0 nil t))))

(defun lzy/org-todo-sidebar-hide ()
  "Close the ORG Todo sidebar window."
  (interactive)
  (when-let ((win (lzy/org-todo-sidebar--window)))
    (delete-window win)))

(defun lzy/org-todo-sidebar--clock-out-if-agent ()
  "If the running org-clock is on an :AGENT: heading, clock out.
No-op when no clock is running or the clocked task is not an
:AGENT: heading. Suppresses TODO-state changes on clock-out."
  (when (and (fboundp 'org-clocking-p) (org-clocking-p)
             (markerp org-clock-marker)
             (marker-buffer org-clock-marker))
    (let ((agent-p (ignore-errors
                     (org-with-point-at org-clock-marker
                       (member "AGENT" (org-get-tags nil t))))))
      (when agent-p
        (let ((org-clock-out-switch-to-state nil))
          (condition-case err
              (org-clock-out)
            (error (message "lzy/org-todo-sidebar-focus: clock-out failed: %s"
                            (error-message-string err)))))))))

(defun lzy/org-todo-sidebar-focus ()
  "Move into the ORG Todo sidebar, opening it if needed.
If cursor is already in the sidebar, jump back to the previously
used window while keeping the sidebar visible. Does not force a
rebuild -- the sidebar refreshes on org-agenda-file saves and when
`lzy/org-todo-sidebar-show' is called explicitly."
  (interactive)
  (let ((win (lzy/org-todo-sidebar--window)))
    (cond
     ((and win (eq win (selected-window)))
      (let ((other (get-mru-window nil nil t)))
        (when other (select-window other))))
     (win
      (lzy/org-todo-sidebar--clock-out-if-agent)
      (select-window win))
     (t
      (lzy/org-todo-sidebar--clock-out-if-agent)
      (lzy/org-todo-sidebar-show)
      (when-let ((w (lzy/org-todo-sidebar--window)))
        (select-window w))))))

(defun lzy/org-todo-sidebar-toggle ()
  "Show or hide the ORG Todo sidebar."
  (interactive)
  (if (lzy/org-todo-sidebar--window)
      (lzy/org-todo-sidebar-hide)
    (lzy/org-todo-sidebar-show)))

(lzy/org-todo-sidebar-mode 1)

;; Capture relative to the agenda item at point.
;;   M-RET -> sibling of current item (appended under the same parent)
;;   S-RET -> last child of current item (one level deeper, appended)
(defvar lzy/--agenda-capture-anchor nil
  "Marker for the agenda item that the in-flight capture is relative to.")

(defvar lzy/--agenda-capture-relation nil
  "Relation of the in-flight capture: \\='sibling or \\='child.")

(defun lzy/--agenda-capture-target ()
  "Position point for `org-capture' relative to the saved agenda anchor."
  (let ((marker lzy/--agenda-capture-anchor)
        (relation lzy/--agenda-capture-relation))
    (set-buffer (marker-buffer marker))
    (widen)
    (goto-char marker)
    (org-back-to-heading t)
    (when (eq relation 'sibling)
      ;; Move to the parent heading so org-capture's `entry' insertion
      ;; produces a sibling of the original (a last child of the parent).
      ;; If we're already at top level, fall through to point-max so the
      ;; new entry is appended at top level.
      (unless (org-up-heading-safe)
        (goto-char (point-max))))))

(defvar lzy/agenda-capture-templates
  '(("t" "TODO" entry
     (function lzy/--agenda-capture-target)
     "* TODO %?"
     :empty-lines 0)
    ("n" "Note" entry
     (function lzy/--agenda-capture-target)
     "* %?"
     :empty-lines 0)
    ("c" "Coding agent" entry
     (function lzy/--agenda-capture-target)
     (function lzy/org-agent--capture-template-string)
     :empty-lines 1))
  "Capture templates used by the agenda-relative capture commands.
Each template should target `lzy/--agenda-capture-target' so the
new entry is anchored to the agenda item at point. Add or replace
templates here -- the regular `org-capture-templates' is unaffected.")

(defun lzy/--agenda-capture--clear-anchor ()
  "Clear the agenda-capture anchor after capture finalize/abort.
Self-removing one-shot for `org-capture-after-finalize-hook' so a stale
anchor never leaks into a subsequent regular `C-c c c' capture."
  (setq lzy/--agenda-capture-anchor nil
        lzy/--agenda-capture-relation nil)
  (remove-hook 'org-capture-after-finalize-hook
               #'lzy/--agenda-capture--clear-anchor))

(defun lzy/--agenda-capture (relation)
  "Run `org-capture' against `lzy/agenda-capture-templates'.
RELATION is \\='sibling or \\='child."
  (let ((marker (or (org-get-at-bol 'org-marker)
                    (org-get-at-bol 'org-hd-marker))))
    (unless marker (user-error "No agenda item at point"))
    (setq lzy/--agenda-capture-anchor marker
          lzy/--agenda-capture-relation relation)
    (add-hook 'org-capture-after-finalize-hook
              #'lzy/--agenda-capture--clear-anchor)
    (let ((org-capture-templates lzy/agenda-capture-templates))
      (org-capture))))

(defun lzy/org-agenda-capture-sibling ()
  "Capture as a sibling of the agenda item at point (full template picker)."
  (interactive)
  (lzy/--agenda-capture 'sibling))

(defun lzy/--org-agenda-agent-line-positions ()
  "Return a list of BOL positions for agenda lines whose heading is :AGENT:.
Order is ascending by buffer position."
  (let (positions)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((marker (or (org-get-at-bol 'org-marker)
                          (org-get-at-bol 'org-hd-marker))))
          (when (and marker
                     (org-with-point-at marker
                       (member "AGENT" (org-get-tags nil t))))
            (push (line-beginning-position) positions)))
        (forward-line 1)))
    (nreverse positions)))

(defun lzy/org-agenda-next-agent ()
  "Move point to the next agenda line whose heading is tagged :AGENT:.
Wraps around at the bottom. Signals a `user-error' if there are no
:AGENT: items in the current view."
  (interactive)
  (let ((positions (lzy/--org-agenda-agent-line-positions)))
    (unless positions
      (user-error "No :AGENT: items in this view"))
    (let* ((cur (line-beginning-position))
           (next (or (seq-find (lambda (p) (> p cur)) positions)
                     (car positions))))
      (goto-char next))))

(defun lzy/org-agenda-prev-agent ()
  "Move point to the previous agenda line whose heading is tagged :AGENT:.
Wraps around at the top. Signals a `user-error' if there are no
:AGENT: items in the current view."
  (interactive)
  (let ((positions (lzy/--org-agenda-agent-line-positions)))
    (unless positions
      (user-error "No :AGENT: items in this view"))
    (let* ((cur (line-beginning-position))
           (prev (or (seq-find (lambda (p) (< p cur)) (reverse positions))
                     (car (last positions)))))
      (goto-char prev))))

(defun lzy/org-agenda-capture-child ()
  "Capture as the last child of the agenda item at point (full template picker)."
  (interactive)
  (lzy/--agenda-capture 'child))

;; Use a minor-mode keymap (not `org-agenda-mode-map') so these bindings
;; take precedence over `prelude-mode-map'. Minor-mode maps from later-loaded
;; minor modes sit at the head of `minor-mode-map-alist' and beat earlier ones.
(defvar lzy/org-agenda-extras-map (make-sparse-keymap)
  "Keymap for `lzy/org-agenda-extras-mode'.")

(define-key lzy/org-agenda-extras-map (kbd "M-<return>") #'lzy/org-agenda-capture-sibling)
(define-key lzy/org-agenda-extras-map (kbd "S-<return>") #'lzy/org-agenda-capture-child)
;; Swap `k' and `C-k': default has `k' = capture, `C-k' = kill. Make `k'
;; the destructive one (closer to dired/ibuffer muscle memory) and put
;; capture behind the chord.
(define-key lzy/org-agenda-extras-map (kbd "k")   #'org-agenda-kill)
(define-key lzy/org-agenda-extras-map (kbd "C-k") #'org-agenda-capture)
(define-key lzy/org-agenda-extras-map (kbd "M-n") #'lzy/org-agenda-next-agent)
(define-key lzy/org-agenda-extras-map (kbd "M-p") #'lzy/org-agenda-prev-agent)


(defun lzy/org-agenda--switch-to-file (marker)
  "Switch to the org buffer at MARKER and reveal the heading.
Routes through an MRU non-sidebar window when the current window is
the dedicated ORG Todo sidebar."
  (cond
   ((not (eq (selected-window) (lzy/org-todo-sidebar--window)))
    (org-agenda-switch-to))
   (t
    (let ((target (or (get-mru-window nil nil t t)
                      (get-mru-window nil nil t))))
      (unless target (user-error "No other window to switch to"))
      (select-window target)
      (switch-to-buffer (marker-buffer marker))
      (widen)
      (goto-char (marker-position marker))
      (when (derived-mode-p 'org-mode)
        (org-fold-show-entry)
        (org-fold-show-context 'agenda))))))

(defun lzy/org-agenda-switch-to (&optional file-only)
  "RET in agenda.  If the heading at point is tagged :AGENT:, open the
agent session via `lzy/org-agent-open' (unless FILE-ONLY is non-nil,
in which case fall through to file-switching).  Otherwise switch to
the heading's file.

When called from the dedicated sidebar window, the destination is
an MRU non-sidebar window."
  (interactive)
  (let* ((marker (or (org-get-at-bol 'org-marker)
                     (org-get-at-bol 'org-hd-marker)))
         (is-agent (and marker
                        (org-with-point-at marker
                          (member "AGENT" (org-get-tags nil t))))))
    (unless marker (user-error "No agenda item at point"))
    (cond
     ((and is-agent (not file-only))
      ;; `lzy/org-agent-open' picks its own destination via
      ;; `lzy/org-agent--mru-window' (excludes the sidebar), so no
      ;; manual window juggling here.
      (org-with-point-at marker
        (lzy/org-agent-open)))
     (t
      (lzy/org-agenda--switch-to-file marker)))))

(defun lzy/org-agenda-switch-to-file ()
  "Force file-switching behavior even on :AGENT: items.
Bound to `C-<return>' in the agenda extras keymap."
  (interactive)
  (lzy/org-agenda-switch-to t))

(defun lzy/org-agenda-open-agent ()
  "Open the agent for the agenda item at point.
If the heading isn't yet an :AGENT: item, promote it (gather props,
add :AGENT: tag, flip to AGNT) before launching.  See
`lzy/org-agent-open' for the promote-on-demand logic."
  (interactive)
  (let ((marker (or (org-get-at-bol 'org-marker)
                    (org-get-at-bol 'org-hd-marker))))
    (unless marker (user-error "No agenda item at point"))
    (org-with-point-at marker
      (lzy/org-agent-open))))

(define-key lzy/org-agenda-extras-map (kbd "RET")        #'lzy/org-agenda-switch-to)
(define-key lzy/org-agenda-extras-map (kbd "<C-return>") #'lzy/org-agenda-switch-to-file)

(define-minor-mode lzy/org-agenda-extras-mode
  "Extra keybindings for org-agenda buffers."
  :keymap lzy/org-agenda-extras-map)

(add-hook 'org-agenda-mode-hook #'lzy/org-agenda-extras-mode)

(defun lzy/org-agenda-disable-meow ()
  "Turn off `meow-mode' buffer-locally in org-agenda buffers."
  (when (fboundp 'meow-mode)
    (meow-mode -1)))

(add-hook 'org-agenda-mode-hook #'lzy/org-agenda-disable-meow)

;; Custom agenda command definitions
;; (setq org-agenda-custom-commands
;;       `(("a" "Action view"
;;          ((agenda "" ((org-agenda-span 'day)
;;                       (org-super-agenda-groups
;;                        '((:name "Today"
;;                           :time-grid t
;;                           :date today
;;                           :todo "TODAY"
;;                           :scheduled today
;;                           :order 1)))))
;;           (alltodo "" ((org-agenda-overriding-header "")
;;                        (org-super-agenda-groups
;;                         '(;; Each group has an implicit boolean OR operator between its selectors.
;;                           (:discard (:category "Meeting" :tag "Meeting"))
;;                           ;;(:discard ())
;;                           (:name "Deadline Today"
;;                            :deadline today
;;                            :face (:background "black"))
;;                           (:name "Urgent"
;;                                  :and (:priority>= "B" :effort< "0:05" :todo ("TODO" "NEXT"))
;;                                  :and (:priority>= "B" :effort< "0:05" :todo ("TODO" "NEXT")))
;;                           (:name "Passed Deadline"
;;                            :and (:deadline past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
;;                            :face (:background "#7f1b19"))
;;                           (:name "Passed Scheduled"
;;                                  :and (:scheduled past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
;;                                  :face (:background "#7f1b19"))
;;                           (:name "Refile"
;;                                  :and (:todo ("TODO" "WAITING" "HOLD" "NEXT")
;;                                              :tag "REFILE"))
;;                           (:name "Important"
;;                            :and (:priority>= "B" :effort> "0:06" :todo ("TODO" "NEXT")))
;;                           (:name "Small Stuffs"
;;                                  :and (:priority< "B" :effort< "0:05" :todo ("TODO" "NEXT")))

;;                           (:name "Waiting"
;;                            :todo "WAITING"
;;                            :order 9)
;;                           (:name "On hold"
;;                            :todo "HOLD"
;;                            :order 10)
;;                           (:name "Other Items"
;;                            :anything
;;                                        ;; Show this section after "Today" and "Important", because
;;                                        ;; their order is unspecified, defaulting to 0. Sections
;;                                        ;; are displayed lowest-number-first.
;;                            )))))))
;;         ("N" "Notes" tags "NOTE"
;;          ((org-agenda-overriding-header "Notes")
;;           (org-tags-match-list-sublevels t)))
;;         ("h" "Habits" tags-todo "STYLE=\"habit\""
;;          ((org-agenda-overriding-header "Habits")
;;           (org-agenda-sorting-strategy
;;            '(todo-state-down effort-up category-keep))))
;;         (" " "Today's agenda"
;;          ((agenda "" nil)
;;           (tags "REFILE"
;;                 ((org-agenda-overriding-header "Tasks to Refile")
;;                  (org-tags-match-list-sublevels nil)))
;;           ;; (tags-todo "Postponed"
;;           ;;            ((org-agenda-overriding-header "Postponed Tasks")
;;           ;;             (org-agenda-skip-function 'bh/skip-non-tasks)
;;           ;;             (org-tags-match-list-sublevels 'indented)
;;           ;;             (org-agenda-todo-ignore-scheduled 'future)))
;;           (tags-todo "Quick"
;;                      ((org-agenda-overriding-header (concat "Quick Tasks"
;;                                                             (if bh/hide-scheduled-and-waiting-next-tasks
;;                                                                 ""
;;                                                               " (including WAITING and SCHEDULED tasks)")))
;;                       (org-agenda-skip-function 'bh/skip-non-tasks)
;;                       (org-tags-match-list-sublevels nil)
;;                       (org-agenda-todo-ignore-scheduled bh/hide-scheduled-and-waiting-next-tasks)
;;                       (org-agenda-todo-ignore-deadlines bh/hide-scheduled-and-waiting-next-tasks)))
;;           )
;;          nil)
;;         ("o" "tomorrow planning"
;;          ,(planning-list "+1d")
;;          nil)
;;         ("g" "today planning"
;;          ,(planning-list "")
;;          nil)
;;         )
;;         )

(defun bh/org-auto-exclude-function (tag)
  "Automatic task exclusion in the agenda with / RET"
  (and (cond
        ((string= tag "hold")
         t)
        ((string= tag "farm")
         t))
       (concat "-" tag)))

(setq org-agenda-auto-exclude-function 'bh/org-auto-exclude-function)

;;
;; Resume clocking task when emacs is restarted
(org-clock-persistence-insinuate)
;;
;; Show lot of clocking history so it's easy to pick items off the C-F11 list
(setq org-clock-history-length 23)
;; Resume clocking task on clock-in if the clock is open
(setq org-clock-in-resume t)
;; Change tasks to NEXT when clocking in
(setq org-clock-in-switch-to-state 'bh/clock-in-to-next)
;; Separate drawers for clocking and logs
(setq org-drawers (quote ("PROPERTIES" "LOGBOOK")))
;; Save clock data and state changes and notes in the LOGBOOK drawer
(setq org-clock-into-drawer t)
;; Sometimes I change tasks I'm clocking quickly - this removes clocked tasks with 0:00 duration
(setq org-clock-out-remove-zero-time-clocks t)
;; Clock out when moving task to a done state
(setq org-clock-out-when-done t)
;; Save the running clock and all clock history when exiting Emacs, load it on startup
(setq org-clock-persist t)
;; Do not prompt to resume an active clock
(setq org-clock-persist-query-resume nil)
;; Enable auto clock resolution for finding open clocks
(setq org-clock-auto-clock-resolution (quote when-no-clock-is-running))
;; Include current clocking task in clock reports
(setq org-clock-report-include-clocking-task t)

(setq bh/keep-clock-running nil)

(defun bh/clock-in-to-next (kw)
  "Switch a task from TODO to NEXT when clocking in.
Skips capture tasks, projects, and subprojects.
Switch projects and subprojects from NEXT back to TODO"
  (when (not (and (boundp 'org-capture-mode) org-capture-mode))
    (cond
     ((and (member (org-get-todo-state) (list "TODO"))
           (bh/is-task-p))
      "NEXT")
     ((and (member (org-get-todo-state) (list "NEXT"))
           (bh/is-project-p))
      "TODO"))))

(defun bh/find-project-task ()
  "Move point to the parent (project) task if any"
  (save-restriction
    (widen)
    (let ((parent-task (save-excursion (org-back-to-heading 'invisible-ok) (point))))
      (while (org-up-heading-safe)
        (when (member (nth 2 (org-heading-components)) org-todo-keywords-1)
          (setq parent-task (point))))
      (goto-char parent-task)
      parent-task)))

(defun bh/punch-in (arg)
  "Start continuous clocking and set the default task to the
selected task.  If no task is selected set the Organization task
as the default task."
  (interactive "p")
  (setq bh/keep-clock-running t)
  (if (equal major-mode 'org-agenda-mode)
      ;;
      ;; We're in the agenda
      ;;
      (let* ((marker (org-get-at-bol 'org-hd-marker))
             (tags (org-with-point-at marker (org-get-tags-at))))
        (if (and (eq arg 4) tags)
            (org-agenda-clock-in '(16))
          (bh/clock-in-organization-task-as-default)))
    ;;
    ;; We are not in the agenda
    ;;
    (save-restriction
      (widen)
                                        ; Find the tags on the current task
      (if (and (equal major-mode 'org-mode) (not (org-before-first-heading-p)) (eq arg 4))
          (org-clock-in '(16))
        (bh/clock-in-organization-task-as-default)))))

(defun bh/punch-out ()
  (interactive)
  (setq bh/keep-clock-running nil)
  (when (org-clock-is-active)
    (org-clock-out))
  (org-agenda-remove-restriction-lock))

(defun bh/clock-in-default-task ()
  (save-excursion
    (org-with-point-at org-clock-default-task
      (org-clock-in))))

(defun bh/clock-in-parent-task ()
  "Move point to the parent (project) task if any and clock in"
  (let ((parent-task))
    (save-excursion
      (save-restriction
        (widen)
        (while (and (not parent-task) (org-up-heading-safe))
          (when (member (nth 2 (org-heading-components)) org-todo-keywords-1)
            (setq parent-task (point))))
        (if parent-task
            (org-with-point-at parent-task
              (org-clock-in))
          (when bh/keep-clock-running
            (bh/clock-in-default-task)))))))

(defvar bh/organization-task-id "eb155a82-92b2-4f25-a3c6-0304591af2f9")

(defun bh/clock-in-organization-task-as-default ()
  (interactive)
  (org-with-point-at (org-id-find bh/organization-task-id 'marker)
    (org-clock-in '(16))))

(defun bh/clock-out-maybe ()
  (when (and bh/keep-clock-running
             (not org-clock-clocking-in)
             (marker-buffer org-clock-default-task)
             (not org-clock-resolving-clocks-due-to-idleness))
    (bh/clock-in-parent-task)))

(add-hook 'org-clock-out-hook 'bh/clock-out-maybe 'append)

(require 'org-id)
(defun bh/clock-in-task-by-id (id)
  "Clock in a task by id"
  (org-with-point-at (org-id-find id 'marker)
    (org-clock-in nil)))

(defun bh/clock-in-last-task (arg)
  "Clock in the interrupted task if there is one
Skip the default task and get the next one.
A prefix arg forces clock in of the default task."
  (interactive "p")
  (let ((clock-in-to-task
         (cond
          ((eq arg 4) org-clock-default-task)
          ((and (org-clock-is-active)
                (equal org-clock-default-task (cadr org-clock-history)))
           (caddr org-clock-history))
          ((org-clock-is-active) (cadr org-clock-history))
          ((equal org-clock-default-task (car org-clock-history)) (cadr org-clock-history))
          (t (car org-clock-history)))))
    (widen)
    (org-with-point-at clock-in-to-task
      (org-clock-in nil))))

(setq org-time-stamp-rounding-minutes (quote (1 1)))

(setq org-agenda-clock-consistency-checks
      (quote (:max-duration "4:00"
                            :min-duration 0
                            :max-gap 0
                            :gap-ok-around ("4:00"))))

;; Sometimes I change tasks I'm clocking quickly - this removes clocked tasks with 0:00 duration
(setq org-clock-out-remove-zero-time-clocks t)

;; Agenda clock report parameters
(setq org-agenda-clockreport-parameter-plist
      (quote (:link t :maxlevel 5 :fileskip0 t :compact t :narrow 80)))

                                        ; Set default column view headings: Task Effort Clock_Summary
(setq org-columns-default-format "%80ITEM(Task) %10Effort(Effort){:} %10CLOCKSUM")

                                        ; global Effort estimate values
                                        ; global STYLE property values for completion
(setq org-global-properties (quote (("Effort_ALL" . "0:15 0:30 0:45 1:00 2:00 3:00 4:00 5:00 6:00 0:00")
                                    ("STYLE_ALL" . "habit"))))

;; Agenda log mode items to display (closed and state changes by default)
(setq org-agenda-log-mode-items (quote (clock)))

                                        ; Tags with fast selection keys
(setq org-tag-alist (quote ((:startgroup)
                            ("@errand" . ?e)
                            ("@office" . ?o)
                            ("@home" . ?H)
                            ("@farm" . ?f)
                            (:endgroup)
                            ("WAITING" . ?w)
                            ("HOLD" . ?h)
                            ("PERSONAL" . ?P)
                            ("WORK" . ?W)
                            ("FARM" . ?F)
                            ("ORG" . ?O)
                            ("NORANG" . ?N)
                            ("crypt" . ?E)
                            ("NOTE" . ?n)
                            ("CANCELLED" . ?c)
                            ("FLAGGED" . ??))))

                                        ; Allow setting single tags without the menu
(setq org-fast-tag-selection-single-key (quote expert))

                                        ; For tag searches ignore tasks with scheduled and deadline dates
(setq org-agenda-tags-todo-honor-ignore-options t)

;; (require 'bbdb)
;; (require 'bbdb-com)

;; (global-set-key (kbd "<f9> p") 'bh/phone-call)

;; ;;
;; ;; Phone capture template handling with BBDB lookup
;; ;; Adapted from code by Gregory J. Grubbs
;; (defun bh/phone-call ()
;;   "Return name and company info for caller from bbdb lookup"
;;   (interactive)
;;   (let* (name rec caller)
;;     (setq name (completing-read "Who is calling? "
;;                                 (bbdb-hashtable)
;;                                 'bbdb-completion-predicate
;;                                 'confirm))
;;     (when (> (length name) 0)
;;       ; Something was supplied - look it up in bbdb
;;       (setq rec
;;             (or (first
;;                  (or (bbdb-search (bbdb-records) name nil nil)
;;                      (bbdb-search (bbdb-records) nil name nil)))
;;                 name)))

;;     ; Build the bbdb link if we have a bbdb record, otherwise just return the name
;;     (setq caller (cond ((and rec (vectorp rec))
;;                         (let ((name (bbdb-record-name rec))
;;                               (company (bbdb-record-company rec)))
;;                           (concat "[[bbdb:"
;;                                   name "]["
;;                                   name "]]"
;;                                   (when company
;;                                     (concat " - " company)))))
;;                        (rec)
;;                        (t "NameOfCaller")))
;;     (insert caller)))

(setq org-agenda-span 'day)

(setq org-stuck-projects (quote ("" nil nil "")))

(defun bh/is-project-p ()
  "Any task with a todo keyword subtask"
  (save-restriction
    (widen)
    (let ((has-subtask)
          (subtree-end (save-excursion (org-end-of-subtree t)))
          (is-a-task (member (nth 2 (org-heading-components)) org-todo-keywords-1)))
      (save-excursion
        (forward-line 1)
        (while (and (not has-subtask)
                    (< (point) subtree-end)
                    (re-search-forward "^\*+ " subtree-end t))
          (when (member (org-get-todo-state) (seq-take org-todo-keywords-1 2))
            (setq has-subtask t))))
      (and is-a-task has-subtask))))

(defun bh/is-project-subtree-p ()
  "Any task with a todo keyword that is in a project subtree.
Callers of this function already widen the buffer view."
  (let ((task (save-excursion (org-back-to-heading 'invisible-ok)
                              (point))))
    (save-excursion
      (bh/find-project-task)
      (if (equal (point) task)
          nil
        t))))

(defun bh/is-task-p ()
  "Any task with a todo keyword and no subtask"
  (save-restriction
    (widen)
    (let ((has-subtask)
          (subtree-end (save-excursion (org-end-of-subtree t)))
          (is-a-task (member (nth 2 (org-heading-components)) org-todo-keywords-1)))
      (save-excursion
        (forward-line 1)
        (while (and (not has-subtask)
                    (< (point) subtree-end)
                    (re-search-forward "^\*+ " subtree-end t))
          (when (member (org-get-todo-state) org-todo-keywords-1)
            (setq has-subtask t))))
      (and is-a-task (not has-subtask)))))

(defun bh/is-subproject-p ()
  "Any task which is a subtask of another project"
  (let ((is-subproject)
        (is-a-task (member (nth 2 (org-heading-components)) org-todo-keywords-1)))
    (save-excursion
      (while (and (not is-subproject) (org-up-heading-safe))
        (when (member (nth 2 (org-heading-components)) org-todo-keywords-1)
          (setq is-subproject t))))
    (and is-a-task is-subproject)))

(defun bh/list-sublevels-for-projects-indented ()
  "Set org-tags-match-list-sublevels so when restricted to a subtree we list all subtasks.
  This is normally used by skipping functions where this variable is already local to the agenda."
  (if (marker-buffer org-agenda-restrict-begin)
      (setq org-tags-match-list-sublevels 'indented)
    (setq org-tags-match-list-sublevels nil))
  nil)

(defun bh/list-sublevels-for-projects ()
  "Set org-tags-match-list-sublevels so when restricted to a subtree we list all subtasks.
  This is normally used by skipping functions where this variable is already local to the agenda."
  (if (marker-buffer org-agenda-restrict-begin)
      (setq org-tags-match-list-sublevels t)
    (setq org-tags-match-list-sublevels nil))
  nil)

(defvar bh/hide-scheduled-and-waiting-next-tasks t)

(defun bh/toggle-next-task-display ()
  (interactive)
  (setq bh/hide-scheduled-and-waiting-next-tasks (not bh/hide-scheduled-and-waiting-next-tasks))
  (when  (equal major-mode 'org-agenda-mode)
    (org-agenda-redo))
  (message "%s WAITING and SCHEDULED NEXT Tasks" (if bh/hide-scheduled-and-waiting-next-tasks "Hide" "Show")))

(defun bh/skip-stuck-projects ()
  "Skip trees that are not stuck projects"
  (save-restriction
    (widen)
    (let ((next-headline (save-excursion (or (outline-next-heading) (point-max)))))
      (if (bh/is-project-p)
          (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
                 (has-next ))
            (save-excursion
              (forward-line 1)
              (while (and (not has-next) (< (point) subtree-end) (re-search-forward "^\\*+ NEXT " subtree-end t))
                (unless (member "WAITING" (org-get-tags-at))
                  (setq has-next t))))
            (if has-next
                nil
              next-headline)) ; a stuck project, has subtasks but no next task
        nil))))

(defun bh/skip-non-stuck-projects ()
  "Skip trees that are not stuck projects"
  ;; (bh/list-sublevels-for-projects-indented)
  (save-restriction
    (widen)
    (let ((next-headline (save-excursion (or (outline-next-heading) (point-max)))))
      (if (bh/is-project-p)
          (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
                 (has-next ))
            (save-excursion
              (forward-line 1)
              (while (and (not has-next) (< (point) subtree-end) (re-search-forward "^\\*+ NEXT " subtree-end t))
                (unless (member "WAITING" (org-get-tags-at))
                  (setq has-next t))))
            (if has-next
                next-headline
              nil)) ; a stuck project, has subtasks but no next task
        next-headline))))

(defun bh/skip-non-projects ()
  "Skip trees that are not projects"
  ;; (bh/list-sublevels-for-projects-indented)
  (if (save-excursion (bh/skip-non-stuck-projects))
      (save-restriction
        (widen)
        (let ((subtree-end (save-excursion (org-end-of-subtree t))))
          (cond
           ((bh/is-project-p)
            nil)
           ((and (bh/is-project-subtree-p) (not (bh/is-task-p)))
            nil)
           (t
            subtree-end))))
    (save-excursion (org-end-of-subtree t))))

(defun bh/skip-non-tasks ()
  "Show non-project tasks.
Skip project and sub-project tasks, habits, and project related tasks."
  (save-restriction
    (widen)
    (let ((next-headline (save-excursion (or (outline-next-heading) (point-max)))))
      (cond
       ((bh/is-task-p)
        nil)
       (t
        next-headline)))))

(defun bh/skip-project-trees-and-habits ()
  "Skip trees that are projects"
  (save-restriction
    (widen)
    (let ((subtree-end (save-excursion (org-end-of-subtree t))))
      (cond
       ((bh/is-project-p)
        subtree-end)
       ((org-is-habit-p)
        subtree-end)
       (t
        nil)))))

(defun bh/skip-projects-and-habits-and-single-tasks ()
  "Skip trees that are projects, tasks that are habits, single non-project tasks"
  (save-restriction
    (widen)
    (let ((next-headline (save-excursion (or (outline-next-heading) (point-max)))))
      (cond
       ((org-is-habit-p)
        next-headline)
       ((and bh/hide-scheduled-and-waiting-next-tasks
             (member "WAITING" (org-get-tags-at)))
        next-headline)
       ((bh/is-project-p)
        next-headline)
       ((and (bh/is-task-p) (not (bh/is-project-subtree-p)))
        next-headline)
       (t
        nil)))))

(defun bh/skip-project-tasks-maybe ()
  "Show tasks related to the current restriction.
When restricted to a project, skip project and sub project tasks, habits, NEXT tasks, and loose tasks.
When not restricted, skip project and sub-project tasks, habits, and project related tasks."
  (save-restriction
    (widen)
    (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
           (next-headline (save-excursion (or (outline-next-heading) (point-max))))
           (limit-to-project (marker-buffer org-agenda-restrict-begin)))
      (cond
       ((bh/is-project-p)
        next-headline)
       ((org-is-habit-p)
        subtree-end)
       ((and (not limit-to-project)
             (bh/is-project-subtree-p))
        subtree-end)
       ((and limit-to-project
             (bh/is-project-subtree-p)
             (member (org-get-todo-state) (list "NEXT")))
        subtree-end)
       (t
        nil)))))

(defun bh/skip-project-tasks ()
  "Show non-project tasks.
Skip project and sub-project tasks, habits, and project related tasks."
  (save-restriction
    (widen)
    (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
           (next-task (save-excursion
                        (forward-line 1)
                        (beginning-of-line)
                        (if (< (point) subtree-end)
                            (progn
                              (re-search-forward "^\*+ " subtree-end t)
                              (forward-line 0)
                              (point))
                          (point)))))
      (cond
       ((bh/is-project-p)
        next-task)
       ;; ((org-is-habit-p)
       ;;  subtree-end)
       ;; ((bh/is-project-subtree-p)
       ;;  subtree-end)
       (t
        nil)))))

(defun bh/skip-non-project-tasks ()
  "Show project tasks.
Skip project and sub-project tasks, habits, and loose non-project tasks."
  (save-restriction
    (widen)
    (let* ((subtree-end (save-excursion (org-end-of-subtree t)))
           (next-headline (save-excursion (or (outline-next-heading) (point-max)))))
      (cond
       ((bh/is-project-p)
        next-headline)
       ((org-is-habit-p)
        subtree-end)
       ((and (bh/is-project-subtree-p)
             (member (org-get-todo-state) (list "NEXT")))
        subtree-end)
       ((not (bh/is-project-subtree-p))
        subtree-end)
       (t
        nil)))))

(defun bh/skip-projects-and-habits ()
  "Skip trees that are projects and tasks that are habits"
  (save-restriction
    (widen)
    (let ((subtree-end (save-excursion (org-end-of-subtree t))))
      (cond
       ((bh/is-project-p)
        subtree-end)
       ((org-is-habit-p)
        subtree-end)
       (t
        nil)))))

(defun bh/skip-non-subprojects ()
  "Skip trees that are not projects"
  (let ((next-headline (save-excursion (outline-next-heading))))
    (if (bh/is-subproject-p)
        nil
      next-headline)))

(setq org-archive-mark-done nil)
(setq org-archive-location "%s_archive::* Archived Tasks")

(defun bh/skip-non-archivable-tasks ()
  "Skip trees that are not available for archiving"
  (save-restriction
    (widen)
    ;; Consider only tasks with done todo headings as archivable candidates
    (let ((next-headline (save-excursion (or (outline-next-heading) (point-max))))
          (subtree-end (save-excursion (org-end-of-subtree t))))
      (if (member (org-get-todo-state) org-todo-keywords-1)
          (if (member (org-get-todo-state) org-done-keywords)
              (let* ((daynr (string-to-int (format-time-string "%d" (current-time))))
                     (a-month-ago (* 60 60 24 (+ daynr 1)))
                     (last-month (format-time-string "%Y-%m-" (time-subtract (current-time) (seconds-to-time a-month-ago))))
                     (this-month (format-time-string "%Y-%m-" (current-time)))
                     (subtree-is-current (save-excursion
                                           (forward-line 1)
                                           (and (< (point) subtree-end)
                                                (re-search-forward (concat last-month "\\|" this-month) subtree-end t)))))
                (if subtree-is-current
                    subtree-end ; Has a date in this month or last month, skip it
                  nil))  ; available to archive
            (or subtree-end (point-max)))
        next-headline))))

(setq org-alphabetical-lists t)

;; Explicitly load required exporters
(require 'ox-html)
(require 'ox-latex)
(require 'ox-ascii)

;; (setq org-ditaa-jar-path "~/git/org-mode/contrib/scripts/ditaa.jar")
;; (setq org-plantuml-jar-path "~/java/plantuml.jar")

;; (add-hook 'org-babel-after-execute-hook 'bh/display-inline-images 'append)

;;                                         ; Make babel results blocks lowercase
;; (setq org-babel-results-keyword "results")

;; (defun bh/display-inline-images ()
;;   (condition-case nil
;;       (org-display-inline-images)
;;     (error nil)))

;; (org-babel-do-load-languages
;;  (quote org-babel-load-languages)
;;  (quote ((emacs-lisp . t)
;;          (dot . t)
;;          (ditaa . t)
;;          (R . t)
;;          (python . t)
;;          (ruby . t)
;;          (gnuplot . t)
;;          (clojure . t)
;;          (sh . t)
;;          (ledger . t)
;;          (org . t)
;;          (plantuml . t)
;;          (latex . t))))

;;                                         ; Do not prompt to confirm evaluation
;;                                         ; This may be dangerous - make sure you understand the consequences
;;                                         ; of setting this -- see the docstring for details
;; (setq org-confirm-babel-evaluate nil)

                                        ; Use fundamental mode when editing plantuml blocks with C-c '
(add-to-list 'org-src-lang-modes (quote ("plantuml" . fundamental)))

;; Don't enable this because it breaks access to emacs from my Android phone
(setq org-startup-with-inline-images nil)

                                        ; experimenting with docbook exports - not finished
(setq org-export-docbook-xsl-fo-proc-command "fop %s %s")
(setq org-export-docbook-xslt-proc-command "xsltproc --output %s /usr/share/xml/docbook/stylesheet/nwalsh/fo/docbook.xsl %s")
                                        ;
                                        ; Inline images in HTML instead of producting links to the image
(setq org-html-inline-images t)
                                        ; Do not use sub or superscripts - I currently don't need this functionality in my documents
(setq org-export-with-sub-superscripts nil)
                                        ; Use org.css from the norang website for export document stylesheets
(setq org-html-head-extra "<link rel=\"stylesheet\" href=\"http://doc.norang.ca/org.css\" type=\"text/css\" />")
(setq org-html-head-include-default-style nil)
                                        ; Do not generate internal css formatting for HTML exports
(setq org-export-htmlize-output-type (quote css))
                                        ; Export with LaTeX fragments
(setq org-export-with-LaTeX-fragments t)
                                        ; Increase default number of headings to export
(setq org-export-headline-levels 6)

                                        ; List of projects
                                        ; norang       - http://www.norang.ca/
                                        ; doc          - http://doc.norang.ca/
                                        ; org-mode-doc - http://doc.norang.ca/org-mode.html and associated files
                                        ; org          - miscellaneous todo lists for publishing
(setq org-publish-project-alist
                                        ;
                                        ; http://www.norang.ca/  (norang website)
                                        ; norang-org are the org-files that generate the content
                                        ; norang-extra are images and css files that need to be included
                                        ; norang is the top-level project that gets published
      (quote (("norang-org"
               :base-directory "~/git/www.norang.ca"
               :publishing-directory "/ssh:www-data@www:~/www.norang.ca/htdocs"
               :recursive t
               :table-of-contents nil
               :base-extension "org"
               :publishing-function org-html-publish-to-html
               :style-include-default nil
               :section-numbers nil
               :table-of-contents nil
               :html-head "<link rel=\"stylesheet\" href=\"norang.css\" type=\"text/css\" />"
               :author-info nil
               :creator-info nil)
              ("norang-extra"
               :base-directory "~/git/www.norang.ca/"
               :publishing-directory "/ssh:www-data@www:~/www.norang.ca/htdocs"
               :base-extension "css\\|pdf\\|png\\|jpg\\|gif"
               :publishing-function org-publish-attachment
               :recursive t
               :author nil)
              ("norang"
               :components ("norang-org" "norang-extra"))
                                        ;
                                        ; http://doc.norang.ca/  (norang website)
                                        ; doc-org are the org-files that generate the content
                                        ; doc-extra are images and css files that need to be included
                                        ; doc is the top-level project that gets published
              ("doc-org"
               :base-directory "~/git/doc.norang.ca/"
               :publishing-directory "/ssh:www-data@www:~/doc.norang.ca/htdocs"
               :recursive nil
               :section-numbers nil
               :table-of-contents nil
               :base-extension "org"
               :publishing-function (org-html-publish-to-html org-org-publish-to-org)
               :style-include-default nil
               :html-head "<link rel=\"stylesheet\" href=\"/org.css\" type=\"text/css\" />"
               :author-info nil
               :creator-info nil)
              ("doc-extra"
               :base-directory "~/git/doc.norang.ca/"
               :publishing-directory "/ssh:www-data@www:~/doc.norang.ca/htdocs"
               :base-extension "css\\|pdf\\|png\\|jpg\\|gif"
               :publishing-function org-publish-attachment
               :recursive nil
               :author nil)
              ("doc"
               :components ("doc-org" "doc-extra"))
              ("doc-private-org"
               :base-directory "~/git/doc.norang.ca/private"
               :publishing-directory "/ssh:www-data@www:~/doc.norang.ca/htdocs/private"
               :recursive nil
               :section-numbers nil
               :table-of-contents nil
               :base-extension "org"
               :publishing-function (org-html-publish-to-html org-org-publish-to-org)
               :style-include-default nil
               :html-head "<link rel=\"stylesheet\" href=\"/org.css\" type=\"text/css\" />"
               :auto-sitemap t
               :sitemap-filename "index.html"
               :sitemap-title "Norang Private Documents"
               :sitemap-style "tree"
               :author-info nil
               :creator-info nil)
              ("doc-private-extra"
               :base-directory "~/git/doc.norang.ca/private"
               :publishing-directory "/ssh:www-data@www:~/doc.norang.ca/htdocs/private"
               :base-extension "css\\|pdf\\|png\\|jpg\\|gif"
               :publishing-function org-publish-attachment
               :recursive nil
               :author nil)
              ("doc-private"
               :components ("doc-private-org" "doc-private-extra"))
                                        ;
                                        ; Miscellaneous pages for other websites
                                        ; org are the org-files that generate the content
              ("org-org"
               :base-directory "~/org/"
               :publishing-directory "/ssh:www-data@www:~/org"
               :recursive t
               :section-numbers nil
               :table-of-contents nil
               :base-extension "org"
               :publishing-function org-html-publish-to-html
               :style-include-default nil
               :html-head "<link rel=\"stylesheet\" href=\"/org.css\" type=\"text/css\" />"
               :author-info nil
               :creator-info nil)
                                        ;
                                        ; http://doc.norang.ca/  (norang website)
                                        ; org-mode-doc-org this document
                                        ; org-mode-doc-extra are images and css files that need to be included
                                        ; org-mode-doc is the top-level project that gets published
                                        ; This uses the same target directory as the 'doc' project
              ("org-mode-doc-org"
               :base-directory "~/git/org-mode-doc/"
               :publishing-directory "/ssh:www-data@www:~/doc.norang.ca/htdocs"
               :recursive t
               :section-numbers nil
               :table-of-contents nil
               :base-extension "org"
               :publishing-function (org-html-publish-to-html)
               :plain-source t
               :htmlized-source t
               :style-include-default nil
               :html-head "<link rel=\"stylesheet\" href=\"/org.css\" type=\"text/css\" />"
               :author-info nil
               :creator-info nil)
              ("org-mode-doc-extra"
               :base-directory "~/git/org-mode-doc/"
               :publishing-directory "/ssh:www-data@www:~/doc.norang.ca/htdocs"
               :base-extension "css\\|pdf\\|png\\|jpg\\|gif\\|org"
               :publishing-function org-publish-attachment
               :recursive t
               :author nil)
              ("org-mode-doc"
               :components ("org-mode-doc-org" "org-mode-doc-extra"))
                                        ;
                                        ; http://doc.norang.ca/  (norang website)
                                        ; org-mode-doc-org this document
                                        ; org-mode-doc-extra are images and css files that need to be included
                                        ; org-mode-doc is the top-level project that gets published
                                        ; This uses the same target directory as the 'doc' project
              ("tmp-org"
               :base-directory "/tmp/publish/"
               :publishing-directory "/ssh:www-data@www:~/www.norang.ca/htdocs/tmp"
               :recursive t
               :section-numbers nil
               :table-of-contents nil
               :base-extension "org"
               :publishing-function (org-html-publish-to-html org-org-publish-to-org)
               :html-head "<link rel=\"stylesheet\" href=\"http://doc.norang.ca/org.css\" type=\"text/css\" />"
               :plain-source t
               :htmlized-source t
               :style-include-default nil
               :auto-sitemap t
               :sitemap-filename "index.html"
               :sitemap-title "Test Publishing Area"
               :sitemap-style "tree"
               :author-info t
               :creator-info t)
              ("tmp-extra"
               :base-directory "/tmp/publish/"
               :publishing-directory "/ssh:www-data@www:~/www.norang.ca/htdocs/tmp"
               :base-extension "css\\|pdf\\|png\\|jpg\\|gif"
               :publishing-function org-publish-attachment
               :recursive t
               :author nil)
              ("tmp"
               :components ("tmp-org" "tmp-extra")))))

                                        ; I'm lazy and don't want to remember the name of the project to publish when I modify
                                        ; a file that is part of a project.  So this function saves the file, and publishes
                                        ; the project that includes this file
                                        ;
                                        ; It's bound to C-S-F12 so I just edit and hit C-S-F12 when I'm done and move on to the next thing
(defun bh/save-then-publish (&optional force)
  (interactive "P")
  (save-buffer)
  (org-save-all-org-buffers)
  (let ((org-html-head-extra)
        (org-html-validation-link "<a href=\"http://validator.w3.org/check?uri=referer\">Validate XHTML 1.0</a>"))
    (org-publish-current-project force)))

(global-set-key (kbd "C-s-<f12>") 'bh/save-then-publish)

(setq org-latex-listings t)

(setq org-html-xml-declaration (quote (("html" . "")
                                       ("was-html" . "<?xml version=\"1.0\" encoding=\"%s\"?>")
                                       ("php" . "<?php echo \"<?xml version=\\\"1.0\\\" encoding=\\\"%s\\\" ?>\"; ?>"))))

(setq org-export-allow-BIND t)

;; ; Erase all reminders and rebuilt reminders for today from the agenda
;; (defun bh/org-agenda-to-appt ()
;;   (interactive)
;;   (setq appt-time-msg-list nil)
;;   (org-agenda-to-appt))

;; ; Rebuild the reminders everytime the agenda is displayed
;; (add-hook 'org-finalize-agenda-hook 'bh/org-agenda-to-appt 'append)

;; ; This is at the end of my .emacs - so appointments are set up when Emacs starts
;; (bh/org-agenda-to-appt)

;; ; Activate appointments so we get notifications
;; (appt-activate t)

;; ; If we leave Emacs running overnight - reset the appointments one minute after midnight
;; (run-at-time "24:01" nil 'bh/org-agenda-to-appt)

;; Enable abbrev-mode
(add-hook 'org-mode-hook (lambda () (abbrev-mode 1)))

;; Skeletons
;;
;; sblk - Generic block #+begin_FOO .. #+end_FOO
(define-skeleton skel-org-block
  "Insert an org block, querying for type."
  "Type: "
  "#+begin_" str "\n"
  _ - \n
  "#+end_" str "\n")

(define-abbrev org-mode-abbrev-table "sblk" "" 'skel-org-block)

;; splantuml - PlantUML Source block
(define-skeleton skel-org-block-plantuml
  "Insert a org plantuml block, querying for filename."
  "File (no extension): "
  "#+begin_src plantuml :file " str ".png :cache yes\n"
  _ - \n
  "#+end_src\n")

(define-abbrev org-mode-abbrev-table "splantuml" "" 'skel-org-block-plantuml)

(define-skeleton skel-org-block-plantuml-activity
  "Insert a org plantuml block, querying for filename."
  "File (no extension): "
  "#+begin_src plantuml :file " str "-act.png :cache yes :tangle " str "-act.txt\n"
  (bh/plantuml-reset-counters)
  "@startuml\n"
  "skinparam activity {\n"
  "BackgroundColor<<New>> Cyan\n"
  "}\n\n"
  "title " str " - \n"
  "note left: " str "\n"
  "(*) --> \"" str "\"\n"
  "--> (*)\n"
  _ - \n
  "@enduml\n"
  "#+end_src\n")

(defvar bh/plantuml-if-count 0)

(defun bh/plantuml-if ()
  (incf bh/plantuml-if-count)
  (number-to-string bh/plantuml-if-count))

(defvar bh/plantuml-loop-count 0)

(defun bh/plantuml-loop ()
  (incf bh/plantuml-loop-count)
  (number-to-string bh/plantuml-loop-count))

(defun bh/plantuml-reset-counters ()
  (setq bh/plantuml-if-count 0
        bh/plantuml-loop-count 0)
  "")

(define-abbrev org-mode-abbrev-table "sact" "" 'skel-org-block-plantuml-activity)

(define-skeleton skel-org-block-plantuml-activity-if
  "Insert a org plantuml block activity if statement"
  ""
  "if \"\" then\n"
  "  -> [condition] ==IF" (setq ifn (bh/plantuml-if)) "==\n"
  "  --> ==IF" ifn "M1==\n"
  "  -left-> ==IF" ifn "M2==\n"
  "else\n"
  "end if\n"
  "--> ==IF" ifn "M2==")

(define-abbrev org-mode-abbrev-table "sif" "" 'skel-org-block-plantuml-activity-if)

(define-skeleton skel-org-block-plantuml-activity-for
  "Insert a org plantuml block activity for statement"
  "Loop for each: "
  "--> ==LOOP" (setq loopn (bh/plantuml-loop)) "==\n"
  "note left: Loop" loopn ": For each " str "\n"
  "--> ==ENDLOOP" loopn "==\n"
  "note left: Loop" loopn ": End for each " str "\n" )

(define-abbrev org-mode-abbrev-table "sfor" "" 'skel-org-block-plantuml-activity-for)

(define-skeleton skel-org-block-plantuml-sequence
  "Insert a org plantuml activity diagram block, querying for filename."
  "File appends (no extension): "
  "#+begin_src plantuml :file " str "-seq.png :cache yes :tangle " str "-seq.txt\n"
  "@startuml\n"
  "title " str " - \n"
  "actor CSR as \"Customer Service Representative\"\n"
  "participant CSMO as \"CSM Online\"\n"
  "participant CSMU as \"CSM Unix\"\n"
  "participant NRIS\n"
  "actor Customer"
  _ - \n
  "@enduml\n"
  "#+end_src\n")

(define-abbrev org-mode-abbrev-table "sseq" "" 'skel-org-block-plantuml-sequence)

;; sdot - Graphviz DOT block
(define-skeleton skel-org-block-dot
  "Insert a org graphviz dot block, querying for filename."
  "File (no extension): "
  "#+begin_src dot :file " str ".png :cache yes :cmdline -Kdot -Tpng\n"
  "graph G {\n"
  _ - \n
  "}\n"
  "#+end_src\n")

(define-abbrev org-mode-abbrev-table "sdot" "" 'skel-org-block-dot)

;; sditaa - Ditaa source block
(define-skeleton skel-org-block-ditaa
  "Insert a org ditaa block, querying for filename."
  "File (no extension): "
  "#+begin_src ditaa :file " str ".png :cache yes\n"
  _ - \n
  "#+end_src\n")

(define-abbrev org-mode-abbrev-table "sditaa" "" 'skel-org-block-ditaa)

;; selisp - Emacs Lisp source block
(define-skeleton skel-org-block-elisp
  "Insert a org emacs-lisp block"
  ""
  "#+begin_src emacs-lisp\n"
  _ - \n
  "#+end_src\n")

(define-abbrev org-mode-abbrev-table "selisp" "" 'skel-org-block-elisp)

(global-set-key (kbd "<f5>") 'bh/org-todo)

(defun bh/org-todo (arg)
  (interactive "p")
  (if (equal arg 4)
      (save-restriction
        (bh/narrow-to-org-subtree)
        (org-show-todo-tree nil))
    (bh/narrow-to-org-subtree)
    (org-show-todo-tree nil)))

(global-set-key (kbd "<S-f5>") 'bh/widen)

(defun bh/widen ()
  (interactive)
  (if (equal major-mode 'org-agenda-mode)
      (progn
        (org-agenda-remove-restriction-lock)
        (when org-agenda-sticky
          (org-agenda-redo)))
    (widen)))

(add-hook 'org-agenda-mode-hook
          '(lambda () (org-defkey org-agenda-mode-map "W" (lambda () (interactive) (setq bh/hide-scheduled-and-waiting-next-tasks t) (bh/widen))))
          'append)

(defun bh/restrict-to-file-or-follow (arg)
  "Set agenda restriction to 'file or with argument invoke follow mode.
I don't use follow mode very often but I restrict to file all the time
so change the default 'F' binding in the agenda to allow both"
  (interactive "p")
  (if (equal arg 4)
      (org-agenda-follow-mode)
    (widen)
    (bh/set-agenda-restriction-lock 4)
    (org-agenda-redo)
    (beginning-of-buffer)))

(add-hook 'org-agenda-mode-hook
          '(lambda ()
             (org-defkey org-agenda-mode-map "F" 'bh/restrict-to-file-or-follow)
             (org-defkey org-agenda-mode-map (kbd "C-c C-M-w") 'my/org-agenda-refile-to-journal))
          'append)

(defun bh/narrow-to-org-subtree ()
  (widen)
  (org-narrow-to-subtree)
  (save-restriction
    (org-agenda-set-restriction-lock)))

(defun bh/narrow-to-subtree ()
  (interactive)
  (if (equal major-mode 'org-agenda-mode)
      (progn
        (org-with-point-at (org-get-at-bol 'org-hd-marker)
          (bh/narrow-to-org-subtree))
        (when org-agenda-sticky
          (org-agenda-redo)))
    (bh/narrow-to-org-subtree)))

(add-hook 'org-agenda-mode-hook
          '(lambda () (org-defkey org-agenda-mode-map "N" 'bh/narrow-to-subtree))
          'append)

(defun bh/narrow-up-one-org-level ()
  (widen)
  (save-excursion
    (outline-up-heading 1 'invisible-ok)
    (bh/narrow-to-org-subtree)))

(defun bh/get-pom-from-agenda-restriction-or-point ()
  (or (and (marker-position org-agenda-restrict-begin) org-agenda-restrict-begin)
      (org-get-at-bol 'org-hd-marker)
      (and (equal major-mode 'org-mode) (point))
      org-clock-marker))

(defun bh/narrow-up-one-level ()
  (interactive)
  (if (equal major-mode 'org-agenda-mode)
      (progn
        (org-with-point-at (bh/get-pom-from-agenda-restriction-or-point)
          (bh/narrow-up-one-org-level))
        (org-agenda-redo))
    (bh/narrow-up-one-org-level)))

(add-hook 'org-agenda-mode-hook
          '(lambda () (org-defkey org-agenda-mode-map "U" 'bh/narrow-up-one-level))
          'append)

(defun bh/narrow-to-org-project ()
  (widen)
  (save-excursion
    (bh/find-project-task)
    (bh/narrow-to-org-subtree)))

(defun bh/narrow-to-project ()
  (interactive)
  (if (equal major-mode 'org-agenda-mode)
      (progn
        (org-with-point-at (bh/get-pom-from-agenda-restriction-or-point)
          (bh/narrow-to-org-project)
          (save-excursion
            (bh/find-project-task)
            (org-agenda-set-restriction-lock)))
        (org-agenda-redo)
        (beginning-of-buffer))
    (bh/narrow-to-org-project)
    (save-restriction
      (org-agenda-set-restriction-lock))))

(add-hook 'org-agenda-mode-hook
          '(lambda () (org-defkey org-agenda-mode-map "P" 'bh/narrow-to-project))
          'append)

(defvar bh/project-list nil)

(defun bh/view-next-project ()
  (interactive)
  (let (num-project-left current-project)
    (unless (marker-position org-agenda-restrict-begin)
      (goto-char (point-min))
                                        ; Clear all of the existing markers on the list
      (while bh/project-list
        (set-marker (pop bh/project-list) nil))
      (re-search-forward "Tasks to Refile")
      (forward-visible-line 1))

                                        ; Build a new project marker list
    (unless bh/project-list
      (while (< (point) (point-max))
        (while (and (< (point) (point-max))
                    (or (not (org-get-at-bol 'org-hd-marker))
                        (org-with-point-at (org-get-at-bol 'org-hd-marker)
                          (or (not (bh/is-project-p))
                              (bh/is-project-subtree-p)))))
          (forward-visible-line 1))
        (when (< (point) (point-max))
          (add-to-list 'bh/project-list (copy-marker (org-get-at-bol 'org-hd-marker)) 'append))
        (forward-visible-line 1)))

                                        ; Pop off the first marker on the list and display
    (setq current-project (pop bh/project-list))
    (when current-project
      (org-with-point-at current-project
        (setq bh/hide-scheduled-and-waiting-next-tasks nil)
        (bh/narrow-to-project))
                                        ; Remove the marker
      (setq current-project nil)
      (org-agenda-redo)
      (beginning-of-buffer)
      (setq num-projects-left (length bh/project-list))
      (if (> num-projects-left 0)
          (message "%s projects left to view" num-projects-left)
        (beginning-of-buffer)
        (setq bh/hide-scheduled-and-waiting-next-tasks t)
        (error "All projects viewed.")))))

(add-hook 'org-agenda-mode-hook
          '(lambda () (org-defkey org-agenda-mode-map "V" 'bh/view-next-project))
          'append)

(setq org-show-entry-below (quote ((default))))

(add-hook 'org-agenda-mode-hook
          '(lambda () (org-defkey org-agenda-mode-map "\C-c\C-x<" 'bh/set-agenda-restriction-lock))
          'append)

(defun bh/set-agenda-restriction-lock (arg)
  "Set restriction lock to current task subtree or file if prefix is specified"
  (interactive "p")
  (let* ((pom (bh/get-pom-from-agenda-restriction-or-point))
         (tags (org-with-point-at pom (org-get-tags-at))))
    (let ((restriction-type (if (equal arg 4) 'file 'subtree)))
      (save-restriction
        (cond
         ((and (equal major-mode 'org-agenda-mode) pom)
          (org-with-point-at pom
            (org-agenda-set-restriction-lock restriction-type))
          (org-agenda-redo))
         ((and (equal major-mode 'org-mode) (org-before-first-heading-p))
          (org-agenda-set-restriction-lock 'file))
         (pom
          (org-with-point-at pom
            (org-agenda-set-restriction-lock restriction-type))))))))

;; Limit restriction lock highlighting to the headline only
(setq org-agenda-restriction-lock-highlight-subtree nil)

;; Always hilight the current agenda line
(add-hook 'org-agenda-mode-hook
          '(lambda () (hl-line-mode 1))
          'append)

;; Keep tasks with dates on the global todo lists
(setq org-agenda-todo-ignore-with-date nil)

;; Keep tasks with deadlines on the global todo lists
(setq org-agenda-todo-ignore-deadlines nil)

;; Keep tasks with scheduled dates on the global todo lists
(setq org-agenda-todo-ignore-scheduled nil)

;; Keep tasks with timestamps on the global todo lists
(setq org-agenda-todo-ignore-timestamp nil)

;; Remove completed deadline tasks from the agenda view
(setq org-agenda-skip-deadline-if-done t)

;; Remove completed scheduled tasks from the agenda view
(setq org-agenda-skip-scheduled-if-done t)

;; Remove completed items from search results
(setq org-agenda-skip-timestamp-if-done t)

;; (setq org-agenda-include-diary nil)
;; (setq org-agenda-diary-file "~/org/diary.org")

;; (setq org-agenda-insert-diary-extract-time t)

;; Include agenda archive files when searching for things
(setq org-agenda-text-search-extra-files (quote (agenda-archives)))

;; Show all future entries for repeating tasks
(setq org-agenda-repeating-timestamp-show-all t)

;; Show all agenda dates - even if they are empty
(setq org-agenda-show-all-dates t)

;; Sorting order for tasks on the agenda
(setq org-agenda-sorting-strategy
      (quote ((agenda habit-down time-up user-defined-up effort-up category-keep)
              (todo priority-down category-up effort-up)
              (tags category-up effort-up)
              (search category-up))))

;; Start the weekly agenda on Monday
(setq org-agenda-start-on-weekday 1)

;; Enable display of the time grid so we can see the marker for the current time
(setq org-agenda-time-grid (quote
                            ((daily today remove-match)
                             (0900 1100 1300 1500 1700)
                             "......" "----------------")))
;; (setq org-agenda-time-grid (quote ((daily today remove-match)
;;                                    #("----------------" 0 16 (org-heading t))
;;                                    (0900 1100 1300 1500 1700))))

;; Display tags farther right
(setq org-agenda-tags-column -102)

;;
;; Agenda sorting functions
;;
(setq org-agenda-cmp-user-defined 'bh/agenda-sort)

(defun bh/agenda-sort (a b)
  "Sorting strategy for agenda items.
Late deadlines first, then scheduled, then non-late deadlines"
  (let (result num-a num-b)
    (cond
                                        ; time specific items are already sorted first by org-agenda-sorting-strategy

                                        ; non-deadline and non-scheduled items next
     ((bh/agenda-sort-test 'bh/is-not-scheduled-or-deadline a b))

                                        ; deadlines for today next
     ((bh/agenda-sort-test 'bh/is-due-deadline a b))

                                        ; late deadlines next
     ((bh/agenda-sort-test-num 'bh/is-late-deadline '> a b))

                                        ; scheduled items for today next
     ((bh/agenda-sort-test 'bh/is-scheduled-today a b))

                                        ; late scheduled items next
     ((bh/agenda-sort-test-num 'bh/is-scheduled-late '> a b))

                                        ; pending deadlines last
     ((bh/agenda-sort-test-num 'bh/is-pending-deadline '< a b))

                                        ; finally default to unsorted
     (t (setq result nil)))
    result))

(defmacro bh/agenda-sort-test (fn a b)
  "Test for agenda sort"
  `(cond
                                        ; if both match leave them unsorted
    ((and (apply ,fn (list ,a))
          (apply ,fn (list ,b)))
     (setq result nil))
                                        ; if a matches put a first
    ((apply ,fn (list ,a))
     (setq result -1))
                                        ; otherwise if b matches put b first
    ((apply ,fn (list ,b))
     (setq result 1))
                                        ; if none match leave them unsorted
    (t nil)))

(defmacro bh/agenda-sort-test-num (fn compfn a b)
  `(cond
    ((apply ,fn (list ,a))
     (setq num-a (string-to-number (match-string 1 ,a)))
     (if (apply ,fn (list ,b))
         (progn
           (setq num-b (string-to-number (match-string 1 ,b)))
           (setq result (if (apply ,compfn (list num-a num-b))
                            -1
                          1)))
       (setq result -1)))
    ((apply ,fn (list ,b))
     (setq result 1))
    (t nil)))

(defun bh/is-not-scheduled-or-deadline (date-str)
  (and (not (bh/is-deadline date-str))
       (not (bh/is-scheduled date-str))))

(defun bh/is-due-deadline (date-str)
  (string-match "Deadline:" date-str))

(defun bh/is-late-deadline (date-str)
  (string-match "\\([0-9]*\\) d\. ago:" date-str))

(defun bh/is-pending-deadline (date-str)
  (string-match "In \\([^-]*\\)d\.:" date-str))

(defun bh/is-deadline (date-str)
  (or (bh/is-due-deadline date-str)
      (bh/is-late-deadline date-str)
      (bh/is-pending-deadline date-str)))

(defun bh/is-scheduled (date-str)
  (or (bh/is-scheduled-today date-str)
      (bh/is-scheduled-late date-str)))

(defun bh/is-scheduled-today (date-str)
  (string-match "Scheduled:" date-str))

(defun bh/is-scheduled-late (date-str)
  (string-match "Sched\.\\(.*\\)x:" date-str))

;; Use sticky agenda's so they persist
;; (setq org-agenda-sticky t)
(setq org-agenda-sticky nil)

;; The following setting is different from the document so that you
;; can override the document path by setting your path in the variable
;; org-mode-user-contrib-lisp-path
;;
(if (boundp 'org-mode-user-contrib-lisp-path)
    (add-to-list 'load-path org-mode-user-contrib-lisp-path)
  (add-to-list 'load-path (expand-file-name "~/git/org-mode/contrib/lisp")))

(setq org-enforce-todo-dependencies t)

(setq org-hide-leading-stars nil)

(setq org-startup-indented t)

(setq org-cycle-separator-lines 0)

(setq org-blank-before-new-entry (quote ((heading)
                                         (plain-list-item . auto))))

(setq org-insert-heading-respect-content nil)

(setq org-reverse-note-order nil)

(setq org-show-following-heading t)
(setq org-show-hierarchy-above t)
(setq org-show-siblings (quote ((default))))

(setq org-special-ctrl-a/e t)
(setq org-special-ctrl-k t)
(setq org-yank-adjusted-subtrees t)

(setq org-id-method (quote uuidgen))

(setq org-deadline-warning-days 30)

(setq org-table-export-default-format "orgtbl-to-csv")

(setq org-link-frame-setup (quote ((vm . vm-visit-folder)
                                   (gnus . org-gnus-no-new-news)
                                   (file . find-file))))

                                        ; Use the current window for C-c ' source editing
(setq org-src-window-setup 'current-window)

(setq org-log-done (quote time))
(setq org-log-into-drawer t)
(setq org-log-state-notes-insert-after-drawers nil)

(setq org-clock-sound "/usr/local/lib/tngchime.wav")

                                        ; Enable habit tracking (and a bunch of other modules)
(setq org-modules (quote (org-bbdb
                          org-bibtex
                          org-crypt
                          org-gnus
                          org-id
                          org-info
                          org-jsinfo
                          org-habit
                          org-inlinetask
                          org-irc
                          org-mew
                          org-mhe
                          org-protocol
                          org-rmail
                          org-vm
                          org-wl
                          org-w3m)))

                                        ; position the habit graph on the agenda to the right of the default
(setq org-habit-graph-column 50)

(run-at-time "06:00" 86400 '(lambda () (setq org-habit-show-habits t)))

(global-auto-revert-mode t)

;; (require 'org-crypt)
;; ; Encrypt all entries before saving
;; (org-crypt-use-before-save-magic)
;; (setq org-tags-exclude-from-inheritance (quote ("crypt")))
;; ; GPG key to use for encryption
;; (setq org-crypt-key "F0B66B40")

;; (setq org-crypt-disable-auto-save nil)

(setq org-use-speed-commands t)
(setq org-speed-commands-user (quote (("0" . ignore)
                                      ("1" . ignore)
                                      ("2" . ignore)
                                      ("3" . ignore)
                                      ("4" . ignore)
                                      ("5" . ignore)
                                      ("6" . ignore)
                                      ("7" . ignore)
                                      ("8" . ignore)
                                      ("9" . ignore)

                                      ("a" . ignore)
                                      ("d" . ignore)
                                      ("h" . bh/hide-other)
                                      ("i" progn
                                       (forward-char 1)
                                       (call-interactively 'org-insert-heading-respect-content))
                                      ("k" . org-kill-note-or-show-branches)
                                      ("l" . ignore)
                                      ("m" . ignore)
                                      ("q" . bh/show-org-agenda)
                                      ("r" . ignore)
                                      ("s" . org-save-all-org-buffers)
                                      ("w" . org-refile)
                                      ("x" . ignore)
                                      ("y" . ignore)
                                      ("z" . org-add-note)

                                      ("A" . ignore)
                                      ("B" . ignore)
                                      ("E" . ignore)
                                      ("F" . bh/restrict-to-file-or-follow)
                                      ("G" . ignore)
                                      ("H" . ignore)
                                      ("J" . org-clock-goto)
                                      ("K" . ignore)
                                      ("L" . ignore)
                                      ("M" . ignore)
                                      ("N" . bh/narrow-to-org-subtree)
                                      ("P" . bh/narrow-to-org-project)
                                      ("Q" . ignore)
                                      ("R" . ignore)
                                      ("S" . ignore)
                                      ("T" . bh/org-todo)
                                      ("U" . bh/narrow-up-one-org-level)
                                      ("V" . ignore)
                                      ("W" . bh/widen)
                                      ("X" . ignore)
                                      ("Y" . ignore)
                                      ("Z" . ignore))))

(defun bh/show-org-agenda ()
  (interactive)
  (if org-agenda-sticky
      (switch-to-buffer "*Org Agenda( )*")
    (switch-to-buffer "*Org Agenda*"))
  (delete-other-windows))

(require 'org-protocol)

(setq require-final-newline t)

(defvar bh/insert-inactive-timestamp nil)

(defun bh/toggle-insert-inactive-timestamp ()
  (interactive)
  (setq bh/insert-inactive-timestamp (not bh/insert-inactive-timestamp))
  (message "Heading timestamps are %s" (if bh/insert-inactive-timestamp "ON" "OFF")))

(defun bh/insert-inactive-timestamp ()
  (interactive)
  (org-insert-time-stamp nil t t nil nil nil))

(defun bh/insert-heading-inactive-timestamp ()
  (save-excursion
    (when bh/insert-inactive-timestamp
      (org-return)
      (org-cycle)
      (bh/insert-inactive-timestamp))))

;; (add-hook 'org-insert-heading-hook 'bh/insert-heading-inactive-timestamp 'append)

(setq org-export-with-timestamps nil)

(setq org-return-follows-link t)

(custom-set-faces
 ;; custom-set-faces was added by Custom.
 ;; If you edit it by hand, you could mess it up, so be careful.
 ;; Your init file should contain only one such instance.
 ;; If there is more than one, they won't work right.
 '(org-mode-line-clock ((t (:foreground "red" :box (:line-width -1 :style released-button)))) t))

(defun bh/prepare-meeting-notes ()
  "Prepare meeting notes for email
   Take selected region and convert tabs to spaces, mark TODOs with leading >>>, and copy to kill ring for pasting"
  (interactive)
  (let (prefix)
    (save-excursion
      (save-restriction
        (narrow-to-region (region-beginning) (region-end))
        (untabify (point-min) (point-max))
        (goto-char (point-min))
        (while (re-search-forward "^\\( *-\\\) \\(TODO\\|DONE\\): " (point-max) t)
          (replace-match (concat (make-string (length (match-string 1)) ?>) " " (match-string 2) ": ")))
        (goto-char (point-min))
        (kill-ring-save (point-min) (point-max))))))

(setq org-remove-highlights-with-change t)

(add-to-list 'Info-default-directory-list "~/git/org-mode/doc")

(setq org-read-date-prefer-future 'time)

(setq org-list-demote-modify-bullet (quote (("+" . "-")
                                            ("*" . "-")
                                            ("1." . "-")
                                            ("1)" . "-")
                                            ("A)" . "-")
                                            ("B)" . "-")
                                            ("a)" . "-")
                                            ("b)" . "-")
                                            ("A." . "-")
                                            ("B." . "-")
                                            ("a." . "-")
                                            ("b." . "-"))))

(setq org-tags-match-list-sublevels t)

(setq org-agenda-persistent-filter t)

(setq org-link-mailto-program (quote (compose-mail "%a" "%s")))

(prelude-require-package 'org-mime)

(setq org-agenda-skip-additional-timestamps-same-entry t)

(setq org-table-use-standard-references (quote from))

(setq org-file-apps (quote ((auto-mode . emacs)
                            ("\\.mm\\'" . system)
                            ("\\.x?html?\\'" . system)
                            ("\\.pdf\\'" . system))))

                                        ; Overwrite the current window with the agenda
(setq org-agenda-window-setup 'current-window)

(setq org-clone-delete-id t)

(setq org-cycle-include-plain-lists t)

(setq org-src-fontify-natively t)

(setq org-structure-template-alist
      '(("p" . "src python")
        ("b" . "src sh")
        ("k" . "src kusto")
        ("s" . "src")
        ("e" . "example")
        ("q" . "quote")
        ("v" . "verse")
        ("c" . "center")
        ("l" . "latex")
        ("h" . "html")
        ("a" . "ascii")
        ("i" . "index")
        ("I" . "include")))


(defun bh/mark-next-parent-tasks-todo ()
  "No-op. Was: walk parents and flip NEXT to TODO on clock-in / state
change. Disabled because `org-todo' on parents mutates agenda buffers
that reference them, repositioning point and trashing sidebar cursor
state during clock-in."
  nil)


(defun add-clock-as-scheduled ()
  (let ((sch-time-string (org-entry-get (point) "SCHEDULED")))
    (when (and (member "SchedActivity" (org-get-tags))
               (equal "DONE" org-state)
               sch-time-string)
      (let* ((time-pair (zy/org-get-starttime-endtime sch-time-string))
             (start-time (car time-pair))
             (end-time (cdr time-pair)))
        (org-clock-in nil (apply 'encode-time (org-parse-time-string start-time)))
        (org-clock-out nil 't (apply 'encode-time (org-parse-time-string end-time)))))))

(add-hook 'org-after-todo-state-change-hook 'bh/mark-next-parent-tasks-todo  'append)
(add-hook 'org-after-todo-state-change-hook 'add-clock-as-scheduled  'append)
(add-hook 'org-clock-in-hook 'bh/mark-next-parent-tasks-todo 'append)

(defun lzy/org-save-clocked-buffer ()
  "Save only the buffer holding the (just-)clocked heading.
Replaces `org-save-all-org-buffers' on clock-in/out so a clock
event doesn't write every modified org buffer on disk."
  (let ((m (or (and (boundp 'org-clock-hd-marker)
                    (markerp org-clock-hd-marker)
                    org-clock-hd-marker)
               (and (markerp org-clock-marker) org-clock-marker))))
    (when (and m (marker-buffer m))
      (with-current-buffer (marker-buffer m)
        (when (and buffer-file-name (buffer-modified-p))
          (save-buffer))))))

(add-hook 'org-clock-in-hook  'lzy/org-save-clocked-buffer 'append)
(add-hook 'org-clock-out-hook 'lzy/org-save-clocked-buffer 'append)

(setq org-startup-folded t)

(add-hook 'message-mode-hook 'orgstruct++-mode 'append)
(add-hook 'message-mode-hook 'turn-on-auto-fill 'append)
;; (add-hook 'message-mode-hook 'bbdb-define-all-aliases 'append)
(add-hook 'message-mode-hook 'orgtbl-mode 'append)
;; (add-hook 'message-mode-hook 'turn-on-flyspell 'append)
(add-hook 'message-mode-hook
          '(lambda () (setq fill-column 72))
          'append)

;; ;; flyspell mode for spell checking everywhere
;; (add-hook 'org-mode-hook 'turn-on-flyspell 'append)

;; Disable keys in org-mode
;;    C-c [
;;    C-c ]
;;    C-c ;
;;    C-c C-x C-q  cancelling the clock (we never want this)
(add-hook 'org-mode-hook
          '(lambda ()
             ;; Undefine C-c [ and C-c ] since this breaks my
             ;; org-agenda files when directories are include It
             ;; expands the files in the directories individually
             (org-defkey org-mode-map "\C-c[" 'undefined)
             (org-defkey org-mode-map "\C-c]" 'undefined)
             (org-defkey org-mode-map "\C-c;" 'undefined)
             (org-defkey org-mode-map "\C-c\C-x\C-q" 'undefined)
             (org-defkey org-mode-map (kbd "C-c C-M-w") 'my/org-refile-to-journal))
          'append)

(add-hook 'org-mode-hook
          (lambda ()
            (local-set-key (kbd "C-c M-o") 'bh/mail-subtree))
          'append)

(defun bh/mail-subtree ()
  (interactive)
  (org-mark-subtree)
  (org-mime-subtree))

(setq org-src-preserve-indentation nil)
(setq org-edit-src-content-indentation 0)

(setq org-catch-invisible-edits 'error)

(setq org-export-coding-system 'utf-8)
(prefer-coding-system 'utf-8)
(set-charset-priority 'unicode)
(setq default-process-coding-system '(utf-8-unix . utf-8-unix))

(setq org-enable-priority-commands t)
(setq org-lowest-priority ?E)
(setq org-default-priority ?E)


(setq org-time-clocksum-format
      '(:hours "%d" :require-hours t :minutes ":%02d" :require-minutes t))

(setq org-id-link-to-org-use-id 'create-if-interactive-and-no-custom-id)

(setq org-emphasis-alist (quote (("*" bold "<b>" "</b>")
                                 ("/" italic "<i>" "</i>")
                                 ("_" underline "<span style=\"text-decoration:underline;\">" "</span>")
                                 ("=" org-code "<code>" "</code>" verbatim)
                                 ("~" org-verbatim "<code>" "</code>" verbatim))))

(setq org-use-sub-superscripts nil)

(setq org-odd-levels-only nil)

(run-at-time "00:59" 3600 'org-save-all-org-buffers)




(require 'lzy-org-agent)
(require 'lzy-org-timezone)

(provide 'lzy-org)
;;; prelude-org.el ends here
