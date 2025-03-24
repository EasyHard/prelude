;;;; lzy-aider.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; aider is an extension for emacs
;;;;;;;;;;;;;;;;;

;;; Code:

(use-package aider
  :straight (:host github :repo "tninja/aider.el" :files ("aider.el" "aider-core.el" "aider-file.el" "aider-code-change.el" "aider-discussion.el" "aider-prompt-mode.el"))
  :config
  ;; For latest claude sonnet model
  (setq aider-args '("--model" "sonnet"))
  ;; Or chatgpt model
  ;; (setq aider-args '("--model" "o3-mini"))
  ;; (setenv "OPENAI_API_KEY" <your-openai-api-key>)
  ;; Or use your personal config file
  ;; (setq aider-args `("--config" ,(expand-file-name "~/.aider.conf.yml")))
  ;; ;;
  ;; Optional: Set a key binding for the transient menu
  )

(provide 'lzy-aider)

;;; lzy-aider.el ends here
