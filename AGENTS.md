# AGENTS.md — pigeon

Guidance for AI coding agents (Claude Code, Cursor, Copilot, Codex, OpenCode, …)
working in this repository. This is the **cross-tool single source of truth** —
`CLAUDE.md` imports it.

## Project Overview

**Pigeon** tells you when an AI agent running in tmux changes state: running,
needs-input or done, and needs-approval while a command it sent through
hangman waits for the operator. It colors the agent's tmux tab (yellow for
needs-input, magenta for needs-approval, red for done, until you visit the
window) and shows a small marker while the agent works. While you are AFK, it
also pushes a notification to your phone through [ntfy](https://ntfy.sh). Each
notification method is a module, so a new one needs no change to the core.

It supports Claude Code, Pi, OpenCode, hax and maki, and hangman and kingpin,
which run `pigeon hook hangman` and `pigeon hook kingpin` through their `notify`
settings. hax runs no hooks:
`pigeon run hax` taps the pane's output for the state reports that hax
writes to the terminal (OSC 7501). It was written to replace
[tmux-agent-indicator](https://github.com/accessd/tmux-agent-indicator).

Bash 3.2 or newer, with jq, curl and tmux. Linux and macOS. The repository is
[github.com/jvinet/pigeon](https://github.com/jvinet/pigeon).

## Quick Reference

```bash
make test          # the bats suites; each test gets its own tmux server
make lint          # shellcheck every shell file
make test-bash32   # the suites under bash 3.2 and tmux 3.5a, in the bash:3.2 container (needs docker)
make test-pi       # the Pi extension: unit tests, then a real Pi with a faux model (needs node and pi)
make test-opencode # the OpenCode plugin against a fake TUI plugin context (needs node)
make test-maki     # the maki package: unit tests, then a real maki with a stub model (needs lua, node and maki)
make mutate        # break each rule once and check that its tests go red (needs python3, node and lua)
make check         # lint, then test
```

bats and shellcheck must be installed: `pacman -S bats shellcheck` on Arch,
`brew install bats-core shellcheck` on macOS.

## Project Structure

```
bin/pigeon                       the CLI and the release (PIGEON_VERSION); sources only the lib/ files its command needs
lib/common.sh                    the log, event mode, text cleanup, splitting a tmux reply
lib/tmux.sh                      tmux argument escaping
lib/state.sh                     pigeon state (transitions, the child-agent check) and pigeon reset
lib/status.sh                    pigeon status
lib/panes.sh                     pigeon panes: the rows status prints too, the list to pick from, the popup
lib/hooks/claude.sh              pigeon hook claude: a Claude Code payload to a state
lib/hooks/hangman.sh             pigeon hook hangman: a hangman request held while it waits on the operator
lib/hooks/hax.sh                 pigeon run hax, which execs hax with a tap on its pane, and pigeon hook hax, the tap
lib/hooks/kingpin.sh             pigeon hook kingpin: a kingpin run's state, and kingpin's exit
lib/install.sh                   pigeon install / uninstall, and the wiring checks status runs
lib/config.sh                    the KEY=value config file, parsed and never sourced
lib/afk.sh                       effective AFK (manual, detached, idle) and pigeon afk
lib/dispatch.sh                  which methods send, the detached delayed delivery, notify-test
lib/methods/ntfy.sh              the ntfy method; each file in lib/methods/ is a method
config.example                   every config key, with its default
pigeon.tmux                      the tmux entry point: look options, formats, the AFK and panes keys, visit hooks
integrations/claude/hooks.json   the hook entries pigeon install claude merges into settings.json
integrations/pi/pigeon.ts        the Pi extension; integrations/pi/test/ has its tests and a faux model
integrations/opencode/           the OpenCode TUI plugin: tui.ts (what OpenCode loads), pigeon.ts (the logic), test/
integrations/maki/               the maki package: plugin.toml (what it may do), plugin/pigeon.lua, test/ (unit tests, a stub model)
tests/*.bats                     the suites; tests/helpers.bash starts each test's tmux server
tests/fixtures/claude/           hook payloads recorded from Claude Code 2.1.332, and a settings.json
tests/fixtures/pi/settings.json  a Pi settings.json, for the install tests
tests/fixtures/hax/fake-hax.sh   hax as the tests see it: type a state into it and it prints the report
tests/mutate.py                  the mutation check behind make mutate
Makefile                         test, lint, test-bash32, test-pi, test-opencode, test-maki, mutate, check
docs/design/pigeon.md            the design, the premises measured, decisions made while building
```


## Code Conventions

- **Bash 3.2.** Every shell file runs under macOS's `/bin/bash`, because tmux
  and each harness run Pigeon with whichever `bash` comes first on their PATH.
  So: no associative arrays, `mapfile`, `${var,,}`, `$EPOCHREALTIME`,
  `$BASHPID`, `declare -g`, `${arr[-1]}`, `&>>` or `;&`. Under `set -u`, an
  empty array is "unbound" in bash 3.2: write `${a[@]+"${a[@]}"}`.
  `make test-bash32` runs the suites in bash 3.2.
- **No GNU-only flags and no `/proc`**: no `date +%N`, `stat -c`, `sed -i`,
  `readlink -f`, `grep -P`, `timeout` or `base64 -w`. `ps -o` with POSIX
  keywords works on both platforms.
- **Never break the agent.** When an agent runs Pigeon, Pigeon writes nothing
  to stdout (Claude Code adds a `UserPromptSubmit` or `SessionStart` hook's
  stdout to the model's context), always exits 0, and logs errors to a file.
- **tmux commands always name their target** with `-t`. Hooks run outside any
  client, so "the current pane" is whatever tmux guesses.
- **tmux has traps, each measured on 3.8 and 3.5a** (the design doc has the
  evidence):
  - `display-message -t %N` succeeds for a pane that doesn't exist and expands
    the format with no pane. To check that a pane exists, compare the
    `#{pane_id}` it returns.
  - An argument that ends in `;` ends the tmux command, and the `;` is
    dropped. `pigeon_tmux_value` escapes free text before it reaches tmux.
  - tmux 3.5a prints a control character in `display-message` output as an
    octal escape, so a reply uses the printable separator `|`, with its one
    free-text field last (`pigeon_fields`).
  - Setting an option redraws every client's status line, so no
    `refresh-client` is needed.
  - tmux 3.5a prints a newline in a `-F` format as `_`, so a reply with more
    than one free-text field takes one `list-panes` per field, chained with
    `\;` in one call (`pigeon_panes_read`).
  - A pane id names no session. `list-panes -a` lists a pane once for each
    session that has its window (each session of a group, each session a
    window is linked into), and `switch-client -t %N` takes the one with the
    latest activity, which can be another client's (V20). The panes list keeps
    one row per pane, and Enter targets `$S:@W.%N`.
  - A command run in a popup can't tell which client shows it: tmux's
    "current client" there is the one with the latest input (V10).
    `display-popup` expands neither its command nor its `-e` values, so the
    panes key passes `#{client_name}` through `run-shell`, which does.
  - `display-message -c CLIENT` expands `#{pane_id}` for its target pane, not
    for CLIENT. `list-clients -F '#{pane_id}'` gives each client's pane.
  - tmux refuses a popup larger than its client ("width too large").
  - A `pipe-pane` command runs with the server's startup environment: no
    `TMUX`, no `TMUX_PANE`, and no global or session variable (V14). The hax
    launcher passes the tap what it needs.
  - A `pipe-pane` command goes through strftime, then format expansion, so a
    `%` in it must be `%%` and a `#` must be `##` (V17). A pane id is `%N`:
    on musl, tmux 3.5a ran nothing for a command holding `'%0'`.
  - `pipe-pane -o` with a pipe open closes that pipe and opens none, tmux's
    toggle, so it guards nothing: read `#{pane_pipe}` first.
  - tmux keeps an OSC it doesn't know, such as hax's 7501, from its formats,
    its hooks and the outer terminal (V12, 3.8). `pipe-pane -O` still sees it.
- **The hot path is one tmux call.** `PostToolUse` repeats `running` after
  every tool call, so a repeated state costs one read and no write, and a
  transition costs one read and one write. Tests count the calls, and check
  that the hot path runs no `ps`. Every synchronous call must stay under
  50 ms (V7 in the design doc has the measurements).
- **A child agent's events are dropped.** A `claude -p` or `pi -p` that the
  pane's agent starts inherits `TMUX_PANE`. An event counts only when the
  agent's process (`CLAUDE_PID` for Claude Code; `--pid`, which a shim passes)
  owns the pane's terminal as its foreground group (`pigeon_owns_terminal`).
- **A hangman request is a hold, not a state.** `@pigeon-hold` lists the
  pane's waiting requests as ` PID-CODE` entries, apart from `@pigeon-state`,
  because a request outlives the Bash call that sent it. Entries are appended
  and removed inside tmux (`set-option -a`, `#{s/…//:…}`), never rewritten
  from a read, so two at once can't lose each other; never put a `:` in an
  `s///` pattern, which blanks the value. A request counts only when its
  client descends from the pane's agent (`pigeon_pane_owns_pid`), and only
  while its client runs (`kill -0`).
- **hax is followed through its output.** `pigeon run hax` opens a
  `pipe-pane` tap, then execs hax: the window keeps hax's name, the job its
  signals, and hax the launcher's pid, which the tap and `@pigeon-tap` already
  have. A pipe that only hax holds (fd 7) tells a watcher when hax has
  exited, and the watcher closes the tap if `@pigeon-tap` still names that
  hax. The tap acts only on `ESC ] 7501 ;` records, never on words, and
  passes `--pid` for every state but off, which can arrive after hax has
  handed the terminal back.
- **maki's status comes once per frame, and its turn events as they happen.** A
  whole turn can fit in one frame, and a status can count a background command
  before maki reports it as a task (V22), so
  `integrations/maki/plugin/pigeon.lua` works the pane's state out again after
  each event, from what it has noted of every session, and calls Pigeon only on
  a change, or after you stopped a task, when Pigeon may have dropped the last
  call. A command the model started in the background may be a server, so it
  holds back no done, as for Claude Code (V8): the package knows one by its
  `ToolDone`, which comes first, with the input as the model wrote it, in any
  shape that maki takes except JSON so broken that maki has to mend it. A call
  you moved there holds one back until you say something more. A subagent always
  holds one back; one that ran in the turn until you moved it is the only task
  that maki reports with no `plugin`.
- **What maki has no event for is in its history** (V26). An Esc beside a
  background task, a message typed while a turn runs, and a turn started with
  only an image fire nothing that says so. The package reads
  `maki.session.messages` for them. Many messages there have the role `user`
  and are not the user's: a tool's results (with images), a task's result, a
  nudge, the question that a compaction's summary answers. `TurnStart` comes
  before the message lands, so the history may still end in the last turn's Esc:
  only one newer than the turn's start counts. And a compaction or a rewind
  replaces the history, so the package also looks in those it replaced
  (`maki.session.windows`), which maki reads from disk.
- **OpenCode and maki are wired by a symlink**, through the `pigeon_link_*`
  functions in `lib/install.sh`. A link is Pigeon's when it leads to some
  checkout's `integrations/NAME`; anything else in its place is left alone.
- **kingpin reports its run, and its workers stay child agents.** kingpin's
  `notify` runs `pigeon hook kingpin <event>` from the pane it runs in, and an
  event counts only when `KINGPIN_PID` owns the pane's terminal. Its headless
  workers' own events stay dropped (each has a process group of its own); a
  `/takeover` session is in kingpin's group, so its events count. `exit` keeps
  a done that nobody has seen, because kingpin's console exits as its run ends.
- **Harness configs are edited through `pigeon_rewrite_json`.** It saves a copy
  first, writes a temp file beside the target, checks that jq parses it, and
  replaces the file in one step. Uninstall removes exactly what install
  added, and a test checks the round trip under `jq -S`.
- **A push never carries the prompt or the agent's output.** The Claude hook's
  jq program reads only the event, tool, notification type, error type,
  question header and background task ids (the one a timed-out Bash call was
  moved to, and the ones a `Stop` lists as running). A push says where the
  agent is and what it waits on.
- **A push never runs in the hook.** Dispatch starts a detached background
  process (its own process group, no SIGHUP, none of the hook's pipes), which
  waits out the settle delay and sends only if `@pigeon-seq` is unchanged
  and AFK still holds. Tests check that the hook's stdout reaches EOF while
  the delivery waits, and that the delivery outlives the hook's process
  group.
- **A method is a module** in `lib/methods/NAME.sh` (`pigeon_NAME_condition`,
  `_wants`, `_delay`, `_send`; `ntfy.sh` documents the interface). Adding one
  needs no change to the core.
- **The config file is parsed, never sourced.** A `#` that follows whitespace,
  including the whitespace after `=`, starts a comment, as in the shell: the
  first parser cut read `config.example`'s `NTFY_TOPIC=   # required...` as a
  topic named after the comment.
- **Secrets never reach argv**, where `ps` shows them: curl reads the ntfy token
  or password from a file descriptor. The config file is parsed, never sourced.
- shellcheck clean (`.shellcheckrc` sets the source paths). A `disable`
  directive carries its reason on the same line.
- Tabs indent shell and TypeScript (`.editorconfig`).
- en-US spelling. Conventional-commit messages, no AI co-author trailers.

## Testing

- bats-core. Each test starts its own tmux server
  (`tmux -L pigeon-test-<id> -f /dev/null`) and kills it on teardown, so a test
  never touches your tmux server.
- 🚨 **This repo is usually worked on from inside tmux.** An agent's shell
  inherits `TMUX` and `TMUX_PANE`, so running `bin/pigeon` by hand changes the
  tabs of the tmux you are working in. Tests set both to their own server's
  values.
- **Your machine may run Pigeon from a TPM clone of this repo,**
  `~/.tmux/plugins/pigeon`, which tracks committed `main` (see *If you work on
  Pigeon* in the README). tmux and every harness then use it, and `pigeon` on
  PATH links to it. An edit here reaches the live agents only after a commit
  and `<prefix> U`, and `bin/pigeon status` from here reports that tmux loaded
  another checkout, as expected.
- Deterministic: wait for a state (a file appearing, a line in a log, a FIFO
  opening), never for an interval. A deadline may bound a wait so a broken
  build fails rather than hangs; it never decides a verdict.
- `tests/hook_hax.bats` feeds the tap bytes through a FIFO, and runs the
  launcher from an interactive bash in a pane, with
  `tests/fixtures/hax/fake-hax.sh` as hax (`PIGEON_HAX`): type a state into
  it and it prints the report. A pane starts with the test server's
  environment, which has no `PIGEON_DEBUG` (setup sets it after the server
  starts), so the launch passes it.
- A test is evidence only if it fails when the rule it pins is broken.
  `make mutate` breaks each rule listed in `tests/mutate.py` once and fails if
  its tests still pass. Add a mutation with each new rule.
- `tests/helpers.bash` has what the suites share: `attach_viewer` attaches a
  real client inside a second private server, so the status line is really
  drawn (`viewer_shows`, `viewer_press`); `record_tmux` counts tmux calls;
  `kill_test_server` waits for the server's process to exit, because
  `tmux kill-server` returns before it does.
- `pigeon_test_teardown` kills every process in each pane's session before
  it kills the server. Killing the server hangs up only a terminal's
  foreground group, so a background job in a group of its own (`set -m`)
  outlived its test. Start what a test needs in a pane, and teardown ends it.
- `tests/panes.bats` runs the panes list on a real terminal, a pane of the
  test's server, and sends it keys with `send-keys`, which no client sees as
  input. The popup tests attach real clients (`attach_second_viewer` adds a
  second) and type into them. The selected row is the one drawn in reverse
  video (`selected`).
- `wait_for` runs its command inside a function, so `$1` in an `eval` there
  is `wait_for`'s own. Pass values to a helper as arguments instead.
- A SIGTERM sent right after `cmd &` can be lost. bats's EXIT trap makes the
  test's shell catch SIGTERM, and the forked child keeps that handler until
  it execs. In plain bash 5.3 with an EXIT trap, 49 of 3000 children survived
  such a kill. For a dead pid, start a process that exits on its own; to stop
  one, use `kill -9` and wait for it to go.
- bats does not fail a test on a negated command (`! cmd`). Assert with
  `[ ... ]`, or a helper such as `viewer_lacks`. shellcheck flags it in
  `.bats` files (SC2314).
- `tests/fixtures/claude/` holds payloads recorded from Claude Code 2.1.332,
  with paths and ids replaced. Those named `constructed-*` (`StopFailure`, the
  MCP elicitations) couldn't be triggered on demand; they follow the schema in
  2.1.332's own source. Record a new payload rather than write one by hand
  when the event can be triggered.
- `tests/hook_claude.bats` uses the pane's own process as `CLAUDE_PID`: it
  owns the pane's terminal, as the interactive agent would.
- **No test reaches a server.** `stub_curl` records each request (argv, the
  headers it reads, the body), and `pigeon_test_setup` points `PIGEON_CONFIG`
  and `XDG_CONFIG_HOME` into the test's own directory, so your real config
  can't send a real push. `stub_sleep` holds a delivery in its settle delay
  until `release_sleep`, so a test decides when the delay ends.
- **No test reads your real settings.** `pigeon_test_setup` also gives each
  test its own `HOME`, so `pigeon status` in a test never reads your Claude
  Code or Pi settings. Until 2026-11-26 it read them, and a status test passed
  only while the machine's own harnesses ran the checkout under test: moving
  them to a TPM clone turned it red.
- A test that expects no push waits for the delivery's logged decision
  (`PIGEON_DEBUG=1`, `logged`), never for time to pass.
- A FIFO write blocks until a reader opens it, so a stub that dies would hang
  the test. Both ends of the stub sleep's FIFO open it read-write, which never
  blocks, and each waits for a marker the other leaves.
- `make test-bash32` runs the suites under bash 3.2.57 and Alpine's tmux 3.5a,
  the oldest tmux they have passed on. The image names its Alpine release,
  because `bash:3.2` moves to each new one: by 2026-12-22 it had tmux 3.8a.
- The Pi extension's tests are Node, after hangman's: `unit.mjs` runs the
  extension against a fake Pi API (Node runs the `.ts` directly), and `run.mjs`
  runs a real Pi in RPC mode with the faux model in `faux.ts` and a stub
  `pigeon` that records each call (`PIGEON_BIN`). An extension test that
  waits on the stub's record polls a file; it never sleeps a fixed time.
- `tests/mutate.py` takes a list as a mutation's test: a command, red when it
  fails. That is how the Pi, OpenCode and maki shims' rules are checked.
- The OpenCode plugin keeps its logic in `pigeon.ts`, which imports nothing
  from OpenCode, so `integrations/opencode/test/unit.mjs` runs it in Node
  against a fake context. It runs with `--preserve-symlinks`, so a test that
  imports the plugin through a symlink sees the link's path, as OpenCode's
  loader may.
- **OpenCode's plugins run in a background service that every TUI shares.**
  Running `opencode` starts it if it isn't running, with your shell's
  environment. Probe with `opencode --standalone` (a private server), and a
  private `XDG_CONFIG_HOME` for plugins, so nothing reaches the shared
  service or your config.
- **The maki package keeps to what Lua 5.2 and Luau share**, so
  `integrations/maki/test/unit.lua` runs it in plain `lua` against a fake maki
  that fires events in the order the real one does (V22). A rule about that
  order belongs there: the real maki breaks it only on a busy machine.
- `integrations/maki/test/run.mjs` runs the real maki in panes of a private tmux
  server, with private HOME and XDG directories and a stub model in its own
  process. A case compares every change of the pane's state, read from Pigeon's
  debug log, so a wrong state that lasts a moment still fails it. `MAKI_BIN`
  names another maki. After a change to how the package handles events, run
  many at once (20 is what showed the lost done).

## Documentation

`docs/README.md` indexes the docs. `docs/design/pigeon.md` is the design: the
states, where state lives, the formats, dispatch, the harness mappings, the
premises measured before building on them, and the decisions made while
building. When a change makes a doc stale, update it in the same commit.
