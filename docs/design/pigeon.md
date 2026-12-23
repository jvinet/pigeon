# Design: Pigeon

**Status:** v1: tmux, Claude Code, AFK Mode and ntfy, Pi, OpenCode, hangman and
the panes list, and hax (2026-11-28); kingpin (2026-12-08); maki (2026-12-22).
In use on Linux since 2026-11-25. macOS is untested: that needs the suites to
pass on a Mac, with Homebrew's tmux and jq and the system bash 3.2, and the
50 ms budget (V7) to hold there. **Code:**
`bin/pigeon`, `lib/`, `pigeon.tmux`, `integrations/`, `config.example`, `tests/`

## Purpose

An AI agent running in a tmux pane moves between three states: running,
needs-input and done. Pigeon shows each change where you will see it. The
window's tab turns yellow for needs-input and red for done until you visit the
window, and shows a small marker while the agent runs. A command the agent sent
through hangman, which waits for your approval on another machine, turns it
magenta (needs-approval). While you are away from the keyboard (AFK Mode),
Pigeon also pushes a notification to your phone through [ntfy](https://ntfy.sh).

An agent signals a change, and Pigeon decides which methods to use. Tab coloring
is always on. Every other method is a module with a condition (`always`, `afk`
or `off`), so a new method needs no change to the core.

## States

| State            | Meaning                                                                       | Tab                                |
| ---------------- | ----------------------------------------------------------------------------- | ---------------------------------- |
| `running`        | The agent is working                                                          | Running marker                     |
| `needs-input`    | It waits on a decision: a permission, a question, a plan approval or a dialog | Yellow until the window is viewed  |
| `done`           | It finished, or stopped on an error, and awaits the next prompt               | Red until the window is viewed     |
| `off`            | Nothing to show: a session started or ended, or a run was interrupted         | Unchanged                          |
| `needs-approval` | A command it sent through hangman waits for the operator's decision           | Magenta until the window is viewed |

needs-approval is not a value of `@pigeon-state`. It is the pane's hold,
`@pigeon-hold`, which hangman's client sets and clears (see _hangman_), so the
agent's own state stays underneath it.

## Where state lives

All state lives in tmux user options. That needs no files, and a pane's state
disappears with the pane.

| Option             | Scope  | Holds                                                                                                                                      |
| ------------------ | ------ | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `@pigeon-state`    | pane   | `running`, `needs-input` or `done`; unset means `off`                                                                                      |
| `@pigeon-agent`    | pane   | `claude`, `pi`, `opencode`, `hax`, `maki`, `kingpin`                                                                                       |
| `@pigeon-wait`     | pane   | What a needs-input waits on (`Bash permission`), or the error a done stopped on (`rate_limit`)                                             |
| `@pigeon-seq`      | pane   | A counter bumped on every transition; a delayed push sends only if it is unchanged                                                         |
| `@pigeon-attn`     | window | 1 once a needs-input, needs-approval or done arrived while no client was viewing the window; unset on a visit                              |
| `@pigeon-bg`       | pane   | Claude Code's ids for the Bash calls it moved to the background at their timeout, which the agent waits on (V8)                            |
| `@pigeon-hold`     | pane   | The hangman requests that wait on the operator, one ` PID-CODE` entry per client                                                           |
| `@pigeon-hold-seq` | pane   | A counter bumped on each request held; a delayed needs-approval push sends only if it is unchanged                                         |
| `@pigeon-tap`      | pane   | The pid of the hax whose output the pane's pipe feeds to the tap (see _hax_). `pigeon reset` leaves it: it names a pipe that is still open |
| `@pigeon-afk`      | global | 1 while manual AFK is on                                                                                                                   |
| `@pigeon-root`     | global | The checkout whose `pigeon.tmux` tmux loaded; `pigeon status` compares it                                                                  |

## `pigeon state`

`pigeon state <agent> <state> [--wait TEXT] [--error TYPE]` moves the pane that
`TMUX_PANE` names. It is what every harness integration runs, so it is in event
mode: nothing on stdout, errors in the log, exit status 0 whatever happens. A
usage error is logged too, and shown only when stderr is a terminal.

1. With `TMUX` or `TMUX_PANE` unset, it exits at once.
2. One `display-message` reads the pane's id, window and current state, agent
   and wait. A pane that doesn't exist exits here: the reply must name the pane,
   because `display-message` succeeds for a missing one.
3. The same state, agent and wait as the pane already has is not a transition
   and writes nothing. `PostToolUse` repeats `running` after every tool call, so
   this is the hot path: one tmux call, which a test counts.
4. Otherwise one tmux command list writes the pane's options, bumps
   `@pigeon-seq` with `#{e|+:...}` inside tmux (so two events can't both read
   the old value), and, for needs-input and done, sets the window's
   `@pigeon-attn` through `if-shell -F '#{==:#{window_active_clients},0}'`,
   which tmux evaluates against the pane's window.

Setting an option redraws every client's status line at once (V4), so no
`refresh-client` follows.

The wait is free text: `pigeon_clean_text` turns control characters into spaces
and keeps 100 characters, and `pigeon_tmux_value` escapes a trailing `;`.

`pigeon_transition` takes three more inputs, which the harness hooks use:

- **FROM**, the states the pane must be in now. Claude's `idle_prompt` clears
  only a stale running or needs-input.
- **KEEP**: when the pane is already in the new state, keep its wait. Claude's
  `permission_prompt` fallback names no tool.
- **PID**, the agent's process. The event counts only if that process has the
  pane's terminal as its controlling terminal and is in the terminal's
  foreground process group (`pigeon_owns_terminal`, one `ps`). It is checked
  after the no-op test, so the hot path never pays for it. See V2.

## Claude Code

`pigeon hook claude` reads the payload with one jq call, straight from stdin (no
here-string, which bash 3.2 writes to a temporary file). The jq program reads
the event, the tool name, the notification type, the error type, the first
question's header and background task ids, and nothing else: not the prompt, not
`last_assistant_message`.

| Hook event                          | Matcher                                      | State                                                                      |
| ----------------------------------- | -------------------------------------------- | -------------------------------------------------------------------------- |
| `SessionStart`, `SessionEnd`        |                                              | off                                                                        |
| `UserPromptSubmit`                  |                                              | running                                                                    |
| `PreToolUse`                        | `AskUserQuestion\|ExitPlanMode`              | needs-input: `question: <header>`, `plan approval`                         |
| `PermissionRequest`                 |                                              | needs-input: `<tool> permission`, or the dialog's wait for those two tools |
| `Notification`                      | `permission_prompt`                          | needs-input, keeping a wait already set; otherwise `permission`            |
| `Notification`                      | `elicitation_dialog\|elicitation_url_dialog` | needs-input: `MCP input`                                                   |
| `Notification`                      | `idle_prompt`                                | off, from running or needs-input only                                      |
| `PostToolUse`, `PostToolUseFailure` |                                              | running; a Bash call moved to the background is recorded in `@pigeon-bg`   |
| `Stop`                              |                                              | done, unless a task it lists as running is recorded in `@pigeon-bg`        |
| `StopFailure`                       |                                              | done, the wait being the payload's `error` (`rate_limit`, …)               |

The agent's pid is `CLAUDE_PID`, which Claude Code exports to its hooks.

Measured with Claude Code 2.1.332 (V1), and built in:

- `AskUserQuestion` and `ExitPlanMode` fire `PermissionRequest` too, right after
  `PreToolUse`. So the wait comes from the tool, not the event, and the second
  event is no transition.
- Esc fires no event: not when a command you approved is running, and not when a
  permission dialog is open. The last event stays `PermissionRequest`, so
  `idle_prompt` clears needs-input as well as running. It never clears done:
  `idle_prompt` comes 60 s after every `Stop`, and would take an unvisited red
  tab with it.
- `permission_prompt`'s message is only "Claude needs your permission", with no
  tool name.
- `PostToolUseFailure` carries the command's error in `error`; it is not the
  `StopFailure` error, and is not read.

**A Bash call moved to the background is not done** (V8). A Bash call that
reaches its timeout keeps running in the background, the agent ends its turn,
and Claude Code wakes it when the call ends. The first `Stop` used to turn the
tab red and send a done push, while the agent still had work coming. Now:

- `PostToolUse` with `tool_response.timedOutAfterMs` appends
  `tool_response.backgroundTaskId` to `@pigeon-bg`: one more tmux call, only for
  a move, so the hot path is unchanged.
- A `Stop` whose `background_tasks` lists a recorded task as `running` is no
  transition. The tab keeps its running marker until `idle_prompt` clears it, as
  it does for any idle prompt, and no push goes out. The `Stop` after the agent
  wakes is done.
- That `Stop` also drops the recorded tasks it doesn't list as running, so
  `@pigeon-bg` stays short. A `Stop` that lists no running task reads nothing,
  so it pays no extra call; an ended task's id may wait there until a later
  `Stop` drops it, and it matches nothing meanwhile.
- A call the agent itself ran with `run_in_background` has a `backgroundTaskId`
  but no `timedOutAfterMs`, and its `Stop` is done: it may be a server that
  never ends, and the agent's turn really is over.

After you approve a permission, the pane stays needs-input until the tool
finishes: Claude Code fires nothing in between. A long tool run under manual AFK
can therefore end in a needs-input push that you already answered.

## Pi

`integrations/pi/pigeon.ts` is a Pi extension, listed in `extensions` in
`~/.pi/agent/settings.json` beside the others. Measured against Pi 1.6.0's own
types and docs:

| Pi event           | State                                                                             |
| ------------------ | --------------------------------------------------------------------------------- |
| `session_start`    | off                                                                               |
| `agent_start`      | running                                                                           |
| `ui_prompt_start`  | needs-input: `<kind> dialog`, kind being select, confirm, input, editor or custom |
| `ui_prompt_end`    | running if Pi is busy (`!ctx.isIdle()`, read when the event fires), otherwise off |
| `agent_settled`    | done, or off when `aborted` (Esc)                                                 |
| `session_shutdown` | off, awaited so Pi doesn't exit first                                             |

- `agent_settled` is final: after `agent_end`, Pi can still retry, compact, or
  run queued messages. Pi's docs name it as the event for status integrations.
- Pi awaits no `ui_prompt` handler, so the extension keeps its own order: each
  call waits for the one before (a promise chain), and a failed call is dropped
  without stopping the chain.
- The calls go through `pi.exec`, which spawns with `shell: false` in Pi's own
  process group. `--pid` is Pi's pid (`process.pid`; the `pi` launcher `exec`s
  Node, so it is the process in the pane).
- Pi's bash tool spawns with `detached: true`, a new session, so a `pi -p` it
  runs has no terminal: the same check that drops a `claude -p` drops it (V2).
- With no `TMUX` or `TMUX_PANE`, the extension registers nothing.
- It runs `bin/pigeon` from its own checkout (`import.meta.url`), and
  `PIGEON_BIN` names another, for tests.

`pigeon install pi` treats an `extensions` entry as Pigeon's when it is a path
to `integrations/pi/pigeon.ts`, from any checkout. Install removes every such
entry and appends this checkout's. Uninstall removes it, and the list too if
that leaves it empty.

## OpenCode

OpenCode 2 runs plugins in a background service, and Pigeon's is a TUI plugin
instead: `integrations/opencode/`, linked as `plugins/pigeon` in OpenCode's
config directory. Measured on OpenCode 2.0.18 (V3):

- **The service is shared, and keeps one pane.** Its embedded docs say every
  interface connects to one background service, "which owns sessions,
  configuration, plugins, permissions, and tool execution", and OpenCode starts
  it on demand. A running service (`opencode serve --service`) had the `TMUX`
  and `TMUX_PANE` of the process that started it. So a server plugin can't know
  its pane, while a TUI plugin runs in the TUI process, whose parent is the
  pane's shell and whose `TMUX_PANE` is the pane.
- **Loading.** "The TUI loads the TUI parts of the plugins its server loads." A
  plugin directory names its parts by file (`server` or `index`, `tui`), and a
  symlinked directory in the global `plugins/` loads. A server part that imports
  `@opencode/plugin` fails ("Cannot find package") without an npm install, while
  the TUI provides `@opencode/plugin/tui` itself. So the plugin is TUI-only, and
  needs no package: `tui.ts`, and `pigeon.ts` with the logic.
- **Every TUI hears every session.** With two TUIs on one server, a run in one
  sent `session.created`, `session.execution.started` and `.succeeded` to both.
  `ui.router.current()` says what each shows: `{type: "session", sessionID}` in
  one, `{type: "home"}` in the other. A pane acts on an event when its session's
  root (`data.session.root()`) is shown, or is one whose run started while
  shown, so a run keeps its pane when you look away, and a subagent's prompt
  waits on its parent's pane. A subagent's own run starts and ends nothing.
- **The events.** The names the spec found in the binary (`session.status`,
  `session.idle`, `session.error`, `permission.rejected`) never fired. These
  did, through `data.listen`, each as `{name, details: {type, data}}`:

| Event                            | data                                                                                    | State                                                       |
| -------------------------------- | --------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| `session.execution.started`      | `sessionID`                                                                             | running                                                     |
| `permission.asked`               | `sessionID`, `action` (`edit`), `resources`, `metadata` (the patch)                     | needs-input: `<action> permission`                          |
| `permission.replied`             | `sessionID`, `reply`: `once`, `always` or `reject`                                      | running; a reject is followed by `interrupted` (`shutdown`) |
| `form.created`                   | `form.sessionID`, `form.metadata.kind` (`question`), `form.fields[].title` (the header) | needs-input: `question: <title>`                            |
| `form.replied`, `form.cancelled` | `sessionID`                                                                             | running                                                     |
| `session.execution.succeeded`    | `sessionID`                                                                             | done                                                        |
| `session.execution.failed`       | `sessionID`, `error`: `Session.StructuredError` `{type, message, status?}`              | done, with `error.type`                                     |
| `session.execution.interrupted`  | `sessionID`, `reason`: `user`, `shutdown`, `superseded` or `inactivity`                 | off                                                         |

The plugin reads `action`, the first field's title and `error.type`, never a
patch, a resource or a message. Its calls go through `node:child_process` with
no shell, one at a time, and `--pid` is the TUI's pid. Quitting runs the
plugin's cleanup, which clears the pane with a synchronous call before OpenCode
exits.

## hax

[hax](https://github.com/OleksandrChekhovskyi/hax) runs no hooks and loads no
plugins, by design. A hax after 0.7.0 reports its state to the terminal instead
(V11): an OSC 7501 escape sequence, written to stdout among the bytes that draw
its interface, which a terminal acts on and never draws.

```
ESC ] 7501 ; state=working:app=hax ESC \
```

tmux doesn't know OSC 7501 and keeps it to itself (V12): no format, hook or
outer terminal sees it. But `pipe-pane -O` hands a command the pane's output
raw, as hax draws it (V13). So `pigeon run hax` opens a pipe on the pane, then
execs hax, and `pigeon hook hax`, the tap, reads hax's output from the pipe:

| Report    | State                                                                                                                                                                                        |
| --------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `working` | running                                                                                                                                                                                      |
| `blocked` | needs-input: `enter to continue`. hax sends it only for its `max_turns` pause                                                                                                                |
| `done`    | done                                                                                                                                                                                         |
| `error`   | done, with the error `error`: the report carries no type                                                                                                                                     |
| `idle`    | off at startup, and when the report before it was `working` (Esc, a pause, a cancelled compaction). After `done`, `blocked` or `error` it means you typed at the prompt, and the state stays |
| `clear`   | off: hax exits, or stops on Ctrl-Z. On `fg` it sends its state again                                                                                                                         |

**The tap.** It splits its input on ESC, so a report is one record however tmux
splits the output it hands on, and acts only on a record that starts `]7501;`.
hax's spinner draws the word `working...` as text, so a word means nothing. The
pairs are `key=value`, separated by `:`, in any order, and a BEL ends a report
as well as ST. A state the tap doesn't know changes nothing, and is no report
before an idle. Running, needs-input and done pass hax's pid, so they count only
while hax owns the pane's terminal; off never does, because hax has handed the
terminal back by the time the tap reads the clear of a Ctrl-Z or of its exit.
When its input ends, the tap sets the pane off, unless a newer hax's tap has
taken the pane (its `@pigeon-tap` names another pid). In bash 5.3 it took 1.1 s
for 1 MB of hax's output; a turn that drew 10 KB cost about 10 ms, spread over
the turn.

**The launcher.** `pigeon run hax ARGS`, which an alias makes the hax you type:

1. It reads the pane's `#{pane_pipe}` and `@pigeon-tap`. A pane takes one pipe
   at a time, so a pane that already pipes its output to anything but a tap
   keeps that pipe, hax runs there untracked, and the log says so. A tap left by
   an earlier hax in the pane (stopped with Ctrl-Z, or one whose lifeline
   outlived it) is replaced: the hax that runs now is the one to follow.
2. It starts the lifeline: `exec 7> >(watcher)`. The watcher, in a process
   substitution, reads the pipe until hax, its only writer, has exited (V15). It
   shares hax's process group, so the terminal's job-control signals reach it.
   bash already ignores SIGINT and SIGQUIT there, as in any asynchronous command
   without job control. SIGTSTP the watcher ignores itself, and must: without
   that, Ctrl-Z stopped it with hax, and once that stopped hax was killed, the
   watcher's orphaned group got SIGHUP, and it died with the tap still open
   (measured, 2026-11-28).
3. It opens the tap, and sets `@pigeon-tap` to its own pid, in one tmux call.
   tmux runs a pipe-pane command with the environment its server started with
   (V14), so the command carries `TMUX`, `TMUX_PANE`, `PATH`, `HOME`, the
   locale, the XDG directories and Pigeon's own variables from the pane, each
   single-quoted for sh. tmux runs the command through strftime, then expands it
   as a format (V17), so every `%` and every `#` is doubled.
4. It execs hax. hax keeps the launcher's pid, which the tap already has, and
   leads the job, so tmux names the window after it, and Ctrl-C and Ctrl-Z work
   as they would without Pigeon. Its exit status is the command's.

When hax exits, the watcher closes the pipe if `@pigeon-tap` still names this
hax, and unsets it, in one `if-shell -F`, so the exit of a hax whose tap another
replaced leaves the newer tap open. Outside tmux, or with no terminal on stdin
and stdout (`hax -p` in a script), the launcher only execs hax.

`PIGEON_HAX` names the hax binary when it isn't the `hax` on PATH. A `hax` on
PATH that is itself a wrapper running `pigeon run hax` would exec forever, so
each launcher exports `PIGEON_RUN_DEPTH`, one more than it got, and refuses to
run past 8. Only an interactive shell expands the alias, so the `hax -p`
subagents that hax starts from its bash tool start hax itself.

**What it doesn't see.** hax has no permission prompts and no question tool, so
needs-input comes only from `max_turns`, which is unlimited by default.
Approvals come from hangman: its client runs in hax's bash tool, which keeps
`TMUX_PANE` and starts each command with `setsid` under hax (V16). And hax
writes the model's text to the terminal as it is (hax 059d3ab), escape sequences
included, so a model can forge a report; the next real one replaces it.

`pigeon install hax` edits nothing: it prints the alias. `pigeon status` can't
see an alias, so it checks that the hax on PATH carries the report (`grep -a`
for `]7501;state=` in the binary), and names each pane whose
`pane_current_command` is `hax` with no `@pigeon-tap`, which fails the check.

## maki

[maki](https://github.com/tontinton/maki) runs packages written in Lua, in the
process of its TUI, and fires events to them. Pigeon's is `integrations/maki/`:
`plugin.toml` says what it may do, and `plugin/pigeon.lua` is the code. Measured
on maki 0.8.2 (V21 to V26), the release that `plugin.toml` asks for:

| maki event             | data                                         | What the package notes                                                       |
| ---------------------- | -------------------------------------------- | ---------------------------------------------------------------------------- |
| `TurnStart`            | `text`, empty for an image or a task result  | A turn runs, and whether you started it with a text                          |
| `TurnEnd`              | `reason`                                     | It ended: `finished`, or on `max_tokens`, `max_turns` or `max_budget`        |
| `TurnError`            | (`message` holds the server's reply; unread) | It ended on `error`                                                          |
| `SessionStatusChanged` | `status`, and `attention` for `needs_input`  | maki counts the session as working, waiting on you, or idle                  |
| `CompactionDone`       | `session_id`                                 | A `/compact` finished, unless a turn runs                                    |
| `ToolDone`             | `tool`, `tool_id`, `input`                   | Which commands the model itself sent to the background                       |
| `TaskStatusChanged`    | `id`, `status`, `plugin`                     | Which background tasks run, and which are subagents                          |
| `SessionEnd`           | `reason`                                     | `shutdown`, `completed`, `reload`: the package ends. Others: forget it       |

After each event the package works out the pane's state from all of maki's
sessions, and runs `pigeon state maki` when that changed, or after you stopped a
task (below):

1. **needs-input**, if a session waits on you. `--wait` is maki's `attention`:
   `Permission requested: bash`, `Question requested`, `Plan ready`.
2. **running**, if a session has a turn running, or if maki counts it as
   working, and not only because of a server.
3. **done**, if a turn finished. One that stopped on an error or a limit wins.
4. **off** otherwise. So Esc, which ends a turn with only an `idle`, is off, as
   it is for Pi and OpenCode.

maki ranks the states of its own report to the terminal in the same order. When
the pane goes to running or needs-input, how earlier turns ended is forgotten:
an Esc must not bring back a done that you have already seen.

- **Background tasks.** maki counts a session as working for as long as a
  background task runs, with or without a turn. A call moved there with Ctrl+B
  and a subagent mostly end, and then wake the agent, so that is right for them.
  A command the model started with `background = true` may be a server, and would
  hold back every done, so the package knows those by the input of their
  `ToolDone` and doesn't count them. The rule is Claude Code's (V8). maki lists
  a batch as one task and each call still running in it as another, `ID/N`, so
  the package reads the calls of a batch too. (A subagent in a batch has an id
  of its own, `session-…`.)
- **A call you moved may be a server too**, and nothing tells it from a build.
  So the pane waits for it only until you say something more, in any session:
  from then on it holds back no done, as a command the model started doesn't.
  Claude Code needs no such rule, because `idle_prompt` clears its marker. A
  subagent always ends, so the pane waits for it whatever you say. maki reports
  one that starts in the background with `plugin` `task`. One that runs in the
  turn is a task with no `plugin`, and if you move it to the background, maki
  doesn't report it again until it ends. Every other task has a `plugin`.
- **What you say has no event of its own.** `TurnStart` has the text of a turn
  you start, so the calls that run then are let go at once. But maki answers a
  message you type while a turn runs in the same turn, with no new `TurnStart`,
  and a turn you start with only an image has no text, like one that a task's
  result woke. So at each turn's end, if the pane still waits for a call you
  moved, the package looks in the session's history (V26) for your last message,
  and lets go of each call whose receipt is no newer. A message is yours if it
  has the role `user` and is no tool's result, no observation (a task's result),
  nothing that maki hides (a nudge), and not the question that a compaction's
  summary answers. A compaction takes your messages and the receipts out of the
  history, but maki keeps each history that it replaces, so the package looks on
  there.
- **Esc beside a background task** sends no event at all, and to the package that
  turn would run on, and hide the end of every turn in maki's other sessions.
  But maki ends the history with a marker of its own, so whenever the package
  works out the state, it reads the last message of each session that has both a
  turn and a task. `TurnStart` comes before your message lands, so a turn that
  follows an Esc starts with the old marker still last: only a marker newer than
  the turn's start counts. A rewind or a compaction replaces the history that
  ended in the marker, so the package also reads the end of each one replaced
  since the turn started.
- **`/compact` after such an Esc** is the turn's end as well. It leaves the
  history ending in its summary, while maki follows the summary of a compaction
  inside a turn with a nudge to go on. So the package knows a `/compact` as its
  `CompactionDone` comes, when maki may not have saved the replaced history yet.
  With `agent.post_compaction_instructions` set, those come last in both cases,
  and the Esc shows only at the next event, by the replaced history.
- **How a model writes the call.** `ToolDone` has the input as the model wrote
  it, before maki converts it. maki takes `"true"` for `true`, and in a batch a
  string of JSON for the list or for a call, one call with no list, parameters
  in a table, beside the tool, or some in each, and `functions.bash` for `bash`,
  so the package does as well. maki also mends broken JSON, and the package
  doesn't: a server that it misses that way is one more call you moved, and
  holds back a done until you start a turn.
- **A task you stop** in `/tasks` wakes no turn, and `idle` comes only when no
  other task runs, so the package works the state out on its `cancelled`. It
  sends the state even if it sent it before: Pigeon drops a done while the pane
  holds a hangman request, and the task may have been that request's client.
  maki reports the stop as it kills the client, with nothing after it, so a
  Pigeon that looks before the client is dead drops the done once more, and the
  pane waits for the next turn. That was 1 of 100 stops with 20 makis at once.
- **`/compact` beside a server** changes no status, so `CompactionDone` is the
  only event. Pigeon takes a done after a done for the same one, so the package
  sends a running first, whenever the pane shows no work.
- **The order of the events** (V22). maki fires a turn's events as it takes them
  off its queue. Then, once per frame, it compares each session's status with
  the last one it reported, and after that the tasks. So a turn that fits in one
  frame shows no `working` at all, which is why `TurnStart` counts by itself;
  and after `TurnEnd` a `working` can come from a server that maki hasn't
  reported as a task yet, which is why the server counts from its `ToolDone`. A
  subagent, or a call you moved, in a turn that short would show a done first,
  but a model takes far longer than a frame. A test's stub doesn't, so a case
  with one holds the stub's reply until maki shows the task.
- **The calls.** maki runs handlers one after another, so none may wait: each
  starts a coroutine, and a semaphore lets one call run at a time, in order.
  Only the handler of `SessionEnd` waits, because maki waits for it, up to 2 s,
  before it exits. What was still queued is dropped then, and nothing follows
  the off. A `/reload` is the same: the next load sends an off of its own, but
  only if the package is still installed.
- **maki's pid.** No function of its API gives it. But maki itself starts each
  job, so the package runs `sh -c 'exec "$0" "$@" --pid "$PPID"'`: the parent of
  that `sh` is maki, the process that owns the pane's terminal. A `maki -p` that
  maki's bash tool runs loads the package too and inherits `TMUX_PANE`, but it
  has no terminal, so the check that drops a `claude -p` drops it (V24).
- **Where the package finds things.** `TMUX_PANE` is in maki's environment, and
  with no `TMUX` or `TMUX_PANE` the package does nothing. maki names a chunk
  after its file with symlinks resolved, so the name leads through the link to
  this checkout's `bin/pigeon`; `PIGEON_BIN` names another, for tests.
- **What it reads.** Of a tool's input, whether it asks for the background,
  never the command. Of the prompt, whether there is one. Of the history, each
  message's role, kind, time and receipts, what kinds of parts it has, and
  whether it is maki's marker for an Esc or a compaction's summary. No call to
  Pigeon carries any of it.
  maki cuts the prompt, the tool's input and a compaction's summary out of the
  events of a package without the `session_read` permission, and warns on screen
  about each such event the package listens for (`TurnStart`, `ToolDone`,
  `CompactionDone`), and it gives such a package no history, so `plugin.toml`
  asks for it.

maki also reports its state to the terminal in OSC 7501, as hax does, and wraps
it for tmux's passthrough. The package serves better than a tap on that report:
it needs no alias and leaves the pane's one pipe free, it knows why a turn
stopped, and it can tell a server from work: maki's report stays `working` while
a server runs.

## hangman

[hangman](https://github.com/jvinet/hangman) runs an agent's commands for
protected environments on another machine, once its operator approves each one.
While a request waits, the agent does nothing, and the harness only reports a
running tool, so no harness event can show the wait. hangman's client can: it
runs in the agent's Bash tool, on the agent's machine, and knows when its
request goes `pending` and when it stops. Its `client.toml` setting `notify`
(hangman's `internal/client/notify.go`) names a command it runs then, with
`wait` or `end`:

```toml
notify = ["/home/you/.tmux/plugins/pigeon/bin/pigeon", "hook", "hangman"]
```

`pigeon hook hangman wait|end` reads `HANGMAN_PID` and `HANGMAN_REQUEST_CODE`
from hangman, and `TMUX` and `TMUX_PANE` from the client's own environment,
which the agent's Bash tool passed down. It runs in event mode, as the harness
hooks do.

**A hold, not a state.** The pane's requests are `@pigeon-hold`, one ` PID-CODE`
entry per client, apart from `@pigeon-state`:

- A request outlives the tool call that sent it. At the Bash timeout Claude Code
  fires `PostToolUse` and the agent ends its turn (V8), while the client still
  waits. A state would have been overwritten by running and done there.
- `pigeon.tmux` shows a held pane as needs-approval, between needs-input and
  done, so the agent's state needs no copy kept aside to come back to.
- `pigeon_transition` holds back a done while the pane holds a request whose
  client still runs: the agent's turn is over, but its work isn't.
- Two requests at once, from parallel Bash calls, are two entries. A wait
  appends with `set-option -a`, and an end removes its entry with the format
  modifier `#{s/ PID-[A-Za-z0-9]*//:@pigeon-hold}`, both inside tmux, so two
  clients can't lose each other's entries.

**Which pane.** The client's `TMUX_PANE` names the pane only when the agent in
that pane runs the client. A wait first walks up from the client's pid, with one
`ps` of every process, to a process that owns the pane's terminal as its
foreground group (`pigeon_pane_owns_pid`). The client itself owns nothing,
because Claude Code's Bash tool starts each command in a session of its own, but
the agent above it does (V9). An OpenCode bash tool runs in the service every
TUI shares, whose `TMUX_PANE` is whichever pane started it (V3), so its client
is dropped. A child agent's client holds its parent's pane, which is right: the
parent waits on it too.

**A client that dies without its end** leaves an entry. `kill -0` on its pid, a
builtin, tells: a done is held back only by a live client, and a wait or a
transition that writes removes the dead entries. An entry stays only until the
next write; the formats can't check a pid, so a dead entry can color the tab
until then. hangman runs its end before it withdraws an interrupted request,
because Claude Code sends SIGKILL 1.5 s after SIGTERM.

**Costs.** A wait is a read, the `ps`, and a write that reads back the hold's
counter and the AFK flag for dispatch: two tmux calls and one `ps`. An end is a
read and a write. Neither is on an agent's hot path.

| Event                                | Hold                                          | Attention                           | Push                         |
| ------------------------------------ | --------------------------------------------- | ----------------------------------- | ---------------------------- |
| `wait`                               | appends ` PID-CODE`, bumps `@pigeon-hold-seq` | set when no client views the window | dispatched as needs-approval |
| `wait` again from the same client    | unchanged                                     |                                     |                              |
| `end`                                | removes the client's entry                    |                                     |                              |
| a client that isn't the pane agent's | unchanged                                     |                                     |                              |

## kingpin

kingpin runs coding agents headless, one process per turn (`claude -p`, `pi -p`,
`hax --json`), each in a process group of its own, with its output on a pipe to
kingpin. None of that reaches Pigeon. A claude or pi worker fires its harness's
events into the pane, and `pigeon_owns_terminal` drops them as a child agent's
(V2), because the worker's group is not the terminal's foreground group. A hax
worker's reports go to kingpin's pipe, not to the pane, so no tap sees them. And
a worker's state is not the run's: between two turns the run still works,
waiting on checks or pushing, and a worker that ends its turn is no run that is
done.

So kingpin reports its run itself. Its config's `notify` names a command, which
the process that runs a run's loop runs each time the run's state changes, with
the event as its last argument:

```yaml
notify: ["/home/you/.tmux/plugins/pigeon/bin/pigeon", "hook", "kingpin"]
```

As with hangman's, the command is argv with no shell, the event is appended,
and the data is in environment variables. kingpin gives it no input, discards
its output, starts it in a process group of its own, and kills it after 5 s. It
waits for each call, so the events arrive in order, and the first failure is a
warning, never a stop. It sets every variable on every call, empty where it
doesn't apply, so a value inherited from kingpin's own environment can't reach
the hook:

| Variable              | Holds                                                                   |
| --------------------- | ----------------------------------------------------------------------- |
| `KINGPIN_PID`         | the kingpin process that runs the loop                                  |
| `KINGPIN_RUN`         | the run's ID                                                            |
| `KINGPIN_QUESTIONS`   | `questions`: how many of the lead's questions wait                      |
| `KINGPIN_PAUSED_ROLE` | `paused`: the role whose turn the person stopped                        |
| `KINGPIN_REASON`      | `stopped` and `ended`: the first line of kingpin's reason               |
| `KINGPIN_READY`       | `ended`: `true` when a review found the PR ready to merge, else `false` |

| Event       | kingpin sends it                                 | State                       | Wait                              |
| ----------- | ------------------------------------------------ | --------------------------- | --------------------------------- |
| `running`   | the loop starts or goes on, and each turn starts | `running`                   |                                   |
| `questions` | the lead's questions wait on the person          | `needs-input`               | `1 question`, `2 questions`       |
| `paused`    | the person stopped a turn                        | `needs-input`               | `lead's turn stopped`             |
| `stopped`   | the loop stopped before the run ended            | `done`                      | the reason                        |
| `ended`     | the run ended                                    | `done`                      | the reason, unless ready to merge |
| `exit`      | kingpin exits                                    | `off`, or unchanged (below) |                                   |

kingpin sends an event only when it differs from the last one it sent, so a
run's many turns are one `running`. A takeover resets that: the session it
opens reports its own states into the pane, so the `running` that follows must
not be skipped as a repeat.

**Which pane.** kingpin runs in the pane, and the hook inherits its `TMUX` and
`TMUX_PANE`. An event counts only when `KINGPIN_PID` owns the pane's terminal as
its foreground group (`pigeon_owns_terminal`, V18). A shell starts kingpin as a
job, so it is in that group; a kingpin an agent runs in its Bash tool has no
terminal, and changes nothing.

**A takeover is the session's.** `/takeover` runs the lead's or the sidekick's
session in its harness on kingpin's terminal, in kingpin's own process group, so
a Claude Code or Pi session there owns the terminal, and its hooks count (V18).
Its `SessionEnd` turns the pane off, and kingpin's `running` follows.

**Exit.** kingpin's console exits as soon as its run ends, and a done that went
off with it would take the red tab away before anyone saw it. So `exit` leaves a
pane that shows kingpin's `done` while its window has attention, and turns any
other kingpin state off. A pane target's format reads the window's
`@pigeon-attn` (V19), so that is the one read. A pane that shows another
agent's state, or none, is left alone. A kingpin killed with SIGKILL sends no
`exit`, and its pane keeps its state, as a Claude Code that crashes does.

**Costs.** A repeated event and an `exit` that keeps a done are one tmux call
and no `ps`; a change is two tmux calls and a `ps`, and an `exit` that turns the
pane off reads it once more first. kingpin waits for each, at most once per
turn. Measured with V18.

## AFK Mode

Being AFK describes the user, not a session, so the manual flag is the global
option `@pigeon-afk`. `<prefix> BSpace` toggles it with no shell, and
`pigeon afk on|off|toggle|status` does the same from scripts. The indicator in
`#{E:@pigeon-fmt-afk}` shows manual AFK only.

Effective AFK is worked out when an event arrives, and again before a push goes
out, so no daemon is needed. It holds when:

- the manual flag is on;
- `AFK_WHEN_DETACHED=on` and `tmux list-clients` is empty; or
- `AFK_IDLE_MINUTES` is N > 0 and the newest `#{client_activity}` among the
  attached clients is more than N minutes old. With no client attached, no
  attached client has had input, so this rule holds too.

The rules cost a `list-clients` (and a `date` for the idle rule), only when a
rule is on and only on a transition to needs-input or done.

## The config file

`~/.config/pigeon/config` (`$XDG_CONFIG_HOME/pigeon/config`, or
`$PIGEON_CONFIG`), from `config.example`. It says what Pigeon does and holds the
ntfy credentials; tmux options say how it looks. Without it, Pigeon colors tabs
and toggles AFK, and sends nothing.

It is `KEY=value` lines, read with `read`, and never sourced: `$(...)` in a
value stays text, and a line that isn't `KEY=value` is a warning, not a command.
A value may be quoted with `'...'` or `"..."`, with no escapes. As in the shell,
a `#` that follows whitespace starts a comment, including the whitespace after
`=`, so `NTFY_TOPIC=   # note` is empty, while `pass#word` keeps its `#`. An
unknown key or a bad value is a warning, and the key keeps its default.
`pigeon status` shows the warnings, the delivery logs them, and Pigeon warns
when group or others can read the file.

## Dispatch and delivery

Each notification method is a module, `lib/methods/NAME.sh`, with a condition
(`always`, `afk` or `off`), a state list, a settle delay and a send function.
Tab coloring is not one: it is the state write itself, always on. v1 has one
method, `ntfy`, whose condition defaults to `afk`.

After a transition to needs-input or done, the write's own tmux call reads back
the pane's new `@pigeon-seq` and the manual AFK flag. Dispatch then loads the
config and, for each method that wants the state and whose condition holds,
starts a delivery and returns. Running and off never send.

A delivery runs in a detached background process:

- its own process group (`set -m` around the `&`), so a harness that kills its
  hook's process group once the hook exits doesn't take it along;
- `SIGHUP` ignored;
- none of the hook's pipes: event mode has already pointed stdout at `/dev/null`
  and stderr at the log, and the subshell points stdin and stdout at `/dev/null`
  again. A harness reads its hook's stdout to EOF, so a held pipe would hold the
  agent until the push went out.

It sleeps for the settle delay (`NTFY_DELAY`, 10 s), then sends only if the pane
still exists, its `@pigeon-seq` is unchanged, and, for an `afk` method, AFK
still holds. Each decision is logged at debug level, so a test that expects no
push waits for the reason.

A needs-approval comes from a hangman wait, not a transition: its write reads
back `@pigeon-hold-seq` instead, and its delivery checks that counter, which
only a new request bumps, so the agent's own transitions can't cancel it. It
sends only if a live client is still held, and names every held request's code.
Requests sent together get one push: each one's delivery is cancelled by the
next, and the last one's sends for all. A request decided within the delay sends
nothing.

## ntfy

The request publishes JSON to the server's root URL. jq builds it from
environment variables, so every field is escaped, and the topic, which on
ntfy.sh is the secret, reaches no argv:

```json
{
  "topic": "...",
  "title": "claude needs input",
  "message": "main:3 pigeon · pigeon/ · Bash permission",
  "priority": 4,
  "tags": ["question"]
}
```

|          | needs-input                                    | needs-approval                                          | done                                  | done, on an error          |
| -------- | ---------------------------------------------- | ------------------------------------------------------- | ------------------------------------- | -------------------------- |
| Title    | `<agent> needs input`                          | `<agent> needs approval`                                | `<agent> is done`                     | `<agent> stopped: <error>` |
| Message  | `<session>:<index> <window> · <dir>/ · <wait>` | `<session>:<index> <window> · <dir>/ · hangman <codes>` | `<session>:<index> <window> · <dir>/` | as for done                |
| Priority | 4                                              | 4                                                       | 3                                     | 4                          |
| Tags     | `question`                                     | `lock`                                                  | `white_check_mark`                    | `warning`                  |

A needs-approval in a pane with no agent, from a client a person ran by hand, is
titled `a command needs approval`.

`<dir>` is the base name of the pane's directory, and `<window>` the window's
name as tmux keeps it. tmux stores a window name vis-encoded, so a `\` in one
arrives as `\\`, as the status line shows it.

A token goes as `Authorization: Bearer`, and a user and password as
`Authorization: Basic`, base64-encoded by jq from a pipe. curl reads the header
from a process substitution (`-H @/dev/fd/3`), never from its command line,
where `ps` would show it. curl gets `--proto =http,https`, 10 s and one attempt;
any answer but a 2xx is logged with the server's reply. `pigeon notify-test`
sends one push through the same function, whatever AFK and the delay say.

## Install

Pigeon is installed as a git clone, and every part of it names that clone by
path. tmux records where it loaded `pigeon.tmux` from (`@pigeon-root`), and
`pigeon install` writes the clone's `bin/pigeon` and Pi extension into those
harnesses' settings, and links its OpenCode and maki directories into theirs;
`pigeon status` checks that they agree.
TPM keeps the clone (`set -g @plugin`, in `~/.tmux/plugins/pigeon`) and updates
it with `git pull`; a `run-shell` line loads a clone kept by hand. There is no
`make install`: a copy of the files would lose the `git pull` that updates the
clone.

`pigeon version` prints the release, `PIGEON_VERSION` in `bin/pigeon`, and the
clone's commit, which says exactly which code runs between releases. One
`git describe --always --dirty --exclude='*'` reads the commit, and its `-dirty`
when a tracked file has changed. It runs only when the checkout has a `.git` of
its own: a copy kept inside another repository, such as a dotfiles repository,
would otherwise report that repository's commit.

`pigeon install claude` merges `integrations/claude/hooks.json` into
`~/.claude/settings.json` (`CLAUDE_CONFIG_DIR` moves it):

1. A hook entry is Pigeon's when its command runs `bin/pigeon hook claude`, from
   any checkout. Install first removes every such entry, so a second install, or
   one from a new checkout, replaces rather than adds.
2. Each event gets its own matcher group, appended. The command is this
   checkout's `bin/pigeon`, single-quoted only when the shell would split the
   path.
3. `pigeon_rewrite_json` saves a copy in `~/.local/state/pigeon/backups/`,
   writes the new version to a temp file beside the target (which takes the
   target's mode), checks that jq parses it as an object, and moves it over the
   target. A symlinked settings file stays a link; its target is replaced.

Uninstall removes Pigeon's entries, then each group and event that held one and
is left empty. Install then uninstall is equal to the original under `jq -S`. jq
may reformat whitespace. One case does not round-trip: an event whose array was
empty before install is removed. `pigeon status` checks that every event has
Pigeon's hook and that each runs this checkout.

`pigeon install opencode` and `pigeon install maki` edit no file. Each makes one
symlink, to this checkout's `integrations/opencode` or `integrations/maki`:

- `~/.config/opencode/plugins/pigeon` (`XDG_CONFIG_HOME` moves it).
- `~/.local/share/maki/site/pack/pigeon/start/pigeon` (`XDG_DATA_HOME` moves it,
  on macOS too). maki's docs call this installing by hand: maki grants the
  package exactly what its `plugin.toml` asks for, with no approval step, and
  loads every package under `start` as it starts. The group, `pack/pigeon`, is
  Pigeon's own, so uninstall removes it too, unless something else is in it.

A link is Pigeon's when it leads to some checkout's directory of that name.
Install replaces such a link, even one to a checkout that is gone, and touches
nothing else it finds there. The code is shared (`pigeon_link_*`), so another
harness that loads a directory needs only its place.

`pigeon install hax` writes nothing: hax has no config Pigeon could add to, and
its wiring is an alias in your shell's rc file, which install prints and
uninstall tells you to remove. `install all` includes it, for the line it
prints. See _hax_ for what `pigeon status` checks instead.

## Tab coloring

`pigeon.tmux` sets three format options, which your own formats reference with
`#{E:...}`:

| Reference                  | Put it in                  | Expands to                                                                                                 |
| -------------------------- | -------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `#{E:@pigeon-fmt-tab}`     | `window-status-format`     | The needs-input, needs-approval or done style, when the window has `@pigeon-attn` and a pane in that state |
| `#{E:@pigeon-fmt-running}` | Both window-status formats | The running marker, when a pane in the window is `running` and the tab shows no color                      |
| `#{E:@pigeon-fmt-afk}`     | `status-left`              | The AFK indicator, when `@pigeon-afk` is 1                                                                 |

- The pane loop `#{P:...}` visits every pane of the window. It takes one
  argument: a second one is the format for the active pane, so a stray comma
  would silently skip it. A test checks that the active pane counts.
- The formats reference the look options by name (`#[#{@pigeon-done-style}]`)
  rather than pasting their values in. A style's commas would split the
  conditional around it, and a changed style takes effect at the next redraw.
- **Precedence.** needs-input beats needs-approval, which beats done, which
  beats running. A window shows one state, the highest of its panes', and only
  the colored three need attention to show. So a tab colored for a done pane
  shows no marker for a running one; once you have visited the window, the
  marker shows. A held pane is one whose `@pigeon-hold` is not empty, a second
  pane loop beside the state's.
- **Attention.** A transition to needs-input or done, and a hangman wait, set
  the window's `@pigeon-attn` only when `#{window_active_clients}` is 0, so a
  change you watch colors nothing. Hooks at index 110 unset it when a client
  views the window: `session-window-changed`, `client-session-changed` and
  `client-attached`. A hook of your own at another index, such as 100, is left
  alone. A hook acts only while `#{window_active_clients}` is nonzero, because
  `session-window-changed` also fires when no client is attached (V5).
- **AFK key.** `<prefix> @pigeon-afk-key` (default `BSpace`) runs
  `set-option -gF @pigeon-afk '#{?#{==:#{@pigeon-afk},1},0,1}'` and
  `refresh-client -S`, with no shell. When the key changes, the next run of
  `pigeon.tmux` unbinds the old one, but only if its binding is still Pigeon's.
- **Loading again.** Look options get defaults only where unset, so yours win
  wherever the `run-shell` line sits. The format options, the hooks (by index)
  and the keys are set each time, and manual AFK keeps its value.

## The panes list

`pigeon panes` lists the panes that have an agent state or hold a hangman
request, and moves a client to the one you pick. `<prefix> P` opens it in a
popup. `pigeon status` prints the same rows through the same reader
(`pigeon_panes_read`, in `lib/panes.sh`).

**Reading the rows** takes one tmux call, whatever the number of panes: three
`list-panes -a -f '#{||:#{@pigeon-state},#{@pigeon-hold}}'` chained with `\;`.
Session names, window names and the wait are free text, which may hold the `|`
that separates fields, so each list carries one of them, last on its line. Each
line starts with its pane id, and the three lists must agree.

- One `list-panes` with a three-line format would do on tmux 3.8, but 3.5a
  prints the newline in a format as `_`. A newline in a value comes through raw
  on both, so a wait set by hand with one gets its rest back on its row.
  Pigeon's own writes never hold one.
- A hold whose client has died is dropped (`kill -0`), as `pigeon status` did
  before.
- **Each pane gets one row** (V20). `list-panes -a` lists a pane once for each
  session that has its window: every session of a group (`new-session -t`),
  which share their windows, and each session a window is linked into. Until
  2026-12-10 the list showed each of them as a row. With two clients on a group
  of two, every agent was listed twice, the second copy named a session Enter
  never went to, and the selection jumped back to the first copy at every read,
  because it follows the pane id. The row kept is the one in the client's own
  session (from a `list-clients` at the head of the same tmux call), and
  otherwise the first one tmux lists. `pigeon status` has no client, so it shows
  the first. `display-message -c CLIENT -p` can't name the client's session:
  on 3.8 it expanded `#{session_id}` and `#{client_session}` for the client with
  the latest input, and for a client that had gone it named another.
- With 10 agent panes, `pigeon status` went from 35 tmux calls and 114 ms to 6
  calls and 39 ms, with the same rows. `pigeon panes`, piped, takes one call and
  12 ms (2026-11-26).

**The list** runs when stdin and stdout are a terminal, inside tmux or with
`--client`. Otherwise `pigeon panes` prints the rows once.

- It reads the rows every 2 s (`PIGEON_PANES_REFRESH`), and the selection
  follows its pane id while rows come and go. When the selected pane goes, the
  selection stays at its row.
- At the first read it selects the pane that most needs you, in the tabs'
  precedence (needs-input, needs-approval, done, running). Among panes in one
  state, one whose window has attention comes first.
- Up and Down, or k and j, move. Enter runs `switch-client -c CLIENT -Z -t
  '$S:@W.%N'`, which selects the row's session, the window and the pane in one
  call, and the list ends. `-Z` keeps a zoomed window zoomed, as choose-tree
  does. The target names the session because `%N` alone names none: for a pane
  in a group, tmux takes the session with the latest activity, and moved a
  client into another client's session (V20). The visit hooks then clear the
  window's attention, as for any visit. q or Esc ends the list.
- Without `--client`, the list names the client tmux picks when it starts
  (`display-message -p '#{client_name}'`), the one that views the pane the
  list runs in. That is the client a bare `switch-client` would move, and the
  rows can then name its session.
- Each state shows in its tab's style. Running, which has no tab color, shows in
  `@pigeon-running-style` (default `bg=green,fg=black`), which only the list
  uses. `pigeon_style_sgr` turns a tmux style into an SGR sequence. It knows the
  color names, `bright*`, `colourN`, `#rrggbb`, `default` and six attributes. A
  tmux 3.8 theme color (`themeyellow`, ...) follows the client's light or dark
  background, which a program in a pane can't see, so it shows as the ANSI color
  it is named after.
- The terminal gets the alternate screen, no cursor, no line wrap (a line too
  long is clipped, not wrapped) and `stty -echo -icanon`. All of it is put back
  on exit, including on INT, TERM and HUP. Each frame is written whole over the
  last, with no clear, so nothing flickers. The size is read at each frame
  (`stty size`), so a resize shows within a second.
- **bash 3.2.** `read -t` takes whole seconds, and it returns 1 for a timeout
  and for the end of input alike. The loop reads one key with a 1 s timeout, and
  tells the two apart by `SECONDS`: only a timeout lasts the full second. A lone
  Esc must wait to see that no sequence follows it: 0.05 s on bash 4 and later,
  1 s on 3.2.

**The popup.** `pigeon.tmux` binds `<prefix> @pigeon-panes-key` (default `P`)
to:

```tmux
run-shell -b '#{q:@pigeon-root}/bin/pigeon panes --popup #{q:client_name}'
```

- The client's name has to come from the key, because a command run in a popup
  can't tell which client shows it (V10). run-shell expands formats in its
  command. display-popup expands neither its command nor its `-e` values: on 3.8
  and 3.5a, the popup got `#{client_name}` as written. `#{q:}` quotes each value
  for sh. With `-b`, the key's command queue doesn't wait on the popup.
- `pigeon panes --popup CLIENT` reads the rows and the client's size. It opens
  `display-popup -c CLIENT -E -T ' pigeon '`, sized to fit a line for each row,
  the header, a blank line, the footer and the border. Both sizes are capped at
  the client's, because tmux refuses a larger popup ("width too large", measured
  on 3.8 and 3.5a). The list in it scrolls.
- The state column is always as wide as `needs-approval`, the widest state, even
  when no row shows it. The list reads its rows again while it is open, but the
  popup can't grow. Until 2026-11-27 the column fit only the states shown when
  the popup opened, so a pane whose agent then sent a hangman request showed
  `needs-appro`, and every row's `●` went past the popup's edge.
- The program reaches `display-popup` as separate words
  (`bin/pigeon panes --client CLIENT`), so no shell reads them. The default
  shell, which reads a popup's command string, may be one that quotes
  differently.
- `bind_key` in `pigeon.tmux` binds both keys. When a key changes, it unbinds
  the old one, but only if that binding is still Pigeon's.

## Premises

Each is measured before anything is built on it.

| #   | Premise                                                                                                                                 | Blocks             | Result                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| --- | --------------------------------------------------------------------------------------------------------------------------------------- | ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| V1  | `AskUserQuestion` and `ExitPlanMode` fire `PreToolUse`, and `PostToolUse` fires once you answer                                         | Claude Code        | **Holds** (Claude Code 2.1.332, 2026-11-25, a logging hook in a scratch session). Both also fire `PermissionRequest`; see _Claude Code_                                                                                                                                                                                                                                                                                                                        |
| V2  | Events from a non-interactive child agent in the same pane can be told apart from the pane's own agent                                  | Claude Code        | **Holds** (2.1.332). All three signals tell them apart; see below. Pigeon uses the process check. It holds for Pi 1.6.0 too: a live `pi -p` child had three events dropped                                                                                                                                                                                                                                                                                     |
| V3  | OpenCode plugin code runs in a process that has the pane's `TMUX_PANE`                                                                  | OpenCode           | **Only the TUI part does** (OpenCode 2.0.18, 2026-11-25). Server plugins run in a service that every TUI shares, which keeps its starter's `TMUX_PANE`; see _OpenCode_ for the events, the loading and the cross-talk                                                                                                                                                                                                                                          |
| V4  | Setting a user option from a hook redraws the status line at once                                                                       | Tab coloring       | **Holds** (tmux 3.8, 2026-11-25). With `status-interval 0`, a `tmux set-option` from outside any client redrew an attached client's status line, and so did unsetting it                                                                                                                                                                                                                                                                                       |
| V5  | For `session-window-changed`, `client-session-changed` and `client-attached`, a hook runs in the context of the window now being viewed | Tab coloring       | **Holds** (tmux 3.8, 2026-11-25), with a catch. `set-option -w` with no target, run from each hook, hit only the window then viewed. But `session-window-changed` also fires on a `select-window` while no client is attached, so the visit hook checks `#{window_active_clients}`                                                                                                                                                                             |
| V6  | The detached push survives the hook process exiting, in all three harnesses                                                             | Pushes             | **Holds for Claude Code** (2.1.332, 2026-11-25). With `NTFY_DELAY=15` and pushes going to a local capture server, Claude was back at its prompt 0.3 s after `Stop`, and the push arrived 14.9 s after it. **Holds for Pi** 1.6.0: the done push arrived 5 s after `agent_settled`, its settle delay. **Holds for OpenCode** 2.0.18: an edit permission's push and a done push arrived after their 3 s delay, sent by deliveries the TUI plugin's calls started |
| V7  | Pigeon's synchronous part stays under 50 ms                                                                                             | Claude Code, macOS | **Holds on Linux at p95** (2026-11-25); the worst of 300 transitions touched it. Not yet measured on macOS. See below                                                                                                                                                                                                                                                                                                                                          |
| V8  | A `Stop` can tell a turn that waits on a Bash call moved to the background from one that is over                                        | The background fix | **Only with a record** (Claude Code 2.1.332, 2026-11-26). The `Stop` lists running tasks alike for both; only the move's `PostToolUse` says it timed out. See below                                                                                                                                                                                                                                                                                            |
| V9  | A hangman client the agent's Bash tool runs has the agent's `TMUX_PANE`, and descends from the process that owns the pane's terminal    | hangman            | **Holds** (Claude Code 2.1.332, 2026-11-26): the client had no terminal, under the tool's `bash`, which had none, under `claude`, which owned the pane's tty as its foreground group. See below                                                                                                                                                                                                                                                                |
| V10 | A command run in a popup can tell which client shows the popup                                                                          | The panes list     | **Doesn't hold** (tmux 3.8 and 3.5a, 2026-11-26). A popup's environment has `TMUX` but no `TMUX_PANE`. With two clients attached, `display-message -p '#{client_name}'` run in a popup on one client named the other, which had the latest input, and a bare `switch-client` moved that other client. So the key passes `#{client_name}` (see _The panes list_)                                                                                                |
| V11 | hax tells the terminal its state, in a form a reader of its output can find                                                             | hax                | **Holds for hax after 0.7.0** (master 059d3ab, 2026-11-27): one OSC 7501 report per change, from fc7a1b9 (2026-11-24) on. hax 0.7.0 sends none. See below                                                                                                                                                                                                                                                                                                      |
| V12 | tmux shows an OSC 7501 report to a format, a hook or the outer terminal                                                                 | hax                | **Doesn't hold** (tmux 3.8, 2026-11-28). Its man page has no OSC 7501, and a tmux client drew everything but the report on its own terminal; the same report wrapped for passthrough, the control, reached it. See below                                                                                                                                                                                                                                       |
| V13 | `pipe-pane -O` hands a command the pane's raw output as it is drawn                                                                     | hax                | **Holds** (tmux 3.8, 2026-11-27): every report, in order. When the done report was seen, the bytes of the bare prompt that followed it, with no newline, had arrived too                                                                                                                                                                                                                                                                                       |
| V14 | A pipe-pane command runs with the pane's environment                                                                                    | hax                | **Doesn't hold** (tmux 3.8 and 3.5a, 2026-11-28). It ran with the server's startup environment: no `TMUX`, no `TMUX_PANE`, and neither a variable set with `set-environment -g` nor one set for the session. Its process had no terminal, in a group of its own. So the launcher passes the variables                                                                                                                                                          |
| V15 | A pipe whose write end only an exec'd agent holds tells a watcher when the agent exits                                                  | hax                | **Holds** (bash 5.3.20 and 3.2.57, 2026-11-28). The agent kept the launcher's pid; the watcher, in `exec agent 7> >(watcher)`, saw no EOF while the agent ran, even after a child of the agent exited, and saw it once the agent did                                                                                                                                                                                                                           |
| V16 | A hangman client that hax's bash tool runs has hax's `TMUX_PANE`, and descends from the process that owns the pane's terminal           | hangman            | **Holds** (hax 059d3ab, 2026-11-27): the tool's `bash` had no terminal and a group of its own (hax calls `setsid`), under `hax`, which owned the pane's tty as its foreground group. `pigeon hook hangman wait`, run from the tool with the shell's pid as `HANGMAN_PID`, held the pane                                                                                                                                                                        |
| V17 | A pipe-pane command reaches the shell as it was written                                                                                 | hax                | **Doesn't hold** (tmux 3.8 and 3.5a, 2026-11-28). tmux runs it through strftime, then expands it as a format: a value written `%H` arrived as the hour on both, and `%%H` as `%H`. With `'%0'` in the command, a pane's id, tmux 3.5a on musl ran nothing at all; glibc passed it through. So the tap command doubles each `%` as well as each `#`                                                                                                             |
| V18 | kingpin, run from a shell in a pane, owns the pane's terminal as its foreground group, and so does a session its `/takeover` opens      | kingpin            | **Holds** (kingpin with `notify`, 2026-12-08): from an interactive bash in a private tmux server, every event with kingpin's pid counted; during a `/takeover`, `pigeon state claude` with the session's pid counted too. A change takes 22 ms at p50 and 31 ms at p95. See below                                                                                                                                                                              |
| V19 | A pane target's format reads its window's `@pigeon-attn`                                                                                | kingpin            | **Holds** (tmux 3.8 and 3.5a, 2026-12-08). `display-message -p -t %N '#{@pigeon-attn}'` read `1` while the window's option was set, and nothing once it was unset; the exit tests pass on both                                                                                                                                                                                                                                                                 |
| V20 | A pane id names one row of `list-panes -a`, and one session for `switch-client`                                                         | The panes list     | **Doesn't hold** (tmux 3.8, 2026-12-10; the suites that pin it pass on 3.5a). With sessions g1 and g2 grouped (`new-session -t g1 -s g2`), `list-panes -a` listed each of their panes twice, under `$0` and `$1`. With client 1 on g1 and client 2 on g2, after client 1's input, `switch-client -c CLIENT2 -Z -t %2` moved client 2 into g1, and so moved client 1's view to `%2` as well. `-t '$1:@2.%2'` kept client 2 in g2. `list-clients -F '#{session_id}'` gave each client's own session. Through the popup, the client that presses Enter has the latest input, so its own session won there. See _The panes list_ |
| V21 | A maki package can name its pane, its checkout and its maki's pid, and can run a program                                                | maki               | **Holds** (maki 0.8.2, 2026-12-22), with a detour for the pid. The package runs in the TUI's process, so `TMUX_PANE` names the pane, and a chunk's name is its file with symlinks resolved. No function gives maki's pid, but maki itself starts each job, so the job's `$PPID` is maki, and it owned the pane's terminal as its foreground group                                                                                                              |
| V22 | maki's events say when a turn starts, waits on you and ends                                                                             | maki               | **Holds, with two catches** (0.8.2, 2026-12-22). maki compares the status, and then the tasks, once per frame, so a short turn may show no `working`, and a status can count a server before maki reports it. And Esc sends only `idle`. See below                                                                                                                                                                                                             |
| V23 | maki's events tell a background task that the agent waits on from one that may never end                                                | maki               | **Only with a record** (0.8.2, 2026-12-22). Status and task events are alike for both. Only the `ToolDone` before them says that the model asked for the background. See below                                                                                                                                                                                                                                                                                 |
| V24 | A child `maki -p` can be told from the pane's own maki, and a hangman client that maki's bash tool runs has the pane's `TMUX_PANE` and descends from it | maki, hangman      | **Holds** (0.8.2, 2026-12-22). maki's bash tool passes `TMUX_PANE` on, and runs its commands with no terminal. A `maki -p` run from it was dropped (`does not own pane %0's terminal`), and `pigeon hook hangman wait`, run by a script there with the script's pid as `HANGMAN_PID`, held the pane until its `end`                                                                                                                                                       |
| V25 | maki waits for the package's last call when it quits, and a call stays under 50 ms                                                      | maki               | **Holds at p95** (0.8.2, 2026-12-22). `SessionEnd` gives its handlers about 2 s, and maki exits once they return. See below for the times; one change of 100 took 64.5 ms                                                                                                                                                                                                                                                                                      |
| V26 | maki's history tells an Esc beside a task, and what you say while a turn runs                                                           | maki               | **Holds, with a catch** (0.8.2, 2026-12-22). `maki.session.messages` ends in `[Cancelled by user]` after the Esc, and has your message or image after the receipt of a call you moved before it. But as the next turn's `TurnStart` came, the history still ended in the old marker. See below                                                                                                                                                                 |

**V22 and V23, measured** on a private tmux server: maki 0.8.2 with a stub model
behind its `llama-cpp` provider, and a package that logged each event. The
events, in order; `status` is `SessionStatusChanged`, `task` is
`TaskStatusChanged`:

| What happened                              | The events                                                                                                                        |
| ------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------- |
| A turn                                     | `TurnStart`, status `working`, `TurnEnd` (`finished`), status `idle`. The first two also came the other way round                 |
| A permission prompt, allowed               | `TurnStart`, status `working`, `needs_input` (`Permission requested: bash`), `working`, then `ToolDone`, `TurnEnd`, status `idle` |
| Esc, twice                                 | status `idle`, and no `TurnEnd`                                                                                                   |
| A request refused with HTTP 400            | `TurnError`, status `idle`                                                                                                        |
| A reply cut at the token limit             | `TurnEnd` (`max_tokens`), status `idle`                                                                                           |
| `/compact`                                 | status `working`, `CompactionDone`, status `idle`; with no `CompactionDone` when it was stopped or refused                        |
| A call moved to the background with Ctrl+B | `ToolDone`, task `working`, `TurnEnd`. As it ended: task `done`, `TurnStart` (`text` empty), `TurnEnd`, status `idle`             |
| A subagent moved there with Ctrl+B         | task `working` with no `plugin` as it starts, `ToolDone`, `TurnEnd`. As it ended: task `done` (`plugin` `task`), then as above    |
| A command the model started there          | `ToolDone` (`input.background` true), `TurnEnd`, task `working`. As it ended: the same as the moved call                          |
| A turn while that command ran              | `TurnStart`, `TurnEnd`: the status stayed `working`                                                                               |
| A task stopped in `/tasks`                 | task `cancelled`, alone while another task runs; otherwise status `idle` came first                                               |
| Esc, twice, in such a turn                 | none                                                                                                                              |
| A rewind (Esc, twice, once no turn runs)   | none                                                                                                                              |
| `/new`, `/reload`, `/exit`                 | `SessionEnd`, with `reset`, `reload` and `shutdown`                                                                               |

**V25, measured** on a shared Linux VM (8 cores, load average 1.3), 100 calls
each, run and timed inside maki as the package makes them (`sh`, then
`bin/pigeon`):

| Call                                 | p50     | p95     | Max     |
| ------------------------------------ | ------- | ------- | ------- |
| A change of state: read, `ps`, write | 28.6 ms | 37.0 ms | 64.5 ms |
| The same state again: one read       | 17.5 ms | 22.6 ms | 32.0 ms |

maki waits for no call but the last, so these delay the tab, never the agent. A
push outlives the call that started it, as in the other harnesses (V6): with a
1 s settle delay, each arrived after its call had ended.

**V26, measured** the same way as V22, with a package that wrote down each
message of the history at `TurnStart`, `TurnEnd` and `CompactionDone`. These all
have the role `user`:

| Message                                | Its content   | What sets it apart                                        |
| -------------------------------------- | ------------- | --------------------------------------------------------- |
| What you type, before or during a turn | `text`        | Nothing                                                   |
| An image you send with no text         | `image`       | Nothing                                                   |
| What a tool returned                   | `tool_result` | `receipts` names each call that moved to the background   |
| A background task's result             | `text`        | `kind` is `observation`                                   |
| maki's marker for an Esc               | `text`        | `display_text` is empty, as in all that maki doesn't show |
| The question that a compaction answers | `text`        | The summary after it, the assistant's, has `compaction`   |

`maki.session.windows` lists the session's histories, the current one and each
that a compaction or a rewind replaced (2026-12-23). After Esc and a rewind, the
replaced one ended in the marker, and the current one in what came before the
rewound message: a reply, or the marker of an earlier Esc. A `/compact` left the
question and the summary, with the summary last. After a compaction inside a
turn, a nudge that maki hides came last. As its `CompactionDone` came, the
replaced history was not listed yet; at the turn's end it was.

Reading the last message of a history with 4,096 messages of 4,000 characters
took 0.014 ms of CPU time at the median of 20 reads (at most 0.06 ms), the last
512 took 2.9 ms, and all of it 28 ms. The package reads the last message at each
event of a session with a turn and a task, and goes further back only at a
turn's end beside a call you moved. maki parses a replaced history from disk at
each read: with 4,096 such messages (16.8 MB), the last message took 30 ms and
all of it 60 ms at the median of 20 reads (at most 38 and 72 ms), where the list
of histories took 0.08 ms. So the package reads each one once for an Esc, and
all of it only for a receipt or a message that a compaction took away.

**V18, measured** end to end, with a kingpin build that has the `notify`
setting and the fake claude and gh of kingpin's own test suite, each run from an
interactive bash in a window of a private tmux server, with no client attached:

| Run                                           | The pane, from Pigeon's log                                                       |
| --------------------------------------------- | --------------------------------------------------------------------------------- |
| To ready, in the console                      | running, done; `exit` kept the done                                               |
| To ready, in the view; attention cleared; `q` | running, done while the view stayed up; `exit` turned it off                      |
| Ctrl-C on the lead's turn, then Enter         | running, needs-input (`lead's turn stopped`), running, done; `exit` kept the done |
| `/takeover` during the lead's turn            | running, claude running, claude off, running, done; `exit` kept the done          |

The takeover's session was the fake claude, which reports nothing, so the test
ran `pigeon state claude running --pid` and `off` with its pid, as Claude Code's
hooks would; it counted, as the session owned the terminal. Two kingpin builds
were broken on purpose: one without the takeover's reset went from claude's off
straight to done, and one whose view sent no `exit` kept the seen done. The
check of each went red. tmux gives a new pane the `PATH` of an unattached client
that creates it, so the test creates its windows with the pane's `PATH`; the
first try ran the kingpin on the developer's `PATH` instead.

The hook's cost, on a shared Linux VM (8 cores, load average 1.6), 300 calls
each, run through `sh -c` as V7 measured. kingpin runs it without the shell, and
run that way, 100 calls averaged 10.2 ms for a repeated `running` and 19.5 ms
for a change:

| Call                                                 | p50     | p95     | Max     |
| ---------------------------------------------------- | ------- | ------- | ------- |
| A repeated `running`: one read                       | 12.5 ms | 18.3 ms | 52.3 ms |
| `running` and `questions` in turn: read, `ps`, write | 22.3 ms | 30.8 ms | 58.4 ms |
| `running` and `stopped` in turn: read, `ps`, write   | 22.9 ms | 29.9 ms | 37.7 ms |
| An `exit` that keeps an unseen done: one read        | 12.7 ms | 17.9 ms | 32.8 ms |

**V11 and V13, measured** on a private tmux server: hax master, built from
source, with its mock provider, and `pipe-pane -O` writing the pane's output to
a file. A turn of about 1 KB of Markdown and a turn with a bash call:

| Report            | Offset       | When                                 |
| ----------------- | ------------ | ------------------------------------ |
| `idle`            | 123          | startup                              |
| `working`         | 585          | the prompt sent                      |
| `done`            | 10468        | 9,853 bytes later: the answer, drawn |
| `idle`            | 10583        | the first key typed after it         |
| `working`, `done` | 11076, 12191 | the second turn                      |
| `idle`, `clear`   | 12306, 12363 | Ctrl-D: a key, then the exit         |

hax ends each report with ST (`ESC \`), and its interface around it is escape
sequences too: `ESC[2m ⠋ working... ESC[0m` draws the spinner, and the prompt
follows the done report as `ESC[38;5;173m ESC[1m ❯`. The same capture showed
what V16 rests on, and that a model can forge a report: a mock answer with
`ESC]7501;state=blocked:app=hax BEL` in its text reached the pane's output byte
for byte, while the screen showed only the text around it. Tool output goes
through hax's sanitizer (`ctrl_strip`); the model's text doesn't.

**V12, measured.** An inner tmux server's pane printed a plain report and a
marker, then the report wrapped for passthrough (`ESC Ptmux; ... ESC \`, with
`allow-passthrough on`) and a second marker. An outer server's pane ran a client
attached to the inner server, and `pipe-pane -O` on both panes recorded the
bytes. The inner pane's output had both reports. What the client drew on the
outer pane had both markers and the wrapped report, and not the plain one.

**V9, measured** end to end, in a private tmux server: a Haiku session ran
`hangman run`, from a hangman build with the `notify` setting, against a fake
broker, with a 5 s Bash timeout and pushes going to a local capture server.
While the request was pending, `ps` gave:

| Process                        | tty        | pgid, tpgid                 |
| ------------------------------ | ---------- | --------------------------- |
| `hangman` (the client)         | none       | its own, -1                 |
| `bash` (the Bash tool's shell) | none       | its own, -1                 |
| `claude`                       | the pane's | equal: the foreground group |

The pane went magenta 1 s after the prompt, and the needs-approval push came 3 s
after that. At the 5 s timeout `PostToolUse` recorded the moved task, and the
agent's `Stop` was no transition: the pane stayed magenta and no done push went
out. Approving released the hold within 120 ms. Claude Code woke the agent with
the task's notification, and the pane went done, with one done push. A real
client drew the tab black on magenta (`ESC[30m ESC[45m`).

**V8, measured** in a Haiku session in a private tmux server, with only a hook
that logged each raw payload (`--setting-sources local`). The fixtures
`post-tool-use-bash-moved`, `stop-bash-moved-running`,
`user-prompt-submit-task-notification`, `post-tool-use-bash-background` and
`stop-bash-background-running` are from it.

|                                 | Bash `timeout` 5000, a 20 s command                                 | `run_in_background: true`, a 20 s command |
| ------------------------------- | ------------------------------------------------------------------- | ----------------------------------------- |
| `PostToolUse`                   | `backgroundTaskId`, `timedOutAfterMs: 5000`, 5 s after `PreToolUse` | `backgroundTaskId` only, at once          |
| The agent ends its turn: `Stop` | `background_tasks`: the task, `type: "shell"`, `status: "running"`  | the same                                  |
| The command ends                | `UserPromptSubmit`, its prompt a `<task-notification>`              | the same                                  |
| Then                            | the agent's turn, and a `Stop` with `background_tasks: []`          | the same                                  |

A foreground `sleep 30; …` was refused by the harness before `PreToolUse` fired,
so the probe's commands slept in Python. The `Stop` payload's `background_tasks`
is built by Claude Code from its task registry with `id`, `type`, `status`,
`description` and, for a shell task, `command`; nothing in it says how the task
got to the background.

**V2, measured.** A nested interactive Claude Code ran `claude -p` from its Bash
tool, both with a hook that logged its environment and the process tree:

|                                             | The pane's agent's hook                               | The child's hook                                             |
| ------------------------------------------- | ----------------------------------------------------- | ------------------------------------------------------------ |
| The hook process                            | No tty, its own session                               | No tty, its own session                                      |
| The agent (`CLAUDE_PID`, the hook's parent) | tty = `#{pane_tty}`; pgid = the tty's foreground pgid | No tty (tpgid -1): its Bash tool started it in a new session |
| `CLAUDE_CODE_ENTRYPOINT`                    | `cli`                                                 | `sdk-cli` (the inherited `cli` overridden)                   |
| `TMUX_PANE`                                 | the pane                                              | the same pane                                                |

`CLAUDE_CODE_CHILD_SESSION=1` is set in both, so it tells nothing. Pigeon checks
the process, which needs nothing harness-specific. Each half of the check has
its own test: an agent in another terminal's foreground, and a background job on
the pane's own terminal. In a real session (Haiku, tmux 3.8) the child, run with
Pigeon's hooks, fired `SessionStart`, `UserPromptSubmit`, `Stop` and
`SessionEnd` into the pane. Three were dropped by the check; the
`UserPromptSubmit` repeated `running`, so it was no transition. The pane went
done only on the parent's own `Stop`.

**V7, measured** on a shared Linux VM (8 cores, load average 2.6), 300 calls
each, run through `sh -c` as Claude Code runs a hook, timed with `date +%s%N`
(about 1 ms of the figures):

| Call                                                                      | p50     | p95     | Max     |
| ------------------------------------------------------------------------- | ------- | ------- | ------- |
| Hot path: `PostToolUse` while running (no write, no `ps`)                 | 18.3 ms | 24.0 ms | 68.5 ms |
| Transition: alternating `Stop` and `UserPromptSubmit` (read, `ps`, write) | 26.2 ms | 32.0 ms | 50.6 ms |
| A child's `Stop`, dropped after the `ps` check                            | 19.1 ms | 25.3 ms | 51.4 ms |
| Floor: `sh -c true`                                                       | 3.1 ms  | 5.1 ms  | 9.4 ms  |

Per piece: bash starts in 2.1 ms, sourcing the four lib files takes 4.5 ms, jq
1.8.2 takes about 4 ms, each tmux call 2.9 ms, `ps` 2.4 ms. The 68.5 ms outlier
on the hot path was a single call. If macOS's slower process creation breaks the
budget, the `ps` check is the piece to drop for Claude Code:
`CLAUDE_CODE_ENTRYPOINT` tells the child apart at no cost, though it can't see
an agent in another terminal.

## Decisions made while building

- **A server's done was lost on a busy machine.** The first cut of the maki
  package learned that a task was a server when maki reported the task. Alone,
  its end-to-end test passed; with 20 at once, the case with a server failed in
  5 of 120 runs, then in 11 of 200. The pane went running, done, running, off. A
  whole turn had fit in one frame, so maki reported `working` after `TurnEnd`,
  and only then the task: for a moment nothing explained the `working`, so it
  counted as new work and wiped the done. The package now counts a server from
  its `ToolDone`, which comes before both, and 100 runs of every case, 20 at
  once, passed. `test/unit.lua` pins the order.
- **A dev server you moved hid every later done.** The first cut waited for a
  moved call until it ended, because a moved call ends. maki's own docs move
  `Start the dev server`. Two turns and a refused one after it changed nothing
  and pushed nothing, in any session of that maki. A turn you start now stops
  the wait. The turn it was moved in still shows running until then, and so does
  a turn that another task's result woke: a moved build beside it may be what
  the agent waits for.
- **Only `true` counted as a request for the background.** maki also ran six
  other ways to write one, and the pane then waited for that server. The test
  gives each its own maki: with all of them in one session, a `running` that
  stayed looked like the start of the next turn, and hid two broken rules.
- **One Esc beside a server hid every done in maki's other sessions.** The
  second cut noted that this Esc sends no event, and took it for a pane that
  stays on running a little long. But the turn never ended for the package, so
  while the server ran, no turn in another session showed done, or its error.
  The history has the Esc, so the package now reads it there.
- **A rewind or `/compact` hid the Esc again.** Both replace the history that
  ended in the marker, and the third cut read only the current one, so a done in
  maki's other sessions was lost as before. The package now reads the end of the
  replaced ones too. It goes by the time a turn started, not by the marker that
  was last then: after a rewind the current history may end in an older marker,
  and maki may save the replaced one only after the next turn starts.
- **A compaction hid the receipts.** After one, an image alone no longer let go
  of a server you had moved, because its receipt was gone from the history.
- **The history's `user` messages are mostly not yours.** A search that takes
  any with a text or an image lets go of a build you have just moved. By maki's
  source, a tool's result carries its images in a message with that role, and
  maki's nudges to the model have it too. `test/unit.lua` pins each kind.
- **A subagent is no server.** Once a turn you start stopped the wait for every
  task, a question you asked beside a subagent ended in a done while the
  subagent still worked, and in a second one after its result. The first fix
  went by `plugin` `task`, and missed a subagent moved there with Ctrl+B, which
  has none: its case had the model start the subagent in the background.
- **A test beside a server must see the server.** The end-to-end cases for the
  shapes of a server's call expect what two plain turns give, so they passed
  even when no server started. They now wait until maki counts the task.
- **A batch's calls are tasks too.** The first cut marked only the batch as a
  server. maki also reported the call that still ran in it, `ID/2`, so the pane
  stayed running.
- **`/compact` ends in done.** The first cut left the pane off, because maki
  counts a compaction as no turn. But maki rings for it as it does for a turn,
  and hax reports done for one, so you would expect the red tab.
- **maki 0.8.2 is the floor** because it is the release this was measured on. By
  their docs, 0.7.4 (the first whose `needs_input` says what maki waits on) to
  0.8.1 fire the same events, but the package has run on none of them. maki
  skips a package that asks for a newer maki, and says so, which beats a tab
  that shows the wrong state.
- **A test that stops at the first `done` can't see one that came too early.**
  The end-to-end case for a call moved to the background did, and stayed green
  with its rule broken. It now waits for the reply of the turn that the result
  woke, then compares every change.
- **kingpin reports its run, not its workers.** Following a worker would take a
  path for each harness, and would still be wrong between turns: a run waiting
  on checks has no worker, and a worker's done is the lead's to judge. kingpin
  knows the run's state, and one hook maps it.
- **`exit` keeps an unseen done.** The first cut turned the pane off whenever
  kingpin exited, as an agent's session end does. kingpin's console exits as
  its run ends, so a run that ended while you were in another window left no
  red tab to find.

- **`pigeon run hax` execs hax rather than waiting for it.** A launcher that ran
  hax as a child would lead the job, so tmux would name the window after it
  (`bash`, the group leader's name, not `hax`), and Ctrl-Z would stop it with
  hax. Exec leaves no process of Pigeon's in the job but the lifeline's watcher,
  which ignores the job's signals.
- **The lifeline can outlive hax.** hax opens its own files close-on-exec but
  closes no fd it inherits (no `closefrom` in its source), so its bash tool's
  commands hold fd 7 too. hax stops their process trees when it exits; a daemon
  one of them started with `setsid` would keep the lifeline open. The pane's
  state is still right, from hax's `clear`; the tap stays until the next
  `pigeon run hax` in the pane replaces it.
- **`pipe-pane -o` guards nothing here.** With a pipe already open it closes
  that pipe and opens none, tmux's toggle (3.8 and 3.5a). So the launcher reads
  `#{pane_pipe}` and `@pigeon-tap` before it opens the tap.
- **The first tap command passed on Arch and ran nothing on Alpine.** It doubled
  `#` but not `%`, and every launcher test failed under tmux 3.5a with musl,
  where strftime gives up on the `%0'` of `TMUX_PANE='%0'` (V17). glibc had
  passed it through. The environment test now puts a `%H` in a value, which
  glibc expands too, so the rule is red on both.
- **The watcher's trap was first written for Ctrl-C.** A mutation that removed
  it stayed green: bash already ignores SIGINT in a process substitution. The
  test that stops hax with Ctrl-Z and then kills it is the one that goes red,
  because SIGTSTP is the signal the trap must ignore.
- **The first cut of the tap died at its first report.** It called
  `pigeon_transition hax off` with no text, and `set -u` stops on the unset
  `$3`. The end-to-end run with hax found it before any test did; the tap now
  passes an empty text, and each of its paths to off has a test.
- **The Arch package is `bats`**, not `bash-bats` (`pacman -Ss bats`,
  2026-11-25: `extra/bats 1.14.0-1`). Homebrew's is `bats-core`.
- **The spec stays out of the repo**, as hangman's does. This document is the
  as-built design.
- **`display-message -t %N` succeeds for a pane that doesn't exist** (tmux 3.8):
  exit 0, with the format expanded as if there were no pane. Only commands that
  need the pane, such as `set-option -p`, fail. So `pigeon state` checks the
  `#{pane_id}` in its reply.
- **tmux ends a command at an argument that ends with `;`**, and drops the `;`:
  `set-option @w 'ends with;'` stored `ends with`. `\;` stores `;`.
  `pigeon_tmux_value` escapes a trailing `;` in free text.
- **tmux 3.5a prints a control character as an octal escape** in
  `display-message` output (`\037` as four characters); 3.8 prints it raw. The
  first cut split replies on `\037`, so under 3.5a every pane looked missing and
  29 of 55 tests failed. Replies now use `|`, with the free-text field last.
- **A tmux client with `TMUX` set is treated as UTF-8 whatever the locale**, on
  3.5a and 3.8. With `TMUX` unset and no UTF-8 locale, each non-ASCII character
  prints as `_`. Pigeon's event path always has `TMUX`, so it needs no `-u`;
  `pigeon status`, which a person may run outside tmux, passes `-u`.
- **tmux 3.8 fires `client-session-changed` on an attach**, as well as
  `client-attached`, so on 3.8 either hook clears the window. The
  `client-attached` hook stays, as the spec has it, and the mutation check
  removes both to show the pair pins the rule.
- **The visit hooks unset `@pigeon-attn`** rather than set it to 0. The formats
  read both the same way, and a window you never needed to look at gets no
  option.
- **`tmux kill-server` returns before the server's process exits.** A test that
  killed its server and started another under the same name failed 136 of 200
  times in a tight loop; waiting for the old process to exit, 0 of 200.
  `kill_test_server` waits. tmux 3.8 also leaves the socket file behind, so the
  test teardown removes it.
- **The oldest tmux the suite has passed on is 3.5a** (Alpine, in the `bash:3.2`
  image), with bash 3.2.57.
- **SessionStart clears whatever it finds**, as the spec has it, including after
  a compaction. An auto-compaction mid-run removes the running marker until the
  next tool call sets it again.
- **The test payloads are recorded**, from Claude Code 2.1.332, with paths and
  ids replaced. `StopFailure` and the two MCP elicitations can't be triggered on
  demand, so those three are built from the schema in 2.1.332's own source
  (`hook_event_name`, `error`, `error_details`, `last_assistant_message` for
  `StopFailure`) and named `constructed-*`.
- **The first config parser read `config.example` wrong, and dangerously.** It
  trimmed the spaces after `=` before looking for a comment, so
  `NTFY_TOPIC=                   # required to send; ...` gave the topic
  `# required to send; on ntfy.sh, make it hard to guess`. A user who copied the
  example and set nothing would have pushed to a public topic named after the
  comment. The test that parses `config.example` caught it, and the rule now
  follows the shell's.
- **`\r` is whitespace to `[[:space:]]`,** so a CRLF config needs no special
  case: the trims remove it. An explicit strip was dead code, as the mutation
  check showed.
- **A tmux window started from outside tmux with no `-c` starts in the calling
  client's directory**, not the session's. The test helpers pass `-c`.
- **The stub sleep's FIFO first hung the mutation check.** A FIFO write blocks
  until a reader opens the FIFO, so when a mutation killed the stub, the test's
  release blocked forever and the run hit its 600 s timeout. Both ends now open
  the FIFO read-write, which never blocks, and each waits for a marker from the
  other; the runner reports a hang and carries on.
- **OpenCode's live checks used a private server** (`opencode --standalone`) and
  a private `XDG_CONFIG_HOME`, so they touched neither the shared service nor
  the user's config. The second TUI attached to that private server with its
  password, read from the server's environment by a launcher, so it never
  reached a command line.
- **A second TUI's colors prove the filter only because the probe proved the
  cross-talk first.** On its own, "the other pane stayed off" could mean its
  plugin never loaded; the probe showed both TUIs receive both sessions' events,
  and the second pane colored for its own run.
- **`ln -sfn`, not `ln -sf`:** replacing a link to a directory without `-n`
  follows it, and makes a stray link inside the checkout's
  `integrations/opencode/`. The install test checks for it, and the mutation
  check showed the test needed to.
- **The first install bug was caught by trying it on a scratch file:** the
  placeholder `@PIGEON@` in `@PIGEON@ hook claude` was replaced by the whole
  command, which gave `… hook claude hook claude`. Nothing then counted as
  Pigeon's, so a second install doubled every entry and uninstall removed none.
  `install_claude.bats` would have caught it too; the round trip and the
  idempotence tests fail on it.
- **Moving off tmux-agent-indicator needs its harness hooks removed first.** The
  spec's order (2026-11-25) runs the plugin's `reset_all.sh` first and removes
  its Claude Code hooks last. In between, one of those hooks fired and set the
  plugin's `TMUX_AGENT_*` variables again: they said `running`, which only its
  `UserPromptSubmit` entry sets. They had to be unset by hand. The order that
  leaves nothing behind: remove the harness hooks, then the plugin's tmux hooks,
  then run `reset_all.sh`, then delete the plugin.
- **`reset_all.sh` also unsets window colors you chose yourself.** In each
  window where it saved no original, it unsets the window's own
  `window-status-style`, `window-status-current-style` and
  `pane-active-border-style`, so a color picked with `prefix m` is lost. Check
  `tmux show-options -w -t <window>` before you run it.
- **Claude Code 2.1.332 applies a change to its hooks without a restart.** Two
  sessions that were running when `pigeon install claude` replaced
  tmux-agent-indicator's hooks reported to Pigeon from their next event.
- **TPM installs Pigeon from a local path** (measured 2026-11-26, TPM e261deb).
  Its install tries a plain `git clone` of the `@plugin` value before GitHub, so
  a path works, and it names the clone after the value's last part: `pigeon`. It
  clones with `--single-branch`, which takes whichever branch the source has
  checked out, unless the value ends in `#branch`; so a line that names a
  working copy ends in `#main`. TPM runs each plugin's `*.tmux` with its output
  thrown away, so a `pigeon.tmux` that fails says nothing, and `pigeon status`
  is the check. If the local clone fails, TPM retries
  `https://git::@github.com/<value>`, which would send the local path to GitHub.
  Those checks allowed git local paths only (`GIT_ALLOW_PROTOCOL=file`).
- **A `:` in the pattern of tmux's `s///` format modifier breaks it** (tmux 3.8,
  2026-11-26). On a private server,
  `set-option -F @h '#{s/ 123:[A-Za-z0-9]*//:@h}'` on
  ` 123:K7QX 1234:ABCD 12:ZZ99` left `@h` empty: the whole format expanded to
  nothing. With `-` as the separator, the same removal took ` 123-K7QX` alone
  and left ` 1234-ABCD` and ` 12-ZZ99`, so a hold's entries are ` PID-CODE`. The
  `-` that ends the pid is what keeps the removal of 12 off 123.
- **The hold's counter counts requests, not changes.** Bumped on an end too, a
  pane whose first request was approved while a second still waited would cancel
  the second's push as well as the first's. Bumped only on a wait, the last
  request's delivery sends for every request still held, and one that ended in
  the delay sends nothing because the hold is empty.
- **An end removes only its own entry**; dead clients' entries go at the next
  wait or transition. That keeps an end to a read and a write, and lets a test
  pin that an end can't touch another client's entry.
- **tmux 3.5a prints the newline in a `-F` format as `_`** (Alpine's 3.5a,
  2026-11-26). A three-line `list-panes` format came out as one line per pane. A
  newline in an option's value came through raw on 3.5a and 3.8. So the panes
  list reads three `list-panes`, one per free-text field.
- **`display-message -c CLIENT` expands `#{pane_id}` for its target pane, not
  for CLIENT.** A test helper first read a client's pane that way, and two tests
  failed on a client that had not moved. `list-clients -F '#{pane_id}'` gives
  each client's own pane. `#{client_width}` does come from CLIENT, which is how
  `--popup` reads the client's size.
- **Clients of one session share its current window.** In the first `--client`
  test, the pane was in the session the other client viewed, so moving one
  client moved both. The pane now sits in a third session.
- **The first popup-size test passed without the cap.** Its waits made a popup
  111 wide, which fits a 120-wide client, so removing the cap left it green. The
  mutation check showed this. The waits are now 93 characters, for a popup 145
  wide.
- **A SIGTERM sent right after `cmd &` can be lost in a bats test.** The first
  dead-client test for the panes list killed a `sleep` right after starting it,
  then waited for it. In 2 of about 27 runs the `sleep` lived on, and the test
  hung at 0% CPU in `wait`. bats sets an EXIT trap, so the test's shell catches
  SIGTERM, and a child it forks keeps that handler until it execs: the stuck
  `sleep` ignored only SIGINT and SIGQUIT, while its parent caught SIGTERM. In
  plain bash 5.3, 49 of 3000 children survived such a kill with an EXIT trap
  set, and 0 of 3000 without. The test's client now exits on its own.
- **Two tests left a `sleep 100000` running after every run**, until 2026-11-26:
  a child-agent test in `hook_claude.bats` and a hangman test in
  `hook_hangman.bats`, which each start a background job in a pane with
  `set -m`. The job's session is the pane's, but its process group is its own,
  and killing the server hangs up only the terminal's foreground group. Measured
  in a private server: the job outlived `kill-server`, reparented to init, and
  `pkill -KILL -s <pane pid>` before it ended the job. The test teardown now
  does that for every pane. After a full run, no process was left in the
  checkout, where there had been two.
