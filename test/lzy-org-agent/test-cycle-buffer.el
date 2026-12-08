;;; test-cycle-buffer.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defmacro lzy-org-agent-test--with-agent-buffers (names &rest body)
  "Create buffers NAMES, run BODY, then kill them."
  (declare (indent 1))
  `(let ((bufs (mapcar #'get-buffer-create ,names)))
     (unwind-protect
         (save-window-excursion ,@body)
       (mapc #'kill-buffer bufs))))

(ert-deftest lzy-org-agent-cycle-buffer-forward-and-backward-wrap ()
  (lzy-org-agent-test--with-agent-buffers
      '("*agent:copilot:B*" "*agent:claude:A*" "*agent:codex:C*" "*not-agent*")
    (switch-to-buffer "*agent:claude:A*")
    (should (equal (buffer-name (lzy/org-agent-next-buffer)) "*agent:codex:C*"))
    (should (equal (buffer-name (lzy/org-agent-next-buffer)) "*agent:copilot:B*"))
    (should (equal (buffer-name (lzy/org-agent-next-buffer)) "*agent:claude:A*"))
    (should (equal (buffer-name (lzy/org-agent-prev-buffer)) "*agent:copilot:B*"))
    (should (equal (buffer-name (lzy/org-agent-prev-buffer 2)) "*agent:claude:A*"))))

(ert-deftest lzy-org-agent-cycle-buffer-from-non-agent-buffer ()
  (lzy-org-agent-test--with-agent-buffers
      '("*agent:claude:A*" "*agent:codex:C*" "*not-agent*")
    (switch-to-buffer "*not-agent*")
    (should (equal (buffer-name (lzy/org-agent-next-buffer)) "*agent:claude:A*"))
    (switch-to-buffer "*not-agent*")
    (should (equal (buffer-name (lzy/org-agent-prev-buffer)) "*agent:codex:C*"))))

(ert-deftest lzy-org-agent-cycle-buffer-none ()
  (lzy-org-agent-test--with-agent-buffers '("*not-agent*")
    (dolist (b (buffer-list))
      (when (string-prefix-p "*agent:" (buffer-name b)) (kill-buffer b)))
    (should-error (lzy/org-agent-next-buffer) :type 'user-error)))

(ert-deftest lzy-org-agent-cycle-waiting-buffer-only-inpt-with-buffer ()
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (dolist (spec '(("INPT" "Wait A" "id-a") ("AGNT" "Busy B" "id-b")
                            ("INPT" "Wait C" "id-c") ("INPT" "No Buf D" "id-d")))
              (insert (format "* %s %s :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: copilot\n:AGENT_SESSION_ID: %s\n:END:\n"
                              (nth 0 spec) (nth 1 spec) (nth 2 spec)))))
          (let ((org-todo-keywords '((sequence "AGNT(g)" "INPT(p)" "|" "DONE")))
                (org-agenda-files (list tmp))
                (lzy/org-agent--marker-cache nil))
            (lzy-org-agent-test--with-agent-buffers
                '("*agent:copilot:Wait A*" "*agent:copilot:Busy B*"
                  "*agent:copilot:Wait C*")
              (switch-to-buffer "*agent:copilot:Wait A*")
              (should (equal (buffer-name (lzy/org-agent-next-waiting-buffer))
                             "*agent:copilot:Wait C*"))
              (should (equal (buffer-name (lzy/org-agent-next-waiting-buffer))
                             "*agent:copilot:Wait A*"))
              (should (equal (buffer-name (lzy/org-agent-prev-waiting-buffer))
                             "*agent:copilot:Wait C*")))))
      (when (org-clocking-p) (org-clock-out nil t))
      (when-let* ((b (find-buffer-visiting tmp)))
        (with-current-buffer b (set-buffer-modified-p nil))
        (kill-buffer b))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-done-current-buffer-marks-done-and-closes ()
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* INPT Wait A :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: copilot\n:AGENT_SESSION_ID: id-a\n:END:\n"))
          (let ((org-todo-keywords '((sequence "AGNT(g)" "INPT(p)" "|" "DONE")))
                (org-agenda-files (list tmp))
                (lzy/org-agent--marker-cache nil)
                (closed nil))
            (lzy-org-agent-test--with-agent-buffers '("*agent:copilot:Wait A*")
              ;; Via the done hook.
              (let ((lzy/org-agent-done-hook
                     (list (lambda (p) (push (plist-get p :buffer-name) closed))
                           #'lzy/org-agent-done-close-buffer)))
                (cl-letf (((symbol-function 'lzy/org-agent--kill-session)
                           (lambda (p) (push (cons 'kill (plist-get p :buffer-name)) closed))))
                  (switch-to-buffer "*agent:copilot:Wait A*")
                  (lzy/org-agent-done-current-buffer)))
              (should (equal closed '((kill . "*agent:copilot:Wait A*")
                                      "*agent:copilot:Wait A*")))
              (with-current-buffer (find-buffer-visiting tmp)
                (goto-char (point-min))
                (should (equal (org-get-todo-state) "DONE")))
              ;; Without the close-buffer hook, the command kills the session itself.
              (with-current-buffer (find-buffer-visiting tmp)
                (goto-char (point-min))
                (let ((org-after-todo-state-change-hook nil)) (org-todo "INPT")))
              (setq closed nil)
              (let ((lzy/org-agent-done-hook nil))
                (cl-letf (((symbol-function 'lzy/org-agent--kill-session)
                           (lambda (p) (push (plist-get p :buffer-name) closed))))
                  (switch-to-buffer "*agent:copilot:Wait A*")
                  (lzy/org-agent-done-current-buffer)))
              (should (equal closed '("*agent:copilot:Wait A*"))))))
      (when-let* ((b (find-buffer-visiting tmp))) (kill-buffer b))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-done-current-buffer-moves-clock-to-next-buffer ()
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* INPT Wait A :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: copilot\n:AGENT_SESSION_ID: id-a\n:END:\n"
                    "* INPT Wait B :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: copilot\n:AGENT_SESSION_ID: id-b\n:END:\n"))
          (let ((org-todo-keywords '((sequence "AGNT(g)" "INPT(p)" "|" "DONE")))
                (org-agenda-files (list tmp))
                (lzy/org-agent--marker-cache nil)
                (lzy/org-agent-done-hook nil)
                (clocked nil))
            (lzy-org-agent-test--with-agent-buffers
                '("*agent:copilot:Wait A*" "*agent:copilot:Wait B*")
              (cl-letf (((symbol-function 'lzy/org-agent--kill-session) #'ignore)
                        ((symbol-function 'lzy/org-agent--clock-for-buffer)
                         (lambda (b) (push (buffer-name b) clocked))))
                (switch-to-buffer "*agent:copilot:Wait A*")
                (lzy/org-agent-done-current-buffer)
                (should (equal (buffer-name (window-buffer)) "*agent:copilot:Wait B*"))
                (should (equal clocked '("*agent:copilot:Wait B*")))))))
      (when-let* ((b (find-buffer-visiting tmp))) (kill-buffer b))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-done-current-buffer-errors-without-item ()
  (let ((org-agenda-files nil)
        (lzy/org-agent--marker-cache nil))
    (lzy-org-agent-test--with-agent-buffers '("*agent:copilot:Orphan*")
      (switch-to-buffer "*agent:copilot:Orphan*")
      (should-error (lzy/org-agent-done-current-buffer) :type 'user-error))))

(ert-deftest lzy-org-agent-prefix-key-binds-and-moves ()
  (let ((old lzy/org-agent-prefix-key))
    (unwind-protect
        (progn
          (should (eq (key-binding (kbd "<kp-5> i")) #'lzy/org-agent-next-waiting-buffer))
          (should (eq (key-binding (kbd "<kp-5> n")) #'lzy/org-agent-next-buffer))
          (should (eq (key-binding (kbd "<kp-5> l")) #'lzy/org-agent-scroll-to-last-task-complete))
          (customize-set-variable 'lzy/org-agent-prefix-key "<f9>")
          (should (eq (key-binding (kbd "<f9> i")) #'lzy/org-agent-next-waiting-buffer))
          (should-not (lookup-key global-map (kbd "<kp-5>"))))
      (customize-set-variable 'lzy/org-agent-prefix-key old))))

(ert-deftest lzy-org-agent-alt-prefix-key-binds-and-moves ()
  (let ((old lzy/org-agent-alt-prefix-key))
    (unwind-protect
        (progn
          (should (eq (key-binding (kbd "C-c j i")) #'lzy/org-agent-next-waiting-buffer))
          (should (eq (key-binding (kbd "<kp-5> n")) #'lzy/org-agent-next-buffer))
          (customize-set-variable 'lzy/org-agent-alt-prefix-key "<f9>")
          (should (eq (key-binding (kbd "<f9> l")) #'lzy/org-agent-scroll-to-last-task-complete))
          (should-not (lookup-key global-map (kbd "C-c j"))))
      (customize-set-variable 'lzy/org-agent-alt-prefix-key old))))

(defvar eat-terminal)

(defun lzy-org-agent-test--scroll-sim (start-top)
  "Run the scroll command on a simulated TUI scrolled to START-TOP.
2 header rows + 30-row viewport over 100 history lines with Task
complete lines at 10 (old) and 60 (latest).  Returns the history index
shown on the row where the command left the last Task complete."
  (let* ((history (vconcat (mapcar (lambda (i)
                                     (cond ((= i 10) " ● Task complete old")
                                           ((= i 60) " ● Task complete")
                                           (t (format "line %d" i))))
                                   (number-sequence 0 99))))
         (height 30)
         (top (or start-top (- (length history) height)))
         (render (lambda ()
                   (erase-buffer)
                   (insert "header\nsticky\n")
                   (dotimes (i height)
                     (insert (aref history (+ top i)) "\n"))))
         (count (lambda (key s)
                  (/ (- (length s) (length (string-replace key "" s)))
                     (length key)))))
    (with-temp-buffer
      (setq major-mode 'eat-mode)
      (setq-local eat-terminal t)
      (funcall render)
      (cl-letf (((symbol-function 'lzy/org-agent--term-send)
                 (lambda (s)
                   (let ((delta (+ (* (- 1 height) (funcall count "\e[5~" s))
                                   (* (1- height) (funcall count "\e[6~" s))
                                   (* 3 (funcall count "\e[<65;10;10M" s))
                                   (* -3 (funcall count "\e[<64;10;10M" s)))))
                     (setq top (max 0 (min (- (length history) height)
                                           (+ top delta)))))
                   (funcall render))))
        (lzy/org-agent-scroll-to-last-task-complete)
        (let ((row (lzy/org-agent--task-complete-row)))
          (should (<= 3 row 5))
          (aref history (+ top (- row 3))))))))

(ert-deftest lzy-org-agent-scroll-to-last-task-complete-simulated-tui ()
  (should (equal (lzy-org-agent-test--scroll-sim nil) " ● Task complete")))

(ert-deftest lzy-org-agent-scroll-to-last-task-complete-from-scrolled-up ()
  "An older Task complete on screen must not stop the search."
  (should (equal (lzy-org-agent-test--scroll-sim 5) " ● Task complete")))

(ert-deftest lzy-org-agent-scroll-to-last-task-complete-none ()
  (with-temp-buffer
    (setq major-mode 'eat-mode)
    (setq-local eat-terminal t)
    (insert "header\nnothing here\n")
    (cl-letf (((symbol-function 'lzy/org-agent--term-send) #'ignore))
      (should-error (lzy/org-agent-scroll-to-last-task-complete) :type 'user-error))))

(defmacro lzy-org-agent-test--with-agent-org (&rest body)
  "Run BODY with an agenda file holding :AGENT: items A and B, a plain
TODO P, and agent buffers for A, B and an item-less Orphan."
  (declare (indent 0))
  `(let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
     (unwind-protect
         (progn
           (with-temp-file tmp
             (dolist (title '("A" "B"))
               (insert (format "* INPT %s :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: copilot\n:AGENT_SESSION_ID: id-%s\n:END:\n"
                               title title)))
             (insert "* TODO P\n"))
           (let ((org-todo-keywords '((sequence "TODO" "AGNT(g)" "INPT(p)" "|" "DONE")))
                 (org-agenda-files (list tmp))
                 (org-clock-persist nil)
                 (lzy/org-agent--marker-cache nil)
                 (lzy/org-agent--auto-clock-marker nil))
             (lzy-org-agent-test--with-agent-buffers
                 '("*agent:copilot:A*" "*agent:copilot:B*" "*agent:copilot:Orphan*")
               (unwind-protect (progn ,@body)
                 (when (org-clocking-p) (org-clock-out nil t))))))
       (when-let* ((b (find-buffer-visiting tmp)))
         (with-current-buffer b (set-buffer-modified-p nil))
         (kill-buffer b))
       (delete-file tmp))))

(defun lzy-org-agent-test--clocked-heading ()
  (and (org-clocking-p)
       (org-with-point-at org-clock-marker (org-get-heading t t t t))))

(ert-deftest lzy-org-agent-cycle-moves-clock-to-target-item ()
  (lzy-org-agent-test--with-agent-org
    (switch-to-buffer "*agent:copilot:A*")
    (lzy/org-agent-next-buffer)
    (should (equal (buffer-name) "*agent:copilot:B*"))
    (should (equal (lzy-org-agent-test--clocked-heading) "B"))
    (lzy/org-agent-prev-buffer)
    (should (equal (lzy-org-agent-test--clocked-heading) "A"))
    ;; Keyword is untouched by clocking.
    (should (equal (org-with-point-at org-clock-marker (org-get-todo-state)) "INPT"))
    ;; A buffer without an item clocks the agent task out.
    (lzy/org-agent-prev-buffer)
    (should (equal (buffer-name) "*agent:copilot:Orphan*"))
    (should-not (org-clocking-p))))

(ert-deftest lzy-org-agent-focus-loss-clocks-out-auto-clock-only ()
  (lzy-org-agent-test--with-agent-org
    (cl-letf (((symbol-function 'frame-focus-state) #'ignore))
      (switch-to-buffer "*agent:copilot:B*")
      (lzy/org-agent-prev-buffer)
      (should (equal (lzy-org-agent-test--clocked-heading) "A"))
      (lzy/org-agent--clock-out-on-focus-loss)
      (should-not (org-clocking-p))
      (should-not lzy/org-agent--auto-clock-marker)
      ;; A clock started by hand after an auto clock is left running.
      (lzy/org-agent-next-buffer)
      (with-current-buffer (find-buffer-visiting (car org-agenda-files))
        (goto-char (point-max))
        (re-search-backward "^\\* TODO P")
        (org-clock-in))
      (lzy/org-agent--clock-out-on-focus-loss)
      (should (equal (lzy-org-agent-test--clocked-heading) "P")))))

(ert-deftest lzy-org-agent-focus-kept-does-not-clock-out ()
  (lzy-org-agent-test--with-agent-org
    (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
      (switch-to-buffer "*agent:copilot:B*")
      (lzy/org-agent-prev-buffer)
      (lzy/org-agent--clock-out-on-focus-loss)
      (should (equal (lzy-org-agent-test--clocked-heading) "A")))))
