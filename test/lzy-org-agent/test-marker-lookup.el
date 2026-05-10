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
discoverable after the cache is invalidated."
  (let ((tmp (make-temp-file "lzy-org-agent-test-" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file tmp
            (insert "* AGNT First :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: id-first\n:END:\n"))
          (let* ((org-agenda-files (list tmp))
                 (lzy/org-agent--marker-cache nil))
            (should (markerp (lzy/org-agent--marker-for-session "id-first")))
            (should (null (lzy/org-agent--marker-for-session "id-second")))
            ;; Now append a new heading and invalidate the cache.
            (with-temp-buffer
              (insert-file-contents tmp)
              (goto-char (point-max))
              (insert "* AGNT Second :AGENT:\n:PROPERTIES:\n:AGENT_TYPE: claude\n:AGENT_SESSION_ID: id-second\n:END:\n")
              (write-region (point-min) (point-max) tmp))
            (lzy/org-agent--invalidate-marker-cache)
            (should (markerp (lzy/org-agent--marker-for-session "id-second")))))
      (delete-file tmp))))

(provide 'test-marker-lookup)
