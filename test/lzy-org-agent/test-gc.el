;;; test-gc.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(defmacro lzy-org-agent--with-temp-state-dir (&rest body)
  "Run BODY with `lzy/org-agent-state-dir' bound to a temporary directory."
  (declare (indent 0))
  `(let* ((tmp-state-dir (make-temp-file "lzy-org-agent-state-" t))
          (lzy/org-agent-state-dir (file-name-as-directory tmp-state-dir)))
     (unwind-protect
         (progn ,@body)
       (delete-directory tmp-state-dir t))))

(ert-deftest lzy-org-agent-gc-removes-orphans-keeps-claimed ()
  "GC deletes state files whose UUID isn't on any :AGENT: heading,
keeps files that ARE claimed."
  (lzy-org-agent--with-temp-state-dir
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
        (let ((v (find-buffer-visiting tmp-org)))
          (when v (let ((kill-buffer-query-functions nil)) (kill-buffer v))))
        (when (file-exists-p tmp-org) (delete-file tmp-org))))))

(ert-deftest lzy-org-agent-gc-empty-dir-noop ()
  "GC on an empty state dir is a clean no-op returning 0."
  (lzy-org-agent--with-temp-state-dir
    (let ((org-agenda-files '())
          (lzy/org-agent--marker-cache nil))
      (should (= 0 (lzy/org-agent-gc))))))

(provide 'test-gc)
