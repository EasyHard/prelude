# Remote Copilot CLI from Emacs EAT

**Versions:** GNU Emacs **31.1**, EAT **0.9.4**, and Copilot CLI **1.0.92**
(local versions supplied for this report). The installed EAT `eat.el` and
`eat.texi` match upstream
[`v0.9.4` (`c91451f`)](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/)
byte-for-byte. Sources below are that pinned release, GNU Emacs/TRAMP manuals,
OpenSSH, and GitHub's CLI docs; CLI flags were also checked against
`copilot --help` from the installed 1.0.92.

## Two ways to run it

1. **Local EAT, SSH inside it (simplest):** From a local Emacs buffer, run
   `C-u M-x eat` for a fresh terminal, then type `ssh user@host`, followed by
   `cd /path/to/repo && copilot`. Alternatively, in the local EAT shell run
   `ssh -t user@host 'cd /path/to/repo && exec copilot'`; `-t` explicitly
   requests a remote TTY for a command, while `-T` disables one. EAT and the
   `ssh` client run **locally**; the SSH login shell, repository operations,
   and Copilot CLI run **on the host**. The EAT buffer's Emacs
   `default-directory` does not thereby become a TRAMP path. [EAT 0.9.4 launch and
   prefixes](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.texi#L116-L140);
   [OpenSSH remote command and `-t`](https://man.openbsd.org/ssh#t).
   On a Windows SSH host, run Copilot from PowerShell or WSL rather than
   assuming the Unix-style `cd` example applies.
   [Copilot CLI supported platforms](https://docs.github.com/en/copilot/concepts/copilot-surfaces/copilot-cli#supported-operating-systems).

2. **EAT launched from a TRAMP directory (remote process):** Visit
   `/ssh:user@host:/path/to/repo/` in Emacs (e.g. `C-x C-f` to open Dired);
   *from that remote buffer*, run `C-u C-u M-x eat`, enter a shell that
   **exists on the host** (e.g. `/bin/sh`), then type `copilot`. This
   double-prefix creates a fresh buffer and prompts for the shell command.
   `C-u M-x eat` also creates a fresh buffer but chooses its shell from
   **local** `explicit-shell-file-name`, `ESHELL`, or `shell-file-name`,
   which might not exist on the host. EAT 0.9.4 has **no**
   `eat-tramp-shells` option. The new buffer inherits the TRAMP directory;
   EAT invokes `make-process` with `:file-handler t` and a PTY, so TRAMP's
   SSH handler starts the shell and Copilot **remotely**. Emacs/EAT's
   display and input processing stay local. Plain `M-x eat` can reuse
   `*eat*`, possibly a local session. [EAT 0.9.4 entry points](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.el#L7045-L7094);
   [EAT process creation](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.el#L6960-L6990);
   [Emacs `make-process` file-handler semantics](https://www.gnu.org/software/emacs/manual/html_node/elisp/Asynchronous-Processes.html);
   [TRAMP remote processes/TTYs](https://www.gnu.org/software/emacs/manual/html_node/tramp/Remote-processes.html#Remote-process-connection-type).

**Do not conflate these:** `C-u C-u M-x eat` prompts for a **shell command**,
so entering `ssh user@host` there from a local buffer starts a local SSH
client, not a TRAMP-backed EAT process. Conversely a TRAMP directory selects
the remote process handler, not an implicit `ssh` command typed into a local
terminal. A no-network Emacs 31.1 `emacs -Q` check against installed EAT 0.9.4
confirmed that double-prefix `/bin/sh` launch inherits
`/ssh:user@host:/path/to/repo/` and passes `("/usr/bin/env" "sh" "-c" "/bin/sh")`
to `eat-exec` (process creation was stubbed; no SSH login was tested).
[EAT 0.9.4 command semantics](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.el#L7045-L7094).

## Applicability to this Emacs config

The Org-agent integration now supports persistent **remote Copilot**
sessions when `AGENT_HOST` is set. On an `:AGENT:` item, set
`AGENT_TYPE` to `copilot`, `AGENT_HOST` to an SSH host alias, and
`AGENT_CWD` to an absolute path on that host. The capture/promotion
directory prompt can browse the host through TRAMP; opening an existing
item with `AGENT_HOST` but no `AGENT_CWD` prompts for a remote directory
as well. Run
`M-x lzy/org-agent-open`: EAT attaches via SSH to a tmux session (POSIX
host) or psmux session (Windows PowerShell host) running Copilot there. Closing the EAT buffer merely disconnects;
opening the item again reattaches to the same process. Use
`M-x lzy/org-agent-kill` only when you want to **stop** that process.
On a slow link, EAT line mode (`C-c C-l`) lets you edit the prompt
locally; RET sends it without its trailing newline, then a carriage
return after `lzy/org-agent-line-submit-delay` (0.3 s) submits it.
Copilot treats a newline as "insert line" and text plus an immediate
return as a paste, so neither alone submits.

A POSIX host needs `tmux`; a Windows host needs PowerShell as its SSH
DefaultShell, `psmux`, and PowerShell 7 (`pwsh`), and takes a typed
Windows path instead of the TRAMP folder picker. Either host needs its
own installed and authenticated Copilot CLI. SSH access must be noninteractive for
startup checks; the tmux attachment uses `TERM=xterm-256color` so the
remote host does not need EAT's terminfo files. If `AGENT_CMD` is set,
it names a binary on the host. Remote Claude/Codex properties currently produce an
explicit error, since their local-only hooks and rollout lookup have
not been moved to the host. The manual EAT/SSH workflows above remain
available independently of Org-agent integration.

## Prerequisites and caveats

- The host needs SSH access; **Copilot CLI must be installed and
  authenticated on that host**, not just the Emacs machine. The direct
  TRAMP/EAT route additionally requires a Unix shell, `/usr/bin/env`, `sh`,
  and `stty` on the host; for Windows, use the local-EAT-then-SSH route and
  start PowerShell or WSL remotely. GitHub documents
  `npm install -g @github/copilot` with Node.js 22+ as one installation
  option, `copilot` to start, and device-code login for remote/SSH terminals.
  You do not need Emacs or EAT installed remotely.
  [EAT 0.9.4 launcher](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.el#L6960-L6990);
  [CLI install](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli#installing-with-npm-all-platforms);
  [CLI use](https://docs.github.com/en/copilot/how-tos/use-copilot-agents/use-copilot-cli#using-copilot-cli);
  [SSH authentication](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/authenticate-copilot-cli#authenticating-with-oauth).
- For full-screen interactive CLI, use EAT's character-oriented input and a
  working TTY, not a line-oriented `M-x shell`. EAT starts processes with
  `process-connection-type t` and supports full-screen applications; its
  default semi-char mode keeps some Emacs keys, while `C-c M-d` enters
  char mode and `C-M-m` returns. GNU TRAMP supports remote PTYs but warns
  remote-process handling differs from local processes. The third-party
  `multi-term` wraps built-in `term` and, on TRAMP paths, sends `ssh` and
  `cd` as terminal input rather than using EAT's file-handler launch.
  [EAT 0.9.4 modes](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.texi#L192-L211);
  [char mode](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.texi#L310-L337);
  [TRAMP PTY](https://www.gnu.org/software/emacs/manual/html_node/tramp/Remote-processes.html#Remote-process-connection-type);
  [multi-term source](https://github.com/manateelazycat/multi-term/blob/017c77c550115936860e2ea71b88e585371475d5/multi-term.el#L631-L669).
- EAT advertises a `TERM=eat-*` variant and injects `TERMINFO` and
  `EAT_SHELL_INTEGRATION_DIR` pointing to its **local** installation.
  Those paths may not exist on the SSH host. If a remote program reports
  an unknown terminal, check `echo "$TERM"; infocmp "$TERM"` remotely;
  provide matching EAT terminfo there or use a tested, supported
  `TERM` value. Do not assume EAT's Bash/Zsh integration scripts are on the
  host. EAT's OSC working-directory tracker explicitly ignores hostnames
  different from the local Emacs host, so after `cd` on SSH the EAT
  `default-directory` need not follow the remote shell (even if it started
  as a TRAMP path).
  [Environment setup](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.el#L647-L701)
  [and process launch](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.el#L6960-L6989);
  [terminal troubleshooting](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.texi#L1179-L1219);
  [shell integration](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.texi#L473-L516);
  [CWD hostname check](https://codeberg.org/akib/emacs-eat/src/commit/c91451f2d17453c19d3fa76faa4945cbe54e14ce/eat.el#L5121-L5141).
- To **resume** a closed CLI session, reconnect to the **same host and
  account**, then run `copilot --continue` for the latest closed session
  or `copilot --resume` (or interactive `/resume`) to select one. CLI session
  state lives in that machine's `~/.copilot/session-state/`, not automatically
  on the local Emacs machine. This is saved-context resume, not preservation
  of a running process across an SSH disconnect. Copilot CLI 1.0.92
  `copilot --help`
  additionally lists `--session-id` for a new/resumed session ID and
  `--connect` for a Copilot remote session; **neither initiates SSH**.
  [CLI resume](https://docs.github.com/en/copilot/how-tos/use-copilot-agents/use-copilot-cli#resume-an-interactive-session);
  [CLI session storage](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference#directory-overview).
