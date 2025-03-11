:;;; lzy-copilot-chat.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; copilot-chat.el is to open a copilot-chat window inside emacs.
;; https://github.com/chep/copilot-chat.el
;;;;;;;;;;;;;;;;;

;;; Code:


;; Genreate a github token and save it to
;; copilot-chat-github-token-file - File path to store GitHub authentication token.
;; default is ~/.config/copilot-chat/github-token

(use-package org
  :ensure t)
(use-package markdown-mode
  :ensure t)
(use-package copilot-chat
  :straight (:host github :repo "chep/copilot-chat.el" :files ("*.el"))
  :bind (:map global-map
              ("C-c C-p" . copilot-chat-transient)
              ("C-c C-y" . copilot-chat-yank)
              ("C-c M-y" . copilot-chat-yank-pop)
              ("C-c C-M-y" . (lambda () (interactive) (copilot-chat-yank-pop -1))))
  :config
  :after (request org markdown-mode)
  ;; use copilot-chat to generate commit message
  ;; (add-hook 'git-commit-setup-hook 'copilot-chat-insert-commit-message)
  )


(provide 'lzy-copilot-chat)

;;; lzy-copilot-chat.el ends here
