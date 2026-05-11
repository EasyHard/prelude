;;; lzy-sketchybar.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; sketchybar configuration
;;;;;;;;;;;;;;;;;

;;; Code:

(defun notify-sketchybar-org-clock-out ()
  "Notify sketchybar when clocking out of an org task."
  (message "notify-sketchybar-org-clock-out")
  (start-process "sketchybar-org-notify" nil
                 "sketchybar" "--trigger" "org_action" "ACTION=CLOCKOUT"))

(defun notify-sketchybar-org-clock-in ()
  "Notify sketchybar when clocking into an org task."
  (when (executable-find "sketchybar")
    ;; `org-clock-in' may leave point in the LOGBOOK drawer it just wrote;
    ;; from there `org-get-heading' returns nil, which crashes `concat'.
    ;; Walk back to the heading first.
    (let* ((headline (or (save-excursion
                           (ignore-errors (org-back-to-heading t))
                           (org-get-heading t t t t))
                         ""))
           (starttime (format-time-string "%Y-%m-%d %H:%M" (current-time))))
      (message "notify-sketchybar-org-clock-in")
      (start-process "sketchybar-org-notify" nil
                     "sketchybar" "--trigger" "org_action"
                     "ACTION=CLOCKIN"
                     (concat "ITEM=" headline)
                     (concat "STARTTIME=" starttime)))))

(if (executable-find "sketchybar")
    (progn
      (message "Found sketchybar")
      (with-eval-after-load 'lzy-org
        ;; Your code to run after lzy-org is loaded
        (add-hook 'org-clock-out-hook #'notify-sketchybar-org-clock-out)
        (add-hook 'org-clock-in-hook #'notify-sketchybar-org-clock-in))
      )
  (message "Sketchybar not found in environment path"))
(provide 'lzy-sketchybar)

;;; lzy-sketchybar.el ends here
