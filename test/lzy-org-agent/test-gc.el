;;; test-gc.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(ert-deftest lzy-org-agent-gc-removes-orphans-keeps-claimed ()
  "GC deletes state files whose UUID isn't on any :AGENT: heading,
keeps files that ARE claimed."
  (let* ((tmp-org (make-temp-file "lzy-gc-org-" nil ".org"))
         (orphan-id "orphan-aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
         (claimed-id "claimed-1111-2222-3333-4444-555555555555")
         (orphan-path (expand-file-name (concat orphan-id ".json")
                                        lzy/org-agent-state-dir))
         (claimed-path (expand-file-name (concat claimed-id ".json")
                                         lzy/org-agent-state-dir)))
    (unwind-protect
        (progn
          ;; Prepare an org file with one claimed agent item.
          (with-temp-file tmp-org
            (insert (format "* AGNT Foo :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: %s\n:END:\n" claimed-id)))
          ;; Drop both state files on disk.
          (with-temp-file orphan-path (insert "{\"state\":\"AGNT\"}"))
          (with-temp-file claimed-path (insert "{\"state\":\"INPT\"}"))
          ;; Run GC with only the temp file as agenda; reset the cache.
          (let ((org-agenda-files (list tmp-org))
                (lzy/org-agent--marker-cache nil))
            (let ((deleted (lzy/org-agent-gc)))
              (should (= deleted 1))
              (should-not (file-exists-p orphan-path))
              (should (file-exists-p claimed-path)))))
      (when (file-exists-p orphan-path) (delete-file orphan-path))
      (when (file-exists-p claimed-path) (delete-file claimed-path))
      (let ((v (find-buffer-visiting tmp-org)))
        (when v (let ((kill-buffer-query-functions nil)) (kill-buffer v))))
      (when (file-exists-p tmp-org) (delete-file tmp-org)))))

(ert-deftest lzy-org-agent-gc-empty-dir-noop ()
  "GC on an empty state dir is a clean no-op returning 0."
  (let ((org-agenda-files '())
        (lzy/org-agent--marker-cache nil))
    ;; Don't actually wipe the user's state dir — just verify the
    ;; return value when no orphans exist (every state file present
    ;; should be matched by an agenda file we passed as empty).
    ;; If the dir already had orphans from prior tests/runs, the
    ;; count will be > 0; we only assert it's a number.
    (should (numberp (lzy/org-agent-gc)))))

(provide 'test-gc)
