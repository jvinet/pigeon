# Pigeon

## Front Matter

Pigeon is a tmux plugin for people who run AI agents in multiple tmux windows
and want visual feedback on each agent's status (running, done, waiting on a
decision). When an agent changes to a new state, Pigeon will notice and change
the colour of the corresponding tmux tab.

![Pigeon tab colours](docs/pigeon1.png)

In addition, Pigeon will give you a little heads-up display of all running
agents, their status, and which ones you haven't checked on since they last
changed state. It's a very convenient view to decide what needs your attention
next.

![Pigeon HUD](docs/pigeon2.png)

Lastly, Pigeon provides an "AFK mode" that can be toggled (automatically or
manually) within tmux. If in AFK mode, Pigeon will send a push notification to
your phone when an agent changes state. It currently uses
[ntfy.sh](https://ntfy.sh) for this, but other message adapters could be added.

## Introduction

Pigeon tells you when an AI agent running in tmux changes state. When an agent
needs input or finishes, its window's tab turns yellow (needs-input) or red
(done), and stays that way until you visit the window. While the agent works,
the tab shows a small marker. When an agent's command waits for you to approve
it in [hangman](#hangman), the tab turns magenta (needs-approval). When you are
away from the keyboard, Pigeon also pushes a notification to your phone through
[ntfy](https://ntfy.sh). `<prefix> P` opens a
[list of your agents](#the-panes-list) and their states, and Enter takes you to
the one you pick.

It supports Claude Code, Pi, OpenCode,
[hax](https://github.com/OleksandrChekhovskyi/hax),
[maki](https://github.com/tontinton/maki),
[hangman](https://github.com/jvinet/hangman), and [kingpin](#kingpin).

## Install

Pigeon runs from a git clone: tmux loads its `pigeon.tmux`, and each harness
runs its `bin/pigeon`. [TPM](https://github.com/tmux-plugins/tpm) can keep the
clone for you.

1. **tmux.** Add Pigeon to your TPM plugins in `~/.tmux.conf`, then press
   `<prefix> I`:

   ```tmux
   set -g @plugin 'jvinet/pigeon'
   ```

   TPM clones it into `~/.tmux/plugins/pigeon` and loads `pigeon.tmux` from
   there.

   Without TPM, clone it yourself
   (`git clone https://github.com/jvinet/pigeon`), and load the clone with one
   line in `~/.tmux.conf` instead. Running it again, as `tmux source-file` does,
   is safe:

   ```tmux
   run-shell '/path/to/pigeon/pigeon.tmux'
   ```

2. **PATH.** Link `bin/pigeon` onto your PATH. It finds its clone through the
   link:

   ```sh
   ln -s ~/.tmux/plugins/pigeon/bin/pigeon ~/.local/bin/pigeon
   ```

3. **Harnesses.** `pigeon install all` wires Claude Code, Pi, OpenCode and maki
   to the same clone, and prints the alias that starts hax through Pigeon. Each
   harness's section below says what it changes.
4. **hangman.** If your agents send commands through hangman, add its notify
   line to hangman's `client.toml`; see [hangman](#hangman).
5. **Check.** `pigeon status` says whether tmux, each harness and hangman run
   this clone.

`<prefix> U` updates the clone with a `git pull`. Run `pigeon install all` again
afterwards, so the harnesses get any hook the update added. Pi, OpenCode and
maki load their plugin's new code when they next start (for OpenCode's service,
`opencode service restart`; maki also takes it on `/reload`).

Before you take Pigeon out of TPM's list, run `pigeon uninstall all`. TPM's
clean (`<prefix> M-u`) deletes the clone, and the harnesses would be left
running a `bin/pigeon` that is gone.

**If you work on Pigeon,** point TPM at your working copy instead:
`set -g @plugin '/path/to/pigeon#main'`. TPM clones a local path as it does a
GitHub one, and `#main` makes it clone `main`, not whichever branch the working
copy has checked out. Your agents then run its committed `main`: an edit reaches
them only once you commit it and press `<prefix> U`. Ask the installed `pigeon`
for its status: the working copy's `bin/pigeon status` reports that tmux loaded
another checkout.

## tmux

Once Pigeon is loaded (see [Install](#install)), reference its formats from your
own. Each `#{E:...}` expands the option as a format, and expands to nothing when
Pigeon isn't loaded:

```tmux
set -g status-left '#[fg=#009ddc] #S #{E:@pigeon-fmt-afk}#[fg=#d9d8d8]'
setw -g window-status-current-format '#I:#W#{E:@pigeon-fmt-running}#[default]'
setw -g window-status-format '#{E:@pigeon-fmt-tab}#I:#W#{E:@pigeon-fmt-running}#[default]'
```

| Reference                  | Put it in                               | Expands to                                                                                                                                                                    |
| -------------------------- | --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `#{E:@pigeon-fmt-tab}`     | `window-status-format`, before the text | The needs-input, needs-approval or done style, from the moment an agent in the window needs input, waits on hangman or finishes while no client views it, until a client does |
| `#{E:@pigeon-fmt-running}` | Both window-status formats              | The running marker, while an agent in the window works                                                                                                                        |
| `#{E:@pigeon-fmt-afk}`     | `status-left`                           | The AFK indicator, while manual AFK is on                                                                                                                                     |

- **Several agents in one window:** needs-input beats needs-approval, which
  beats done, which beats running. A tab that shows a color shows no marker.
- **A change you watch colors nothing.** If a client is viewing the window when
  the agent needs input or finishes, the tab stays as it is.
- **AFK Mode:** `<prefix> BSpace` turns manual AFK on and off for the whole tmux
  server, and `#{E:@pigeon-fmt-afk}` shows it in every session.
- **The panes list:** `<prefix> P` opens a popup that lists every agent; see
  [The panes list](#the-panes-list).

Pigeon never changes your own options. It sets only its own `@pigeon-*` options,
so a window color you picked with your own bindings survives. The look options
take effect at the next redraw, and you can set them before or after the line
that loads Pigeon:

| Option                         | Default                                                                                              |
| ------------------------------ | ---------------------------------------------------------------------------------------------------- |
| `@pigeon-needs-input-style`    | `bg=yellow,fg=black`                                                                                 |
| `@pigeon-needs-approval-style` | `bg=magenta,fg=black`                                                                                |
| `@pigeon-done-style`           | `bg=red,fg=black`                                                                                    |
| `@pigeon-running-style`        | `bg=green,fg=black` (only the [panes list](#the-panes-list) uses it: a running tab shows the marker) |
| `@pigeon-running-marker`       | `…` (needs a UTF-8 terminal; use plain text otherwise)                                               |
| `@pigeon-afk-indicator`        | `#[fg=#ffcc00]AFK `                                                                                  |
| `@pigeon-afk-key`              | `BSpace` (read when `pigeon.tmux` runs)                                                              |
| `@pigeon-panes-key`            | `P` (read when `pigeon.tmux` runs)                                                                   |

## The panes list

`<prefix> P` opens a popup that lists every pane with an agent: where it is, the
agent, its state, and what it waits on. These are the rows in the panes section
of `pigeon status`. Pick one, and Enter takes you there: to its session, its
window and the pane.

```
┌─ pigeon ─────────────────────────────────────────────────────────────────┐
│ PANE  WHERE      WINDOW       AGENT    STATE                             │
│ %1    devbox:2   website      claude   done            ●                 │
│ %2    devbox:4   hangman      claude   needs-approval    hangman K7QX    │
│ %3    devbox:6   api-backlog  pi       needs-input     ● Bash permission │
│ %4    devbox:10  pigeon       claude   running                           │
│                                                                          │
│ ↑↓ move · enter go · q close · ● not seen yet                            │
└──────────────────────────────────────────────────────────────────────────┘
```

(Captured from a private tmux server. On a terminal, each state has its colors,
and the selected row is drawn in reverse video.)

| Key                     | Does                                        |
| ----------------------- | ------------------------------------------- |
| Up and Down, or k and j | Move the selection                          |
| Enter                   | Go to the selected pane, and close the list |
| q or Esc                | Close the list                              |

- **It starts on the pane that most needs you:** needs-input, then
  needs-approval, then done, then running. Among panes in one state, one you
  haven't seen yet (`●`) comes first. So `<prefix> P` then Enter takes you to
  the agent that waits on you.
- **It keeps up.** It reads the panes again every 2 seconds, and the selection
  stays on its pane while rows come and go.
- **Each agent has one row**, even when its window is in more than one
  session: a session group (`new-session -t`, which gives each client its own
  current window), or a window linked into another session. The row names your
  own session when that session has the window, and Enter keeps you in it.
- **Each state shows in its tab's style**, from the look options above, and
  running, which has no tab color, in `@pigeon-running-style` (green). A tmux
  3.8 theme color (`themeyellow`, ...) shows as the terminal's own color of that
  name.
- **The popup fits its rows**, up to the size of your terminal. The list scrolls
  when there are more rows than fit, and cuts a wait too long for the width with
  `…`.
- `@pigeon-panes-key` sets the key. `pigeon.tmux` binds it each time it runs, as
  it does the AFK key, over any binding the key had.

`pigeon panes` run in a pane shows the same list there, and Enter moves the
client that views that pane. Piped, or outside tmux, it prints the rows once.

## Claude Code

```sh
pigeon install claude     # adds Pigeon's hooks to ~/.claude/settings.json
pigeon uninstall claude   # removes exactly those
```

Install saves a copy of `settings.json` in `~/.local/state/pigeon/backups/`
first, and replaces it in one step, only after jq has parsed the new version. It
touches nothing else in the file, and a second install replaces Pigeon's hooks,
from this checkout or any other, rather than adding more. `CLAUDE_CONFIG_DIR`
names another settings directory. jq may reformat the file's whitespace.

Each hook runs `<checkout>/bin/pigeon hook claude`, synchronously, with a 5 s
timeout. Claude Code waits for a synchronous hook, so events reach tmux in
order, and each call takes about 20 ms (see the design doc).

| Event                                                          | State                                                               |
| -------------------------------------------------------------- | ------------------------------------------------------------------- |
| `SessionStart`, `SessionEnd`                                   | off                                                                 |
| `UserPromptSubmit`                                             | running                                                             |
| `PreToolUse` for `AskUserQuestion` or `ExitPlanMode`           | needs-input: `question: <header>`, `plan approval`                  |
| `PermissionRequest`                                            | needs-input: `<tool> permission`, as soon as the dialog opens       |
| `Notification`: `permission_prompt`                            | needs-input: a fallback, about 6 s later                            |
| `Notification`: `elicitation_dialog`, `elicitation_url_dialog` | needs-input: `MCP input`                                            |
| `Notification`: `idle_prompt`                                  | off, if the pane is still running or needs-input                    |
| `PostToolUse`, `PostToolUseFailure`                            | running: back to work after an answer                               |
| `Stop`                                                         | done, unless the agent waits on a Bash call moved to the background |
| `StopFailure`                                                  | done, with the error type (`rate_limit`)                            |

- A Bash call that reaches its timeout (2 minutes by default) is moved to the
  background, and the agent ends its turn while it runs; Claude Code wakes the
  agent when it ends. That `Stop` is not done: the tab keeps its running marker,
  until `idle_prompt` clears it about 60 s later, and no push goes out. A
  command the agent starts in the background itself (`run_in_background`) may be
  a server that never ends, so its `Stop` is done.
- Pressing Esc fires no event at all, even while a command you approved runs.
  The pane keeps its state until your next prompt, or until `idle_prompt` about
  60 s later. Denying a permission works the same way.
- After you approve a permission, the pane stays needs-input until the tool
  finishes, because Claude Code fires nothing in between.
- A `claude -p` that the agent runs is a child in the same pane, and changes
  nothing: an event counts only when the agent that fired it owns the pane's
  terminal.

## Pi

```sh
pigeon install pi     # adds integrations/pi/pigeon.ts to "extensions" in ~/.pi/agent/settings.json
pigeon uninstall pi   # removes it
```

As for Claude Code, install saves a copy first, and replaces the file in one
step once jq has parsed it. `PI_CODING_AGENT_DIR` names another agent directory.
The extension sits beside your others, such as hangman's.

| Pi event           | State                                                                   |
| ------------------ | ----------------------------------------------------------------------- |
| `session_start`    | off                                                                     |
| `agent_start`      | running                                                                 |
| `ui_prompt_start`  | needs-input: `<kind> dialog` (select, confirm, input, editor or custom) |
| `ui_prompt_end`    | running if Pi is busy, otherwise off                                    |
| `agent_settled`    | done, or off when you pressed Esc                                       |
| `session_shutdown` | off                                                                     |

- `agent_settled`, not `agent_end`: after `agent_end`, Pi can still retry,
  compact, or run queued messages.
- Pi has no permission prompts of its own, so it reaches needs-input only
  through an extension's dialog.
- The extension runs this checkout's `bin/pigeon` without a shell, one call at a
  time, so the calls keep their order. It does nothing outside tmux.
- A `pi -p` that Pi runs from its bash tool loads the extension too, and changes
  nothing: it has no terminal.

## OpenCode

```sh
pigeon install opencode     # links integrations/opencode as ~/.config/opencode/plugins/pigeon
pigeon uninstall opencode   # removes the link
```

No config file is edited. OpenCode loads plugins when its background service
starts, so after installing, run `opencode service restart`, or quit every
OpenCode. `XDG_CONFIG_HOME` moves the config directory.

| OpenCode event                   | State                                                      |
| -------------------------------- | ---------------------------------------------------------- |
| (the TUI starts, and quits)      | off                                                        |
| `session.execution.started`      | running                                                    |
| `permission.asked`               | needs-input: `<action> permission`, e.g. `edit permission` |
| `permission.replied`             | running; a rejected permission then ends the run (off)     |
| `form.created`                   | needs-input: `question: <title>`, for the question tool    |
| `form.replied`, `form.cancelled` | running                                                    |
| `session.execution.succeeded`    | done                                                       |
| `session.execution.failed`       | done, with the error's type                                |
| `session.execution.interrupted`  | off: Esc, or a rejected permission                         |

- It is a TUI plugin, because only that part runs in your pane. OpenCode runs
  plugins in one background service that every TUI on the machine shares, and
  that service keeps the `TMUX_PANE` of whichever pane started it.
- Every TUI hears every session's events, so each pane acts only on the session
  it shows, or on one whose run it started. A subagent's prompt waits on its
  parent's pane.
- It needs no npm package: OpenCode provides `@opencode/plugin/tui` to TUI
  plugins.

## hax

hax runs no hooks. A hax after 0.7.0 tells the terminal its state instead, as an
escape sequence in its own output, which tmux keeps from everything else. So
Pigeon reads it from the pane: `pigeon run hax` opens a tap on the pane's output
(`pipe-pane`), then runs hax in its own place. Make it the hax you type with an
alias in your shell's rc file:

```sh
alias hax='pigeon run hax'
```

`pigeon install hax` prints that line; there is no config to edit. `PIGEON_HAX`
names the hax binary, when it isn't the `hax` on PATH.

| hax reports | State                                                                                                          |
| ----------- | -------------------------------------------------------------------------------------------------------------- |
| `working`   | running                                                                                                        |
| `blocked`   | needs-input: `enter to continue`, its `max_turns` pause                                                        |
| `done`      | done                                                                                                           |
| `error`     | done, with the error `error`                                                                                   |
| `idle`      | off at startup, and after Esc or a pause. After a result it means you typed at the prompt, and the state stays |
| `clear`     | off: hax exited, or stopped on Ctrl-Z (on `fg` it reports again)                                               |

- **hax keeps its window name, its keys and its exit status.** The launcher
  replaces itself with hax, so tmux still names the window `hax`, and Ctrl-C and
  Ctrl-Z work as they would without Pigeon.
- **The tap closes when hax exits**, even when hax is killed and reports
  nothing: hax holds a pipe that a watcher reads, and the watcher closes the tap
  once hax is gone.
- **A pane takes one pipe.** A pane that already pipes its output elsewhere
  (your own `pipe-pane`, or tmux-logging) keeps that pipe, and hax runs
  untracked there; the log says so. A `pipe-pane` you run later replaces the
  tap, and the pane goes off.
- **The tap reads everything hax draws**: about 10 ms of bash for a turn that
  draws 10 KB.
- **No permission prompts.** hax has none, and no question tool, so needs-input
  comes only from `max_turns`. Commands you approve come through
  [hangman](#hangman), whose client runs in hax's bash tool as it does in the
  other harnesses'.
- **The reports carry no detail**: no error type, no reason for a pause.
- **A model can forge a report.** hax writes the model's text to the terminal as
  it is, escape sequences included, so an answer can carry a report; the next
  real one replaces it.
- `pigeon status` can't see an alias. It checks that the hax on PATH sends the
  reports, and names each pane that runs hax without a tap.

## maki

```sh
pigeon install maki     # links integrations/maki into ~/.local/share/maki/site/pack/pigeon/start/
pigeon uninstall maki   # removes the link
```

No config file is edited. The link makes Pigeon a maki package. maki loads it at
its next start, and one that is running loads it on `/reload`. It needs maki
0.8.2 or newer: an older maki skips the package and warns. `XDG_DATA_HOME` moves
maki's data directory.

maki gives a package placed there the permissions that its
[plugin.toml](integrations/maki/plugin.toml) asks for, with no prompt. Pigeon's
asks to run a program, to read the environment, and to read the session.

| maki event                                           | State                                                                            |
| ---------------------------------------------------- | -------------------------------------------------------------------------------- |
| (the package loads)                                  | off                                                                              |
| `TurnStart`                                          | running                                                                          |
| `SessionStatusChanged`: `needs_input`                | needs-input, in maki's words: `Permission requested: bash`, `Question requested` |
| `SessionStatusChanged`: `working`                    | running: back to work after an answer, `/compact`, or a background task          |
| `TurnEnd`                                            | done, with the limit it stopped on: `max_tokens`, `max_turns` or `max_budget`    |
| `TurnError`                                          | done, with the error `error`                                                     |
| `CompactionDone`, for `/compact`                     | done                                                                             |
| `SessionStatusChanged`: `idle`, and no turn finished | off: Esc                                                                         |
| `SessionEnd`: maki quits or reloads, or `/new`       | off                                                                              |

- **One maki can have several sessions open.** The pane shows the most urgent:
  needs-input, then running, then an error, then done.
- **Background work.** A subagent ends, and then wakes the agent, so the pane
  stays running until the agent has read the result, whatever you ask meanwhile.
  A call you moved to the background (Ctrl+B) mostly ends too, but it may also
  be a server. So the pane waits for it only until you say something more, in
  any of maki's sessions: the turn that answers you ends in done, even if that
  call still runs. A command the model itself started in the background may be a
  server that never ends, so even the turn that started it ends in done. If such
  a command or call does end, maki wakes the agent for one more turn, which ends
  in a done of its own.
- **Esc while a background task runs** fires no event, so the pane stays running
  until your next turn or `/compact` ends, in any session, or the task does. If
  you set maki's `agent.post_compaction_instructions`, a `/compact` in the
  session where you pressed Esc doesn't count.
- **`/compact` beside a command that holds back no done** shows no running
  marker while it runs. It ends in done all the same.
- **A hangman request that you stop in `/tasks`** lets its pane go to done, if
  its client is dead by the time Pigeon looks. On a busy machine it may not be,
  and the pane then stays as it was until your next turn.
- **A `/compact` that fails goes off**, as one you stop does: maki doesn't say
  which it was.
- **maki's bell can recolor the tab.** maki rings the terminal's bell when it
  waits on you, or finishes while you look elsewhere, unless your terminal shows
  its notifications (Ghostty, iTerm2, Kitty, Warp, WezTerm). tmux draws a window
  that rang in `window-status-bell-style`, `reverse` by default, which swaps
  Pigeon's colors. To keep them, set that style to `none`, or set
  `ui.notifications = "off"` in maki.
- A `maki -p` that maki's bash tool runs loads the package too, and changes
  nothing: it has no terminal. One you run yourself, or `maki --exit-on-done`,
  quits as it finishes, so its pane goes off, with no done and no push.
- A maki that a signal kills reports nothing, and its pane keeps its state until
  another maki starts in it, or `pigeon reset`. `maki --no-plugins` loads no
  package, so its pane shows nothing.
- The package passes on a state, what maki says it waits on, and why a turn
  stopped: never your prompt, the agent's output, or an error's message.

## hangman

[hangman](https://github.com/jvinet/hangman) runs an agent's commands for
protected environments on another machine, once you approve each one there.
While a request waits for you, the agent does nothing, and its harness only says
that a tool is running. hangman's client, which runs here in the agent's Bash
tool, says when its request starts and stops waiting: add its notify line to
`~/.config/hangman/client.toml`, beside `url`, naming this clone:

```toml
notify = ["/home/you/.tmux/plugins/pigeon/bin/pigeon", "hook", "hangman"]
```

The client then runs `pigeon hook hangman wait` once your request is pending,
and `pigeon hook hangman end` when you approve or deny it, when it is withdrawn
or expires, and when the client stops waiting. It needs a hangman client that
has the `notify` setting; `pigeon status` checks the line.

- **The tab turns magenta (needs-approval)** while the request waits, if no
  client views the window, until a client does. It beats done and running, and
  needs-input beats it.
- **A push**, while you are AFK: `claude needs approval`, with where the agent
  is and the request's code, as the operator's list shows it. Two requests sent
  together get one push.
- **It outlasts the tool call.** Claude Code moves a Bash call to the background
  at its timeout, 2 minutes by default, and the agent ends its turn, while the
  request still waits on you. The tab keeps its color, and the agent's `Stop` is
  no done until the request ends. A done needs the client gone, so a client
  killed before its end holds nothing.
- Only a client the pane's agent runs holds the pane. OpenCode runs bash in a
  service every TUI shares, whose `TMUX_PANE` may name another pane, so there
  the request is dropped.
- The hook gets the request's code and the client's pid, never the command, its
  description or your reason.

## kingpin

kingpin runs coding agents headless, one process per turn, to take an issue to
a reviewed pull request. Pigeon can't see its workers: each runs in a process
group of its own, so a claude or pi worker's events are dropped as a child
agent's, and a hax worker writes to kingpin, not to a pane. So kingpin says what
its run is doing itself, through the `notify` command in its
`~/.config/kingpin/config.yaml`, naming this clone:

```yaml
notify: ["/home/you/.tmux/plugins/pigeon/bin/pigeon", "hook", "kingpin"]
```

kingpin then runs `pigeon hook kingpin <event>` in the pane it runs in, once
for each change, and once more as it exits:

| Event | When | The pane |
|---|---|---|
| `running` | the loop starts or goes on, and each turn starts | running |
| `questions` | the lead's questions wait on you | needs-input, waiting on `2 questions` |
| `paused` | you stopped a turn | needs-input, waiting on `lead's turn stopped` |
| `stopped` | the loop stopped before the end: a limit, a failure, `/exit` | done, stopped on kingpin's reason |
| `ended` | the run ended | done; stopped on the reason, unless a review found the PR ready to merge |
| `exit` | kingpin exits | off, unless it shows kingpin's done and you haven't visited since |

- **The red outlasts kingpin.** kingpin's console exits as its run ends, so a
  done you haven't seen stays until you visit the window. A done you have seen,
  or a run that still worked or waited, goes off with kingpin.
- **A push**, while you are AFK: `kingpin needs input` (with `2 questions` or
  `lead's turn stopped`), `kingpin stopped: <reason>`, or `kingpin is done`.
- **A takeover is the session's own.** `/takeover` opens the lead's or the
  sidekick's session in its harness, on kingpin's terminal and in kingpin's
  process group, so a Claude Code or Pi session there reports its own states.
  When you leave it, kingpin says `running` again.
- Only the kingpin that runs in the pane, in the terminal's foreground group,
  changes it (`KINGPIN_PID`): a kingpin an agent runs in its Bash tool changes
  nothing.
- kingpin waits for the hook, for up to 5 s: about 10 ms for a repeated event,
  and 20 ms for a change.
- The hook gets the run's ID, how many questions wait, the stopped turn's role,
  and the first line of kingpin's own reason, which can quote a git, gh or
  harness error. Never a prompt or a worker's reply. `pigeon status` checks the
  line.
- A kingpin killed with SIGKILL sends no `exit`, and its pane keeps its state,
  as a Claude Code that crashes does: `pigeon reset` clears it.

## AFK Mode and pushes

While you are AFK, a needs-input, a needs-approval or a done also pushes a
notification to your phone through [ntfy](https://ntfy.sh). AFK holds when any
of these is true:

- **Manual AFK** is on: `<prefix> BSpace`, or `pigeon afk on`. It is one flag
  for the whole tmux server, and `#{E:@pigeon-fmt-afk}` shows it.
- `AFK_WHEN_DETACHED=on`, and no tmux client is attached.
- `AFK_IDLE_MINUTES` is N > 0, and no attached client has had input for N
  minutes. With no client attached, none has, so this holds too.

The two rules are off by default, and look at the whole tmux server.

Set it up in `~/.config/pigeon/config` (`PIGEON_CONFIG` overrides), from
[config.example](config.example), and `chmod 600` it:

```sh
NTFY_SERVER=https://ntfy.sh   # or your own server
NTFY_TOPIC=pigeon-...         # required to send; on ntfy.sh, make it hard to guess
NTFY_TOKEN=                   # optional: tk_... access token
NTFY_USER=                    # optional: basic auth instead of a token
NTFY_PASSWORD=
NTFY_STATES=needs-input,needs-approval,done
NTFY_DELAY=10                 # settle seconds; 0 sends at once
METHOD_NTFY=afk               # always | afk | off
AFK_WHEN_DETACHED=off
AFK_IDLE_MINUTES=0            # 0 = off
```

Subscribe to the topic in the ntfy app, then check the setup with
`pigeon notify-test`, which sends one push at once, whatever AFK says.

- **What a push says:** where the agent is and what it waits on, nothing more.
  Never the prompt, and never the agent's output.

  |          | needs-input                                 | needs-approval                           | done                      | done, on an error            |
  | -------- | ------------------------------------------- | ---------------------------------------- | ------------------------- | ---------------------------- |
  | Title    | `claude needs input`                        | `claude needs approval`                  | `claude is done`          | `claude stopped: rate_limit` |
  | Message  | `main:3 pigeon · pigeon/ · Bash permission` | `main:3 pigeon · pigeon/ · hangman K7QX` | `main:3 pigeon · pigeon/` | as for done                  |
  | Priority | 4 (high)                                    | 4 (high)                                 | 3 (default)               | 4 (high)                     |

  The message is session:window, the window's name as tmux shows it, the pane's
  directory, and what the agent waits on.

- **The settle delay.** A push waits `NTFY_DELAY` seconds, in a background
  process, and goes out only if the pane's state hasn't changed and AFK still
  holds. That drops quick flaps, and the false done a `Stop` gives when another
  `Stop` hook blocks it. A needs-approval push goes out only if the request
  still waits, and no newer request of the same pane came in meanwhile, whose
  push then goes instead.
- **Credentials.** curl reads the token or the password from a pipe, never from
  its command line, where `ps` would show it. Pigeon warns when group or others
  can read the config file. It parses the file and never sources it.
- A push that fails is logged to `~/.local/state/pigeon/pigeon.log`, with the
  server's answer. curl gets one attempt and 10 s.

## Commands

```
pigeon state <agent> <running|needs-input|done|off> [--wait TEXT] [--error TYPE] [--pid PID]
pigeon hook claude                         # Claude Code runs this with a payload on stdin
pigeon hook hangman <wait|end>             # hangman's client runs this; see hangman
pigeon hook kingpin <event>                # kingpin's notify runs this; see kingpin
pigeon hook hax PID                        # the tap on hax's pane; pigeon run hax starts it
pigeon run hax [ARGS]                      # hax, with a tap on its pane; alias hax to it
pigeon install <claude|pi|opencode|hax|maki|all>
pigeon uninstall <claude|pi|opencode|hax|maki|all>
pigeon afk [on|off|toggle|status]          # manual AFK; status also shows effective AFK and why
pigeon notify-test   # one push through the configured server, at once
pigeon panes [--client CLIENT | --popup CLIENT]  # the panes list; piped, the rows
pigeon status        # panes, AFK, the config, and whether tmux and each harness run this checkout
pigeon reset         # clears every pane's state and every window's attention, and turns manual AFK off
pigeon version       # the release, and the commit this checkout is at
```

`pigeon version` prints the release and, when Pigeon runs from a git clone, the
clone's commit: `pigeon 1.3.0 (db7dede)`. The commit ends in `-dirty` when a
tracked file has changed since.

`pigeon panes --popup CLIENT` opens the list in a popup on CLIENT, a name from
`tmux list-clients`; `<prefix> P` runs it for the client that pressed it.
`--client CLIENT` names the client that Enter moves. Without it, tmux picks the
one that views the pane the list runs in.

`pigeon state` is what a harness integration runs for the agent's pane, which
`TMUX_PANE` names. It writes nothing to stdout, always exits 0, and logs errors
to `~/.local/state/pigeon/pigeon.log` (`PIGEON_LOG` overrides; `PIGEON_DEBUG=1`
also logs each decision). A needs-input carries what it waits on (`--wait`), and
a done that stopped on an error carries the error (`--error`). `--pid` names the
agent's process: the event counts only when that process owns the pane's
terminal, so a child agent changes nothing. The Pi, OpenCode and maki plugins
pass it.

## What is and isn't tested

- `make test`: 281 tests, each on its own tmux server. They cover each
  transition, needs-input over done and done over running, attention only when
  no client views the window, clearing on a visit, a switch to another session
  and an attach, the running marker, a killed pane, loading `pigeon.tmux` again,
  the AFK key, and the event-mode rules (no stdout, exit 0, errors in the log).
  Four tests draw the status line in a real client and check its colors, and
  press `<prefix> BSpace` in that client.
- `pigeon version`, on copies of the checkout: the commit of a git clone,
  `-dirty` once a tracked file changes and not for an untracked one, and no
  commit for a copy that has no `.git` of its own, even inside another
  repository.
- The panes list: each test runs it on a real terminal, a pane of the test's
  server, or opens the popup in a real client. The rows, printed and drawn,
  including a wait with a newline set by hand; the first selection; j, k and the
  arrows, stopping at either end; Enter moving the client to a pane in another
  session, which clears its window's attention; `--client` moving the client it
  names rather than the one tmux would pick; q and Esc giving the terminal back
  (echo, canonical mode, the main screen and the cursor); a new row and a
  changed state shown at the next read, with the selection kept on its pane;
  scrolling, and a resize, which redraws and doesn't end the list; each state in
  its style, running's green included, and a style you set. With two clients
  attached, `<prefix> P` opens the popup on the one that pressed it, Enter moves
  that one, and `--popup` opens on the client it names even when another had the
  latest input. The popup fits its rows, and rows too wide and too many for the
  client still get a popup.
- Claude Code: each recorded payload maps as the table says, a replayed session
  takes the right states, a child agent (no terminal, another terminal, or a
  background job on the pane's own) changes nothing, and the hot path runs one
  tmux call and no `ps`. A Bash call moved to the background holds back its
  `Stop`, and one run in the background on purpose doesn't, on payloads recorded
  from both. Install and uninstall: one hook per event, a second install and a
  stale checkout replaced, the round trip equal under `jq -S`, backups, invalid
  JSON left alone, a symlink kept, the file's mode kept, and a checkout path
  with a space.
- hangman: a wait holds the pane and an end lets it go, the agent's state kept;
  two requests held apart, an end touching no other entry; a client the pane's
  agent doesn't run dropped, and one it runs from a process of its own found by
  the walk up; a dead client's entry dropped, and holding back no done; the tab
  magenta between needs-input and done, drawn in a real client; the push, one
  for requests sent together, none for a request decided within the delay;
  status and its check of hangman's notify line.
- hax: the tap, fed bytes through a FIFO: each report's state, the spinner's
  words, another OSC and a report with no state changing nothing, pairs in any
  order and a BEL ending a report, a state hax doesn't send passed over, a hax
  that doesn't own the pane's terminal changing nothing but off, the end of its
  input, and the pushes. The launcher, run from an interactive shell in a pane
  with a fake hax: hax in the launcher's own process, with its arguments and
  exit status; the reports through the pane's pipe; the tap closing when hax
  exits and when it is killed; Ctrl-C to hax's process group; a pane's own pipe
  left alone; an earlier hax's tap replaced, and that hax's exit leaving the new
  tap open; the pane's environment with a `#`, a `%` and a quote in a value; no
  tap without a terminal; the limit on a launcher that runs itself. Status and
  install.
- kingpin: each event's state and wait; a reason cleaned of control characters
  and cut to 100; `exit` keeping a done nobody has seen, letting a seen one go,
  turning a running or waiting pane off, and leaving another agent's pane
  alone; a kingpin that doesn't own the pane's terminal changing nothing; the
  hot path at one tmux call and no `ps`; the pushes; usage errors; status and
  its check of kingpin's notify line, quoted or not, top-level only.
- They pass on tmux 3.8 with bash 5.3 (Arch), and on tmux 3.5a with bash 3.2.57
  (`make test-bash32`, Alpine).
- Pushes, with a stub curl: each state's title, message, priority and tags; AFK,
  `METHOD_NTFY` and `NTFY_STATES` deciding; a change during the settle delay,
  AFK ending during it, or the pane closing sending nothing; the token and the
  password reaching curl through a pipe and never in argv; a failed push logged;
  the delivery outliving its hook's process group, and the hook's stdout
  reaching EOF while the delivery waits. The config parser: comments, quotes,
  CRLF, unknown keys and bad values, and that the file never runs. AFK: each
  rule, with a stub `date` for the idle one.
- `make mutate` breaks each of 326 rules once, and each turns its tests red.
- hangman, end to end (2026-11-26): a real Claude Code 2.1.332 session (Haiku)
  in a private tmux server ran `hangman run`, from a hangman build with the
  `notify` setting, against a fake broker, with a 5 s Bash timeout and pushes
  going to a local capture server. The tab turned magenta when the request went
  pending, and the push `claude needs approval` (`hangman E2EX`) came 3 s later.
  At 5 s Claude Code moved the call to the background and the agent ended its
  turn: no done, no push, still magenta. Approving released the hold within 120
  ms, Claude Code woke the agent, and the pane went done, with one done push.
- kingpin, end to end (2026-12-08): a kingpin build with the `notify` setting,
  with the fake claude and gh of its own test suite, run from an interactive
  bash in a private tmux server with no client attached. A run to ready in the
  console went running, then done, and its `exit` kept the done. The same run
  in the full-screen view went done while the view stayed up; once the
  window's attention was cleared, as a visit clears it, `q` turned the pane off.
  Ctrl-C on the lead's turn went needs-input (`lead's turn stopped`), and Enter
  went running again. During a `/takeover`, `pigeon state claude` with the
  session's pid counted, as the session owned the terminal, and after it
  kingpin's `running` came back. A kingpin built without the takeover's reset
  went from off straight to done, and one whose view sent no `exit` kept the
  done: both checks went red.
- hax, end to end (2026-11-28): hax master (059d3ab), built from source, with
  its mock provider, started with `pigeon run hax` from an interactive bash in a
  private tmux server. The tap named hax's own pid, which led the terminal's
  foreground group, and the window still read `hax`. A turn went running, then
  done, and typing at the prompt kept done. Ctrl-Z cleared the pane while the
  pipe stayed open; after `fg`, a second turn went running, then done. Ctrl-D
  cleared the pane and closed the tap, and no process of Pigeon's was left.
  `pigeon hook hangman wait`, run from hax's bash tool as hangman's client runs
  it, held the pane (2026-11-27).
- A real Claude Code 2.1.332 session (Haiku), in tmux 3.8, with a client viewing
  another window: the tab turned yellow on `AskUserQuestion`, cleared on a
  visit, and turned red on `Stop`. A `claude -p` the agent ran, with Pigeon's
  hooks, fired four events into the same pane, and none changed it.
- A real Claude Code session with AFK on and pushes going to a local capture
  server: Claude was back at its prompt 0.3 s after `Stop`, and the push arrived
  14.9 s after it, with a 15 s settle delay.
- ntfy.sh itself: `pigeon notify-test` and a needs-input delivery, sent to a
  throwaway topic, came back from ntfy.sh's poll API with their titles,
  messages, priorities and tags.
- A phone, through ntfy.sh, with the real config (2026-11-25): with AFK on, a
  needs-input in a private server's pane went out after the 10 s settle delay,
  and the phone showed it; with AFK off, the same transition sent nothing, and
  the phone showed nothing.
- Pi (`make test-pi`): 8 unit tests of the extension against a fake Pi API,
  including that a call still running holds the next one back, and 5 cases in a
  real Pi 1.6.0 in RPC mode with a faux model and a stub `pigeon`: a run, a
  dialog in a run, a dialog while idle, Esc, and outside tmux.
- A real Pi 1.6.0 TUI in a tmux pane, with a faux model and pushes going to a
  local capture server: the tab turned yellow at an extension's dialog while a
  client viewed another window, and red at the end of the run. A `pi -p` the
  agent ran from its bash tool, with the extension, fired four events into the
  pane: three were dropped, and its `running` repeated the pane's state. The
  done push arrived 5 s after `agent_settled`, its settle delay. `/quit` cleared
  the pane.
- OpenCode (`make test-opencode`): 12 unit tests of the plugin against a fake
  TUI plugin context, with the payloads OpenCode 2.0.18 sent: its own session
  versus another TUI's, a run that keeps its pane after you look away,
  permissions, questions, a subagent's prompt, a failure, Esc, call order,
  quitting, outside tmux, and finding `bin/pigeon` through the symlinked plugin
  directory.
- A real OpenCode 2.0.18 TUI in a tmux pane (`--standalone`, a free model), with
  the plugin installed into a private config and pushes going to a local capture
  server: an edit permission turned the tab yellow and a question waited on
  `question: Color`; a finished run turned it red; Esc turned it off; quitting
  cleared it. A second TUI on the same server colored only its own pane. A
  needs-input answered within the settle delay sent no push.
- maki (`make test-maki`): 56 unit tests of the package in plain Lua, against a
  fake maki that fires events in the order the real one does: each way a turn
  ends, prompts, several sessions, `/compact`, background calls, stopping them,
  servers and batches of them in each shape that maki takes, call order, a call
  that hangs or fails, quitting, outside tmux, and that no call carries the
  prompt or the server's words. Then 33 cases in a real maki 0.8.2, in panes of
  a private tmux server, with a stub model and this checkout's `bin/pigeon`,
  each comparing every change of the pane's state: a turn, a prompt on the
  command line, a permission prompt, Esc and a refused request, a server alone,
  in a batch and in six more shapes, a call moved to the background with
  Ctrl+B, turns beside a moved server in the same session and in another, a
  message typed while a turn runs, an image sent with no text, also after a
  `/compact`, a turn beside a subagent and beside one or two moved there with
  Ctrl+B, Esc beside a server and then a turn in the same session or in another,
  a rewind or `/compact`, a moved call and a hangman request's task stopped in
  `/tasks`, `/compact`, alone and beside a server, two sessions, a `maki -p` the
  agent runs, and `/reload`, with Pigeon installed and uninstalled. Run 100
  times, 20 at once, every case passed.
- maki by hand (2026-12-22), the same way: a question; a plan, from `Plan ready`
  to its approval; Ctrl+C while running, done and at a prompt; `/exit`; a
  package installed into a running maki, which `/reload` loaded. A maki killed
  by a signal kept its state until the next one started in the pane. Pushes to a
  local capture server came as `maki needs input`
  (`Permission requested: bash`), `maki is done` and `maki stopped: max_tokens`.
  `pigeon hook hangman wait`, run from maki's bash tool, held the pane until its
  `end`.
- A real setup, after it moved off tmux-agent-indicator on 2026-11-25. Its new
  `~/.tmux.conf`, loaded into a private server (without TPM) with a client
  attached, drew an unviewed tab yellow, then with `…`, then red, and
  `<prefix> BSpace` showed and hid `AFK`. Pi, started with the real
  `settings.json`, and OpenCode, with the real plugins directory
  (`--standalone`), each cleared its pane at startup through Pigeon. Claude Code
  2.1.332 sessions that were already running took the new hooks at their next
  event, with no restart.
- TPM (at e261deb), in a private server with a private HOME: a `@plugin` line
  naming a local clone made TPM's install clone it, and at the next start TPM
  ran `pigeon.tmux` from the clone, which set the formats, the AFK key and the
  visit hooks. `pigeon status` run from the clone said tmux had loaded this
  checkout, and run from the working copy, that it had loaded another.
- The same setup's move to TPM, on 2026-11-26: TPM cloned a working copy's
  `main`, `pigeon install all` ran from the clone, and `pigeon` was linked onto
  PATH. Its `~/.tmux.conf`, loaded whole into a private server with TPM and a
  client attached, drew the same tab states from the clone. Pi and OpenCode,
  started with their real settings, cleared their panes through it. A Claude
  Code session that was already running read the clone's `bin/pigeon` at its
  next event, and left the working copy's unread (both files' access times).
- Not yet: macOS. The code keeps to bash 3.2 and to flags that BSD and GNU tools
  share, but no test has run on a Mac. Nor OpenCode's shared background service
  loading the plugin (every check used `--standalone`). Nor a released hax:
  0.7.0 sends no reports, and every check used master. Nor maki with a real
  model: every check used a stub.

## Development

Pigeon needs bash 3.2 or newer, jq, curl and tmux. The tests need bats and
shellcheck:

```sh
pacman -S bats shellcheck            # Arch
brew install bats-core shellcheck    # macOS
pre-commit install                   # gitleaks, shellcheck and the whitespace hooks on every commit
make check                           # lint, then test
make test-bash32                     # the suites under bash 3.2 (needs docker)
make test-pi                         # the Pi extension (needs node and pi)
make test-opencode                   # the OpenCode plugin (needs node)
make test-maki                       # the maki package (needs lua, node and maki)
make mutate                          # break each rule once; its tests must go red
```

[docs/design/pigeon.md](docs/design/pigeon.md) is the design.
