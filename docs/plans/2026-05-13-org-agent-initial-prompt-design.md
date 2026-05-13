# Org-agent: send initial prompt on fresh launch

## Goal

On the first launch of an `:AGENT:` heading (i.e., the fresh-launch path,
not `--resume`), give the user a previewed, editable initial prompt
derived from the heading, then pass that prompt as the final positional
argument to the agent CLI so it auto-submits as the first user message.

Applies to both `claude` and `codex`. Resume launches are unaffected.

## Files touched

- `modules/lzy-org-agent.el` — three new helpers (default builder, UI
  reader, prompt mode/keymap) and a small wire-up inside
  `lzy/org-agent--launch` / `--build-cli-args`.

## Section 1 — default prompt builder

New helper `lzy/org-agent--initial-prompt-default (plist)`:

- Visits the heading at `plist`'s `:marker`.
- `org-back-to-heading t`, then `org-end-of-meta-data t` to skip
  properties, planning, and logbook.
- Reads `point` → next heading (or EOB).
- `string-trim`s the body.
- If the trimmed body is non-empty, returns `"<title>\n\n<body>"`.
- Otherwise returns just `"<title>"`.

The title is taken from the buffer's outline (`org-get-heading t t t t`),
not the buffer-name-sanitized form, so user-facing prompt text is clean.

The function never returns nil — there's always *something* to preview,
even if the user later edits it down to empty.

## Section 2 — preview/edit UI

New helper `lzy/org-agent--read-initial-prompt (default)`:

- Pops `*lzy-org-agent: initial prompt*` (`pop-to-buffer`) in a derived
  text-mode (or plain `text-mode` with a buffer-local keymap).
- Inserts `default` into the buffer; positions point at end-of-buffer.
- Sets `header-line-format` to `"C-c C-c: send | C-c C-k: abort
  launch"` so the bindings are discoverable.
- Calls `recursive-edit` to block `lzy/org-agent-open` until the user
  acts.

Local keymap:

- `C-c C-c` (`lzy/org-agent--prompt-finalize`) — captures
  `(string-trim (buffer-string))`, kills the buffer, exits recursive
  edit, and stashes the result in a let-bound dynamic variable the
  caller reads. Empty trimmed content → returns the empty string (the
  caller will treat that as "no initial prompt").
- `C-c C-k` (`lzy/org-agent--prompt-abort`) — kills the buffer, exits
  recursive edit, and signals `quit` so the whole `lzy/org-agent-open`
  unwinds cleanly. No buffer is created, no eat process spawned.

Returns the trimmed string (possibly empty) on confirm. On abort, the
signal short-circuits the launch — the caller doesn't need to branch.

## Section 3 — wire into launch path

In `lzy/org-agent--launch`, *before* computing `binary` / `cli-args` /
`full-cmd`:

- Gate on fresh-launch: `(unless (plist-get plist :initialized) …)`.
- Compute `default` via `--initial-prompt-default`.
- Call `--read-initial-prompt` to get the user-approved text (or quit).
- Store the resulting string (nil if empty) in a local that
  `--build-cli-args` can consume.

In `lzy/org-agent--build-cli-args`, add an optional `initial-prompt`
parameter:

- After the existing template-splice and `AGENT_ARGS` append, if
  `initial-prompt` is a non-empty string, append it as the final
  positional arg.
- This keeps the prompt last regardless of any user-supplied flags in
  `AGENT_ARGS`.

`shell-quote-argument` is already applied per element in `full-cmd`, so
multi-line content and shell metachars are safe.

## Edge cases

- **Resume launches** skip the entire flow — neither preview nor prompt
  arg. Matches the heading body's "not apply to resume" intent.
- **Recursive-edit quit during launch**: the buffer was pre-displayed in
  the destination window by `lzy/org-agent-open`. On abort, the user is
  left looking at an empty `*agent:…*` buffer in eat-mode but with no
  process. Fix: catch `quit` in `lzy/org-agent-open` around the
  `--launch` call and kill the about-to-be-launched buffer if no
  process was started. Done with `condition-case` + buffer-existence
  check.
- **`AGENT_INITIALIZED` flip**: `--mark-initialized` runs only after
  `eat-exec` succeeds, so an aborted preview leaves the heading
  un-initialized — the next open re-prompts. Correct.
- **Empty buffer on confirm**: treated as "send no initial prompt"
  (launch proceeds without a positional arg). User opted in by pressing
  `C-c C-c` with empty content.
- **Title containing newlines or weird chars**: `org-get-heading t t t
  t` strips tags/TODO/priority but keeps the rest verbatim; the user
  can edit before submitting if it looks wrong.

## Out of scope

- No "skip preview" customization. If the friction becomes annoying we
  can add a `lzy/org-agent-skip-prompt-preview` defcustom later.
- No persistence of edits back to the heading body. The preview buffer
  is launch-only; if you want to update the heading, edit the org file.
- No agent-type-specific prompt formatting. Both claude and codex
  receive the same positional-arg shape.
