:;;; lzy-typescript.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; typescript related configuration
;;;;;;;;;;;;;;;;;

;;; Code:

(require 'prelude-lsp)

(use-package typescript-mode
  :ensure t
  :mode "\\.ts\\'"
  :hook (typescript-mode . lsp-deferred)
  :config
  (setq typescript-indent-level 2))

(use-package web-mode
  :ensure t
  :mode (("\\.jsx\\'" . web-mode)
         ("\\.tsx\\'" . web-mode)
         ("\\.js\\'" . web-mode))
  :hook (web-mode . lsp-deferred)
  :config
  (setq web-mode-markup-indent-offset 2)
  (setq web-mode-css-indent-offset 2)
  (setq web-mode-code-indent-offset 2)
  (setq web-mode-enable-auto-pairing t)
  (setq web-mode-enable-css-colorization t)
  (setq web-mode-enable-current-element-highlight t)
  ;; Use TypeScript language server for .tsx files
  (add-to-list 'lsp-language-id-configuration '(web-mode . "typescriptreact"))
  ;; Enable JSX/TSX formatting
  (setq web-mode-enable-auto-quoting nil))

;; Add React Native specific configurations
(use-package rjsx-mode
  :ensure t
  :mode ("\\.js\\'" . rjsx-mode))

(provide 'lzy-typescript)

;;; lzy-typescript.el ends here
