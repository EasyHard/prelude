# Sidebar `C-c o`: promote-on-demand into an agent item

## Goal

In the ORG Todo Sidebar buffer (`*ORG Todo Sidebar*`), pressing `C-c o`
on any agenda line opens an agent session for the underlying heading.
If the heading is not yet an `:AGENT:` item, it is promoted in place:
agent properties are resolved from the heading or inheritance, prompted
only when missing, written to the heading, the `:AGENT:` tag is added,
and the TODO keyword is flipped to `AGNT`. After that, the existing
launch flow (`lzy/org-agent-open`) runs unchanged.

The existing `S-RET` binding (`lzy/org-agenda-capture-child`) is left
alone. `C-c o` is only active inside the sidebar buffer, not in other
org-agenda buffers.

## Files touched

- `modules/lzy-org.el` — new buffer-local minor mode for the sidebar
  buffer, new agenda wrapper command, finalize-hook to enable the mode.
- `modules/lzy-org-agent.el` — new shared prompt helper, refactored
  capture template to use it, new promote helper, one-line addition at
  the top of `lzy/org-agent-open`.

## Section 1 — buffer-local minor mode for the sidebar buffer

Today, `lzy/org-todo-sidebar-mode-map` (lzy-org.el:652) is a *global*
minor-mode keymap for hotkeys pressed *outside* the sidebar to control
it (f7 toggle, refresh, focus). The sidebar buffer itself has no
buffer-specific keymap; sidebar-only behavior is gated by checking
`buffer-name` from `org-agenda-finalize-hook` (the pattern used by
`lzy/org-todo-sidebar--hide-empty-blocks` at lzy-org.el:610-650).

Introduce a proper buffer-local minor mode so future sidebar-buffer-only
bindings have a home:

```elisp
(defvar lzy/org-todo-sidebar-buffer-mode-map (make-sparse-keymap)
  "Keymap active inside the sidebar buffer itself.
Distinct from `lzy/org-todo-sidebar-mode-map', which is global and
controls the sidebar from elsewhere.")

(define-key lzy/org-todo-sidebar-buffer-mode-map (kbd "C-c o")
            #'lzy/org-agenda-open-agent)

(define-minor-mode lzy/org-todo-sidebar-buffer-mode
  "Minor mode active in the ORG Todo sidebar agenda buffer."
  :keymap lzy/org-todo-sidebar-buffer-mode-map)

(defun lzy/org-todo-sidebar--enable-buffer-mode ()
  (when (equal (buffer-name) lzy/org-todo-sidebar-buffer-name)
    (lzy/org-todo-sidebar-buffer-mode 1)))

(add-hook 'org-agenda-finalize-hook
          #'lzy/org-todo-sidebar--enable-buffer-mode)
```

Buffer-local minor-mode keymaps take precedence over `org-agenda-mode-map`
and over `lzy/org-agenda-extras-map` (which is itself a minor-mode keymap
on all agenda buffers).

## Section 2 — agenda wrapper command `lzy/org-agenda-open-agent`

In `lzy-org.el`, near `lzy/org-agenda-switch-to`:

```elisp
(defun lzy/org-agenda-open-agent ()
  "Open the agent for the agenda item at point.
If the heading isn't yet an :AGENT: item, promote it (gather props,
add :AGENT: tag, flip to AGNT) before launching.  See
`lzy/org-agent-open' for the promote-on-demand logic."
  (interactive)
  (let ((marker (or (org-get-at-bol 'org-marker)
                    (org-get-at-bol 'org-hd-marker))))
    (unless marker (user-error "No agenda item at point"))
    (org-with-point-at marker
      (lzy/org-agent-open))))
```

Mirrors the marker resolution at lzy-org.el:984-990. All heavy lifting
lives in `lzy/org-agent-open`.

## Section 3 — promote-on-demand + shared prompt helper

### New shared helper

In `lzy-org-agent.el`, near `lzy/org-agent--capture-uuid` (line 510):

```elisp
(defun lzy/org-agent--prompt-for-properties (&optional type-default cwd-default)
  "Prompt for AGENT_TYPE and AGENT_CWD; return plist (:type :cwd).
TYPE-DEFAULT seeds the completing-read default (when `claude' or `codex').
CWD-DEFAULT seeds the directory prompt; falls back to `default-directory'.
CWD is normalized via `directory-file-name'+`expand-file-name'."
  (let* ((td (if (member type-default '("claude" "codex"))
                 type-default "claude"))
         (type (completing-read "Agent type: "
                                '("claude" "codex") nil t td))
         (cwd-init (or (and cwd-default
                            (file-name-as-directory
                             (expand-file-name cwd-default)))
                       default-directory))
         (cwd-raw (read-directory-name "Working directory: " cwd-init))
         (cwd (directory-file-name (expand-file-name cwd-raw))))
    (list :type type :cwd cwd)))
```

### Refactor `lzy/org-agent--capture-template-string`

Replace lines 539-572 of `lzy-org-agent.el` to delegate the two prompts
to the shared helper. Behavior is unchanged: capture still always
prompts, with anchor-inherited values as defaults.

```elisp
(defun lzy/org-agent--capture-template-string ()
  "..."
  (let* ((inherited-type (lzy/org-agent--inherit-from-anchor "AGENT_TYPE"))
         (inherited-cwd  (lzy/org-agent--inherit-from-anchor "AGENT_CWD"))
         (props (lzy/org-agent--prompt-for-properties inherited-type inherited-cwd))
         (type  (plist-get props :type))
         (cwd   (plist-get props :cwd))
         (uuid  (if (string= type "claude") (lzy/org-agent--capture-uuid) "")))
    (format "* AGNT %%? :AGENT:
:PROPERTIES:
:AGENT_TYPE: %s
:AGENT_CWD: %s
%s:END:
"
            type cwd
            (if (string= uuid "") ""
              (format ":AGENT_SESSION_ID: %s\n" uuid)))))
```

### New `lzy/org-agent--promote-heading`

```elisp
(defun lzy/org-agent--promote-heading ()
  "Promote the heading at point into an :AGENT: item.
No-op if the heading already carries the `:AGENT:' tag directly.
Otherwise: resolve AGENT_TYPE/AGENT_CWD from heading or inherited
properties, prompt only for what's missing, write them to the
heading, pre-fill a fresh AGENT_SESSION_ID for claude when absent,
add the :AGENT: tag, and flip TODO state to AGNT."
  (unless (org-at-heading-p)
    (user-error "Not on a heading"))
  (unless (member "AGENT" (org-get-tags nil t))
    (let* ((existing-type (org-entry-get (point) "AGENT_TYPE" t))
           (existing-cwd  (org-entry-get (point) "AGENT_CWD" t))
           (props (if (and existing-type existing-cwd)
                      (list :type existing-type
                            :cwd (directory-file-name
                                  (expand-file-name existing-cwd)))
                    (lzy/org-agent--prompt-for-properties
                     existing-type existing-cwd)))
           (type (plist-get props :type))
           (cwd  (plist-get props :cwd)))
      (org-entry-put (point) "AGENT_TYPE" type)
      (org-entry-put (point) "AGENT_CWD"  cwd)
      (when (and (string= type "claude")
                 (not (org-entry-get (point) "AGENT_SESSION_ID")))
        (org-entry-put (point) "AGENT_SESSION_ID"
                       (lzy/org-agent--capture-uuid)))
      (org-toggle-tag "AGENT" 'on)
      (let ((org-after-todo-state-change-hook nil)
            (org-log-done nil))
        (org-todo "AGNT")))))
```

### One-line addition in `lzy/org-agent-open` (lzy-org-agent.el:295)

```elisp
(defun lzy/org-agent-open ()
  "..."
  (interactive)
  (lzy/org-agent--promote-heading)              ; <-- new
  (let* ((plist (lzy/org-agent--at-point))
         ...))
```

### Design notes

- **Inheritance lookup**: `org-entry-get … t` matches how `--at-point`
  resolves inherited props (lzy-org-agent.el:162-167). The
  `--inherited-properties` list at line 100 already includes
  `AGENT_TYPE` and `AGENT_CWD`. `AGENT_SESSION_ID` is intentionally
  non-inheritable (line 103-107), so a child of a session-bearing
  parent will still need its own UUID generated on promotion.
- **Property writes go on the heading itself** so a subsequent `C-c o`
  doesn't re-prompt.
- **`AGENT_CWD` normalization** (`directory-file-name`+`expand-file-name`)
  matches the capture template at lzy-org-agent.el:561.
- **UUID pre-fill only for claude**, only when not already set — matches
  the capture template. Codex gets its session id later via
  `:post-launch` (lzy/org-agent--capture-codex-session-id).
- **`AGENT_INITIALIZED` is left unset.** The existing `--mark-initialized`
  (called from `--launch` at line 288) sets it after the eat buffer is
  wired up. If launch fails midway, the heading is half-promoted
  (has tag + props) but not marked initialized, so a retry re-launches
  fresh rather than trying `--resume`.
- **`org-todo` is wrapped** to suppress `org-after-todo-state-change-hook`
  (which is what flips state-on-watcher logic) and `org-log-done`,
  matching the watcher's own `--apply-state` pattern at
  lzy-org-agent.el:843-846.
- **No `save-buffer` in the promote helper.** `--mark-initialized`
  saves after a successful launch (line 220-223). Half-promotions on
  launch failure remain in-memory until the user saves manually.
- **No-op when `:AGENT:` is already directly tagged on the heading.**
  Existing callers (`lzy/org-agenda-switch-to` on `:AGENT:` items,
  capture flow, `lzy/org-agent-kill` via `--at-point`) are unaffected.
- **Guarded against non-heading point**: the early `user-error` mirrors
  the contract of `--at-point` (line 159-161).

## Out of scope

- A complementary "demote" command (kill agent + strip `:AGENT:` tag).
  Acknowledged in conversation but deferred.
- Changing the existing `S-RET` binding in any way.
- Sidebar visual indicators for promotable headings.

## Testing notes

Manual smoke tests in `*ORG Todo Sidebar*`:

1. `C-c o` on a plain `TODO` heading with no agent properties anywhere
   in the parent chain → prompts for type + cwd, writes both,
   pre-fills UUID (for claude), adds `:AGENT:` tag, flips to `AGNT`,
   launches the eat buffer.
2. `C-c o` on a plain `TODO` heading whose grandparent sets
   `AGENT_TYPE` and `AGENT_CWD` → no prompts; props are written
   directly to the heading (so org-entry-get without inheritance now
   finds them); claude session-id is generated fresh.
3. `C-c o` on a heading that already has `:AGENT:` and a running
   session → pops to the existing eat buffer (no promote, existing
   `lzy/org-agent-open` behavior).
4. `C-c o` outside the sidebar buffer → key does nothing
   (`lzy/org-todo-sidebar-buffer-mode` not active).
5. `S-RET` in the sidebar still runs `lzy/org-agenda-capture-child`
   unchanged.
6. `q` in the sidebar still kills the agenda buffer
   (`org-agenda-quit`).
