(prelude-require-package 'org-roam)

(setq org-roam-directory (expand-file-name "org-roam/" sharedorg-directory))
(org-roam-db-autosync-mode)
;; only supported after Emacs 29
(setq org-roam-database-connector 'sqlite-builtin)

(provide 'lzy-org-roam)
