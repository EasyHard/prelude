(setq org-agenda-files (apply 'append
			      (mapcar
			       (lambda (directory)
				 (directory-files-recursively
				  directory org-agenda-file-regexp))
			       (list sharedorg-directory ))))

(defun zy/lift-to-org-agenda (f)
  (org-agenda-check-no-diary)
  (let* ((marker (or (org-get-at-bol 'org-marker)
		     (org-agenda-error)))
	 (hdmarker (or (org-get-at-bol 'org-hd-marker) marker))
	 (pos (marker-position marker))
	 (col (current-column))
	 newhead)
    (org-with-remote-undo (marker-buffer marker)
      (with-current-buffer (marker-buffer marker)
	(widen)
	(goto-char pos)
	(org-fold-show-context 'agenda)
	(funcall f)
	(setq newhead (org-get-heading)))
      (org-agenda-redo))
    (org-move-to-column col)))

(defun zy/org-agenda-mark-important ()
  (interactive)
  (zy/lift-to-org-agenda 'zy/org-mark-important))
(defun zy/org-agenda-mark-quick ()
  (interactive)
  (zy/lift-to-org-agenda 'zy/org-mark-quick))
(defun zy/org-agenda-mark-fixed ()
  (interactive)
  (zy/lift-to-org-agenda 'zy/org-mark-fixed))
(defun zy/org-agenda-mark-meeting ()
  (interactive)
  (zy/lift-to-org-agenda 'zy/org-mark-meeting))
(add-hook 'org-agenda-mode-hook
          '(lambda ()
             (org-defkey org-agenda-mode-map (kbd "C-c m q") 'zy/org-agenda-mark-quick)
             (org-defkey org-agenda-mode-map (kbd "C-c m m") 'zy/org-agenda-mark-meeting)
             (org-defkey org-agenda-mode-map (kbd "C-c m i") 'zy/org-agenda-mark-important)
             (org-defkey org-agenda-mode-map (kbd "C-c m f") 'zy/org-agenda-mark-fixed))
          'append)

(setq org-agenda-custom-commands
      `(("u" "Schedule view"
         ((agenda "" ((org-agenda-span 'day)
                      (org-super-agenda-groups
                       '((:name "Today"
                          :time-grid t
                          :date today
                          :todo "TODAY"
                          :scheduled today
                          :order 1)))))
          (alltodo "" ((Org-agenda-overriding-header "")
                       (org-super-agenda-groups
                        '(;; Each group has an implicit boolean OR operator between its selectors.
                          (:discard (:category "Meeting" :tag "Meeting" :tag "Fixed"))
                          ;;(:discard ())
                          (:name "Deadline Today"
                           :deadline today
                           :face (:background "black"))
                          (:name "Deadline in 14 days"
                                 :deadline today
                                 :face (:background "black"))
                          (:name "Passed"
                                 :and (:deadline past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
                                 :and (:scheduled past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
                                 :face (:background "#7f1b19"))
                          (:name "Urgent"
                                 :and (:priority>= "B" :effort< "0:05" :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :effort< "0:05" :todo ("TODO" "NEXT")))
                          (:name "Refile"
                                 :and (:todo ("TODO" "WAITING" "HOLD" "NEXT")
                                             :tag "REFILE"))
                          (:discard (:scheduled today))
                          (:name "Important not scheduled"
                                 :and (:scheduled nil :priority>= "B" :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :priority>= "B" :not (:property "EFFORT") :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :property ("PRI" "A") :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :property ("PRI" "A") :not (:property "EFFORT") :todo ("TODO" "NEXT")))
                          (:name "Important scheduled"
                                 :and (:priority>= "B" :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:priority>= "B" :not (:property "EFFORT") :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :not (:property "EFFORT") :todo ("TODO" "NEXT")))
                          (:name "Small Stuffs"
                                 :and (:priority< "B" :effort< "0:05" :todo ("TODO" "NEXT"))
                                 :and (:not (:property "PRI") :effort< "0:05" :todo ("TODO" "NEXT")))
                          (:name "Scheduled Future"
                                 :scheduled future
                                 :order 8
                                 :face (:foreground "light gray"))
                          (:name "Waiting"
                           :todo "WAITING"
                           :order 9
                           :face (:foreground "gray"))
                          (:name "On hold"
                           :todo "HOLD"
                           :order 10
                           :face (:foreground "gray"))
                          (:name "Other Items"
                           :anything
                                       ;; Show this section after "Today" and "Important", because
                                       ;; their order is unspecified, defaulting to 0. Sections
                                       ;; are displayed lowest-number-first.
                           )))))))
        ("c" "csv view"
         ( (alltodo "" ((Org-agenda-overriding-header "")
                       (org-super-agenda-groups
                        '(;; Each group has an implicit boolean OR operator between its selectors.
                          (:discard (:category "Meeting" :tag "Meeting" :tag "Fixed"))
                          (:name "Passed" :and (:scheduled past :todo ("TODO" "WAITING" "HOLD" "NEXT")))
                          (:discard (:scheduled t))
                          ;;(:discard ())
                          (:name "Deadline Today"
                           :deadline today
                           :face (:background "black"))
                          (:name "Deadline in 14 days"
                                 :deadline today
                                 :face (:background "black"))
                          (:name "Passed"
                                 :and (:deadline past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
                                 :and (:scheduled past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
                                 :face (:background "#7f1b19"))
                          (:name "Urgent"
                                 :and (:priority>= "B" :effort< "0:05" :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :effort< "0:05" :todo ("TODO" "NEXT")))
                          (:name "Refile"
                                 :and (:todo ("TODO" "WAITING" "HOLD" "NEXT")
                                             :tag "REFILE"))
                          (:discard (:scheduled today))
                          (:name "Important not scheduled"
                                 :and (:scheduled nil :priority>= "B" :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :priority>= "B" :not (:property "EFFORT") :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :property ("PRI" "A") :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :property ("PRI" "A") :not (:property "EFFORT") :todo ("TODO" "NEXT")))
                          (:name "Important scheduled"
                                 :and (:priority>= "B" :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:priority>= "B" :not (:property "EFFORT") :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :not (:property "EFFORT") :todo ("TODO" "NEXT")))
                          (:name "Small Stuffs"
                                 :and (:priority< "B" :effort< "0:05" :todo ("TODO" "NEXT"))
                                 :and (:not (:property "PRI") :effort< "0:05" :todo ("TODO" "NEXT")))
                          (:name "Scheduled Future"
                                 :scheduled future
                                 :order 8
                                 :face (:foreground "light gray"))
                          (:name "Waiting"
                           :todo "WAITING"
                           :order 9
                           :face (:foreground "gray"))
                          (:name "On hold"
                           :todo "HOLD"
                           :order 10
                           :face (:foreground "gray"))
                          (:name "Other Items"
                           :anything
                                       ;; Show this section after "Today" and "Important", because
                                       ;; their order is unspecified, defaulting to 0. Sections
                                       ;; are displayed lowest-number-first.
                           )))))))
        ("a" "Action view"
         ((agenda "" ((org-agenda-span 'day)
                      (org-super-agenda-groups
                       '((:name "Today"
                          :time-grid t
                          :date today
                          :todo "TODAY"
                          :scheduled today
                          :order 1)))))
          (alltodo "" ((Org-agenda-overriding-header "")
                       (org-super-agenda-groups
                        '(;; Each group has an implicit boolean OR operator between its selectors.
                          (:discard (:category "Meeting" :tag "Meeting" :tag "Fixed"))

                          ;;(:discard ())
                          (:name "Deadline Today"
                           :deadline today
                           :face (:background "black"))
                          (:name "Urgent"
                                 :and (:priority>= "B" :effort< "0:05" :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :effort< "0:05" :todo ("TODO" "NEXT")))
                          (:name "Passed"
                                 :and (:deadline past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
                                 :and (:scheduled past :todo ("TODO" "WAITING" "HOLD" "NEXT"))
                           :face (:background "#7f1b19"))
                          (:name "Refile"
                                 :and (:todo ("TODO" "WAITING" "HOLD" "NEXT")
                                             :tag "REFILE"))
                          (:discard (:scheduled today))
                          (:name "Important not scheduled"
                                 :and (:scheduled nil :priority>= "B" :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :priority>= "B" :not (:property "EFFORT") :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :property ("PRI" "A") :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:scheduled nil :property ("PRI" "A") :not (:property "EFFORT") :todo ("TODO" "NEXT")))
                          (:name "Important scheduled"
                                 :and (:priority>= "B" :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:priority>= "B" :not (:property "EFFORT") :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :effort> "0:06" :todo ("TODO" "NEXT"))
                                 :and (:property ("PRI" "A") :not (:property "EFFORT") :todo ("TODO" "NEXT")))
                          (:name "Small Stuffs"
                                 :and (:priority< "B" :effort< "0:05" :todo ("TODO" "NEXT"))
                                 :and (:not (:property "PRI") :effort< "0:05" :todo ("TODO" "NEXT")))
                          (:name "Scheduled Future"
                                 :scheduled future
                                 :order 8
                                 :face (:foreground "light gray"))

                          (:name "Waiting"
                           :todo "WAITING"
                           :order 9
                           :face (:foreground "gray"))
                          (:name "On hold"
                           :todo "HOLD"
                           :order 10
                           :face (:foreground "gray"))
                          (:name "Other Items"
                           :anything
                                       ;; Show this section after "Today" and "Important", because
                                       ;; their order is unspecified, defaulting to 0. Sections
                                       ;; are displayed lowest-number-first.
                           )))))))))

(provide 'lzy-org-agenda)
