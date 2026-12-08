# Org Agent Items — Design

**Date:** 2026-05-10
**Status:** Approved, ready for implementation
**Module:** `modules/lzy-org-agent.el` (new)

## Goal

Add a new kind of org item — tagged `:AGENT:` — that represents a coding-agent
CLI session (Claude Code, Codex). The item stores enough information to either
re-attach to a live agent buffer or recreate the session with the same context
after Emacs (or the system) restarts. Agent items get two extra TODO keywords —
`AGNT` (working) and `INPT` (waiting on user input) — that flip automatically
based on signals from the agent CLI.

## Reference: how EnsoAI does it

EnsoAI (`~/Projects/EnsoAI`) is the inspiration. Key findings:

- **Resume mechanism**: pure agent-CLI session IDs. EnsoAI generates a UUID at
  agent-creation time and passes it as `claude --session-id <uuid>` on first
  run; subsequent runs use `claude --resume <uuid>`. No tmux is required for
  cross-restart resume — the agent CLIs handle persistence via their own
  on-disk session files (`~/.claude/projects/<hash>/<id>.jsonl`).
- **Status detection (Claude)**: hook-driven, not CPU-driven. EnsoAI installs
  `Stop`, `PreToolUse`, `UserPromptSubmit`, `PermissionRequest` hooks in
  `~/.claude/settings.json`; the hook script POSTs the payload to a localhost
  HTTP server discovered via lockfiles. The CPU-tree heuristic
  (`PtyManager.getProcessActivity`) is a fallback for non-Claude agents.
- **Codex**: explicitly excluded from EnsoAI's session-resume path
  (`supportsSession = startsWith('claude') || === 'cursor-agent'`). Each
  EnsoAI Codex panel mounts a fresh `codex` process. EnsoAI does not solve
  Codex resume across restarts.
- **tmux** is optional in EnsoAI and gated on `isClaude`. It's a comfort
  feature for keeping scrollback alive across in-app session swaps, not the
  resume mechanism.

We adopt EnsoAI's Claude approach verbatim and beat EnsoAI on Codex by
capturing Codex's auto-generated UUID post-launch (mtime diff against
`~/.codex/sessions/`).

## Data model

### TODO keywords

Add a third sequence to `org-todo-keywords`:

```elisp
(sequence "AGNT(g)" "INPT(p)" "|" "DONE")
```

`DONE` is shared with the existing `(... | DONE(d))` sequence — org permits
that. Faces: `AGNT` blue (working), `INPT` deep pink (waiting on user).
The existing `HOLD` keyword in `lzy-org.el` is already magenta, so INPT
uses deep pink to stay visually distinct — INPT is the keyword that
most needs to attract attention.

### Tag

`:AGENT:` marks an item as agent-managed. The keyword (AGNT/INPT) is the
dynamic state; the tag is the static type marker. An item that hasn't been
launched yet may sit at any keyword — the launch command is what kicks it
into the agent state machine.

### Properties

Stored in the org `:PROPERTIES:` drawer. `AGENT_TYPE`, `AGENT_CWD`,
`AGENT_CMD`, `AGENT_ARGS`, `AGENT_HOST`, `AGENT_AHP_HOST` are added to
`org-use-property-inheritance` so child items inherit from a project parent.
`AGENT_SESSION_ID` and `AGENT_INITIALIZED` are **not** inheritable — each
agent item owns its own session.

| Property             | Inheritable | Example                        | Notes                                                      |
| -------------------- | ----------- | ------------------------------ | ---------------------------------------------------------- |
| `AGENT_TYPE`         | yes         | `claude`, `codex`, `copilot-ahp` | Selects launcher from registry                           |
| `AGENT_CWD`          | yes         | `~/Projects/foo`               | Local working directory; with `AGENT_HOST`, an absolute host-native path; unused by `copilot-ahp` (the session runs in the host's directory) |
| `AGENT_CMD`          | yes         | `claude`                       | Override binary path; defaults from `AGENT_TYPE`           |
| `AGENT_ARGS`         | yes         | `--model sonnet-4-6`           | Extra CLI args appended after the resume/session flag      |
| `AGENT_SESSION_ID`   | no          | `0f9c4e21-…`                   | Pre-filled at capture time for Claude; captured post-launch for Codex and `copilot-ahp` |
| `AGENT_INITIALIZED`  | no          | `t`                            | Set after the first successful launch                      |
| `AGENT_HOST`         | yes         | (unset = local)                | SSH host for Copilot: POSIX+tmux or Windows PowerShell+psmux |
| `AGENT_AHP_HOST`     | yes         | `devbox-host`                  | `copilot-ahp` only: SSH alias of the AHP host. Creating a Copilot item asks "Run on": `local` makes a `copilot` item, a devbox (from `~/.devbox/port-mapping.json`, or any alias) makes a `copilot-ahp` item with no `AGENT_CWD`; the default is the previous answer |

`copilot-ahp` runs `copilot --experimental --environment <id>` locally with
the same approval and model flags as `copilot`. The environment ID comes
from an in-memory table keyed by `AGENT_AHP_HOST`; on a miss Emacs reads it
over SSH from the newest `registered with Mission Control {"env_id":…}` line
in the host's `~/.copilot/logs`, which leaves the host's sessions alone. If
the client exits with "Environment '…' no longer exists", the ID is looked
up again and, when it changed, the launch is retried once. The host
ignores `--session-id` and `--model` when it creates a session, so a fresh
launch logs to a temporary `--log-dir`, reads the session ID from the
`relay createSession` line, writes it to `AGENT_SESSION_ID`, and then types
`/model <model>` and the initial prompt. Later opens pass `--resume <id>`;
the model is kept with the session on the host.

### State file

Per-session state file at `~/.emacs.d/var/org-agent/<session-id>.json`:

```json
{"state": "AGNT" | "INPT" | "DONE", "ts": 1736512000, "event": "PreToolUse"}
```

Hook script writes; Emacs `file-notify-add-watch` reads. Atomic writes via
`mktemp` + `mv` so file-notify never sees half-written content.

## Buffer & lifecycle

### Buffer name

```
*agent:<type>:<short-id>*       e.g. *agent:claude:0f9c4e21*
```

`<short-id>` = first 8 chars of `AGENT_SESSION_ID`. For Codex items that
haven't captured a UUID yet, the buffer name uses the org-id of the heading
as a placeholder until the post-launch capture writes the real UUID.

### Launch decision tree (`lzy/org-agent-open`)

1. Resolve properties (with inheritance).
2. Look up buffer by name.
3. Buffer alive (process running) → `pop-to-buffer` in MRU non-sidebar window.
4. Buffer exists but process dead → kill it, fall through to relaunch.
5. No buffer → launch fresh in `vterm` with `default-directory` set to
   `AGENT_CWD`. First-time vs subsequent flagged via `AGENT_INITIALIZED`:
   - First-time Claude: `claude --session-id <id> [args]`. Set
     `AGENT_INITIALIZED=t`.
   - First-time Codex: `codex [args]` (no flags). After ~3s, run post-launch
     hook to capture the UUID from `~/.codex/sessions/`. Set
     `AGENT_INITIALIZED=t`.
   - Subsequent Claude: `claude --resume <id> [args]`.
   - Subsequent Codex: `codex resume <id> [args]`.

### Window placement

Reuse the MRU non-sidebar window via `(get-mru-window nil nil t t)` (the same
trick we use for `lzy/org-agenda-switch-to`). Falls back to
`pop-to-buffer-same-window` if no usable window exists. Side windows are
never disturbed.

### Lifecycle endpoints

- **DONE transition**: manual. `Stop` hook fires every turn so it isn't a
  reliable "task finished" signal.
- **`lzy/org-agent-kill`**: send `vterm-send-string "/exit"` (graceful) or
  `C-d`; kill the buffer if still alive after 2s; remove the state file.
  Leaves the org keyword untouched.
- **Stale state files**: ignored on read (no matching `AGENT_SESSION_ID`
  in agenda files → drop). Manual GC via `lzy/org-agent-gc`.

## Status pipeline (Claude only in v1)

### Hook script

`~/.claude/hooks/lzy-org-agent-hook.sh`. POSIX shell + `jq`, ~30 lines:

1. Read JSON from stdin (Claude hook protocol).
2. Extract `session_id` and `hook_event_name`.
3. Map event → state:
   - `UserPromptSubmit`, `PreToolUse` → `AGNT`
   - `Notification`, `PermissionRequest` → `INPT`
   - `Stop` → `INPT` (turn done; waiting for next prompt)
4. Atomic write to `~/.emacs.d/var/org-agent/<session-id>.json`:
   `tmp=$(mktemp); echo "{...}" > "$tmp"; mv "$tmp" "$STATE_DIR/<id>.json"`.

`jq` is detected at install time; fall back to `python3 -c` if missing; warn
and skip auto-status entirely if both missing (the session still runs).

### settings.json wiring

`lzy/org-agent--ensure-claude-hooks` reads `~/.claude/settings.json`, merges
in our four hook entries, and writes back. Identification by marker
substring `lzy-org-agent-hook`. Idempotent. Called on first Claude launch
(not at Emacs startup).

### File-notify watcher

Single directory-level watch on `~/.emacs.d/var/org-agent/`. On `created` or
`changed` event:

1. Parse the `<id>.json`.
2. Look up the org item via a cached `session-id → marker` hash table built
   from `org-agenda-files` (invalidated on `after-save-hook` for org files).
3. `org-with-point-at marker` → `org-todo new-state`, with
   `org-after-todo-state-change-hook` suppressed to avoid logbook spam.
4. Refresh the ORG Todo Sidebar so the dot updates.

Catch-up scan over the whole state dir at module load, in case events were
written while Emacs was off.

## Codex (deferred status, working launch/resume)

### Capture-template behavior depends on `AGENT_TYPE`

- Claude → pre-fill `AGENT_SESSION_ID` with `(org-id-uuid)`.
- Codex → leave `AGENT_SESSION_ID` empty; first launch is plain `codex`,
  then a post-launch hook captures the UUID and writes it to the property.

### Post-launch UUID capture for Codex

`lzy/org-agent--capture-codex-session-id`:

1. Snapshot the most-recent mtime under `~/.codex/sessions/` *before* spawn.
2. After ~3s, scan for any rollout file with mtime > snapshot whose
   recorded `cwd` (peek line 1 of the JSONL) matches `AGENT_CWD`.
3. Extract `<uuid>` from filename (`rollout-…-<uuid>.jsonl`).
4. Write to the org item's `AGENT_SESSION_ID` and save the buffer.
5. Retry up to 3 times over 10s on failure. If still failing, leave a
   message recommending `lzy/org-agent-relink-codex`.

### Agent registry

```elisp
(defvar lzy/org-agent-types
  `((claude
     :binary "claude"
     :pre-fill-id t
     :launch-fresh ("--session-id" :id)
     :launch-resume ("--resume" :id)
     :post-launch nil
     :ensure-hooks lzy/org-agent--ensure-claude-hooks
     :status-watcher t)
    (codex
     :binary "codex"
     :pre-fill-id nil
     :launch-fresh ()
     :launch-resume ("resume" :id)
     :post-launch lzy/org-agent--capture-codex-session-id
     :ensure-hooks nil
     :status-watcher nil)))
```

The launcher splices `:id` with `AGENT_SESSION_ID`, appends `AGENT_ARGS`,
runs in `AGENT_CWD`. Adding Codex auto-status later is a drop-in: write a
status-watcher fn (e.g. tail `~/.codex/sessions/<id>.jsonl`) and flip
`:status-watcher` to non-nil.

## Commands

| Command                       | What it does                                                                                                    |
| ----------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `lzy/org-agent-open`          | Cursor on `:AGENT:` heading → pop existing buffer if alive, else relaunch with the right resume/session flags.  |
| `lzy/org-agent-capture`       | Capture template entry that creates a fresh `:AGENT:` item; prompts for type; pre-fills UUID for claude.        |
| `lzy/org-agent-kill`          | Cursor on `:AGENT:` heading → graceful shutdown of buffer + state file. Leaves org keyword unchanged.           |
| `lzy/org-agent-relink-codex`  | Recovery for Codex when post-launch UUID capture fails. User picks via `codex resume`; UUID is written back.    |
| `lzy/org-agent-list`          | Custom tags agenda view of all `:AGENT:` items with state + cwd + buffer-alive column. Suggested dispatch key `A`. |
| `lzy/org-agent-gc`            | Manual cleanup of orphaned state files.                                                                          |

Helper (non-interactive): `lzy/org-agent--at-point` returns a plist of
resolved `(:type :cwd :session-id :args :buffer-name :initialized)` for use
by every interactive command.

## SSH-backed Copilot sessions

For Copilot items, `AGENT_HOST` selects an SSH host and `AGENT_CWD` holds
an absolute path on that host. Emacs detects the host's SSH login shell
once per session (`echo LZYPOSIX$0`: POSIX shells print their name after
the marker, PowerShell prints nothing) and picks a backend:

- **POSIX + tmux:** capture/promotion browses the host through TRAMP. A
  detached tmux session runs the agent.
- **Windows PowerShell + psmux:** TRAMP needs a POSIX shell, so the
  folder is typed as a Windows path (e.g. `C:\src\repo`). Scripts are
  sent as base64 UTF-8 on stdin (`$input`; `[Console]::In` blocks under
  Windows OpenSSH), avoiding command-line limits and quoting. The agent
  runs in psmux's `-L shared` server, which `msft-workspace` starts at
  logon outside SSH (processes started inside an SSH command die with
  it); Emacs starts that server via WMI if it is missing. A self-deleting
  launcher under `%LOCALAPPDATA%\lzy-org-agent` runs under `pwsh` 7, whose
  native argument passing keeps quotes and newlines in the prompt intact,
  and reloads user environment variables (e.g. `COPILOT_GITHUB_TOKEN`)
  that the long-lived server may predate.

On open, Emacs creates the named session if needed, then connects EAT to
it through SSH. Closing EAT or losing SSH leaves the agent running
remotely; opening the item again reattaches. Explicit `lzy/org-agent-kill`
and the DONE hook stop the session. The host needs an
installed/authenticated `copilot` CLI, and SSH must work noninteractively
(for example, with an agent-loaded key). This keeps the Mac's local
`agency` wrapper out of the remote command. Verified end to end on a
Windows Dev Box (2026-11-18): start, survive Emacs/SSH exit, EAT
reattach, and stop.

Remote Claude hooks and Codex rollout-ID capture are not yet wired;
`AGENT_HOST` on those item types errors explicitly instead of running
an untracked agent. A Windows host whose SSH DefaultShell is cmd.exe is
rejected; set it to PowerShell.

## Out of scope for v1

- Remote Claude/Codex lifecycle integration and status watching.
- Codex auto-status — pluggable slot is in place.
- Auto-DONE on session end.
- Multi-Emacs coordination (file-notify fires in all instances; should be
  benign but unverified).
- Auto-cleanup of orphaned state files (manual GC only).

## File layout

- `modules/lzy-org-agent.el` (new) — all agent code, registered from
  `lzy-org.el` near the bottom.
- `~/.emacs.d/var/org-agent/` — state-file dir, auto-created.
- `~/.claude/hooks/lzy-org-agent-hook.sh` — installed on first Claude launch.

## Dependencies

- `vterm` (new) — added to the existing `use-package` set.
- `jq` (already present via Homebrew on this machine; runtime fallback to `python3`).
- Built-in: `org`, `org-id`, `file-notify`.
