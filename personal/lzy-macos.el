:;;; lzy-macos.el -*- lexical-binding: t -*-

;;;; Summary ;;;;
;; macos stuffs
;;;;;;;;;;;;;;;;;

;;; Code:

(defconst is-mac (eq system-type 'darwin)
  "Non-nil if the current system is macOS (darwin).")

(defmacro when-mac (&rest body)
  "Execute BODY only when running on macOS."
  `(when is-mac
     ,@body))

(when-mac
 (message "Loading Mac-specific configuration...")
 (require 'lzy-sketchybar))

(provide 'lzy-macos)

;;; lzy-macos.el ends here
