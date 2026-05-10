;;; test-marker-lookup.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-agent)

(ert-deftest lzy-org-agent-marker-lookup-finds-by-session-id ()
  "Lookup returns a marker for an :AGENT: heading whose AGENT_SESSION_ID matches."
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* AGNT One :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: id-aaa\n:END:\n"
                    "* AGNT Two :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: id-bbb\n:END:\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil)
                 (marker (lzy/org-agent--marker-for-session "id-bbb")))
            (should (markerp marker))
            (org-with-point-at marker
              (should (string-match-p "Two" (org-get-heading t t))))))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-marker-lookup-returns-nil-when-missing ()
  "Lookup returns nil when no heading has that session id."
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp (insert "* TODO Plain\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil))
            (should (null (lzy/org-agent--marker-for-session "id-zzz")))))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-marker-lookup-skips-non-agent-items ()
  "An entry with AGENT_SESSION_ID set but no :AGENT: tag must not match
\(defends against accidental property reuse on plain TODOs)."
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* TODO Plain\n:PROPERTIES:\n:AGENT_SESSION_ID: id-stray\n:END:\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil))
            (should (null (lzy/org-agent--marker-for-session "id-stray")))))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-marker-lookup-refreshes-on-cache-miss ()
  "First call builds the cache; later adding a new agent item should be
discoverable after the cache is invalidated and any stale buffer killed."
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* AGNT First :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: id-first\n:END:\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil))
            (should (markerp (lzy/org-agent--marker-for-session "id-first")))
            (should (null (lzy/org-agent--marker-for-session "id-second")))
            ;; Append a new heading via a fresh temp buffer (avoids touching
            ;; the buffer currently visiting tmp).
            (with-temp-buffer
              (insert-file-contents tmp)
              (goto-char (point-max))
              (insert "* AGNT Second :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: id-second\n:END:\n")
              (write-region (point-min) (point-max) tmp))
            ;; Kill the visiting buffer so the next rebuild reopens fresh.
            (let ((visitor (find-buffer-visiting tmp)))
              (when visitor
                (let ((kill-buffer-query-functions nil))
                  (kill-buffer visitor))))
            (lzy/org-agent--invalidate-marker-cache)
            (should (markerp (lzy/org-agent--marker-for-session "id-second")))))
      (let ((visitor (find-buffer-visiting tmp)))
        (when visitor
          (let ((kill-buffer-query-functions nil))
            (kill-buffer visitor))))
      (delete-file tmp))))

(ert-deftest lzy-org-agent-marker-lookup-rejects-dead-markers ()
  "When the cached marker's buffer has been killed, the lookup must
rebuild and return a live marker (or nil). Returning the dead marker
would crash the Task 12 watcher."
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* AGNT One :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: id-live\n:END:\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil))
            ;; Prime the cache.
            (should (markerp (lzy/org-agent--marker-for-session "id-live")))
            ;; Kill the buffer behind the cached marker.
            (let ((visitor (find-buffer-visiting tmp)))
              (when visitor
                (let ((kill-buffer-query-functions nil))
                  (kill-buffer visitor))))
            ;; The cached marker is now dead; the lookup must rebuild
            ;; and return a fresh live marker.
            (let ((m (lzy/org-agent--marker-for-session "id-live")))
              (should (markerp m))
              (should (buffer-live-p (marker-buffer m))))))
      (let ((visitor (find-buffer-visiting tmp)))
        (when visitor
          (let ((kill-buffer-query-functions nil))
            (kill-buffer visitor))))
      (delete-file tmp))))

(provide 'test-marker-lookup)
