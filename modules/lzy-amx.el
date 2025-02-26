;;; amx is a replacement of smex, which provides M-x history etc
;;; also shows key bindings in M-x

;;; Code:


;;; smex, remember recently and most frequently used commands
;;(require 'smex)
;;(setq smex-save-file )
;;(smex-initialize)
;;(global-set-key (kbd "M-x") 'smex)
;;(global-set-key (kbd "M-X") 'smex-major-mode-commands)

;; modern replacement of smex
(use-package amx
  :ensure t
  :init
  (amx-mode 1)
  :custom
  (amx-backend 'auto)
  (amx-save-file (expand-file-name ".smex-items" prelude-savefile-dir))
  (amx-history-length 50))

(provide 'lzy-amx)

;;; lzy-amx.el ends here
