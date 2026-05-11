;;; lzy-denote.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; configuration of denote
;; https://protesilaos.com/emacs/denote
;;;;;;;;;;;;;;;;;

;;; Code:

(use-package denote
  :ensure t
  :init
  (setq denote-directory (expand-file-name "notes/" shared-directory))
  (setq denote-dired-directories
        (cons denote-directory
              (nthcdr 2 (directory-files denote-directory t))))
  (let ((map global-map))
    (define-key map (kbd "C-c C-n n") #'denote)
    ))
(provide 'lzy-denote)

;;; lzy-denote.el ends here
