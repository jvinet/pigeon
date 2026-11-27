#!/usr/bin/env bats
# `pigeon hook claude`: Claude Code hook payloads, recorded from Claude Code
# 2.1.332 in tests/fixtures/claude/, mapped to states. The constructed-*
# payloads couldn't be triggered on demand, and follow 2.1.332's own schema.

load helpers

setup() {
	pigeon_test_setup
	FIXTURES=$BATS_TEST_DIRNAME/fixtures/claude
	# The pane's own process stands in for the interactive claude: it owns
	# the pane's terminal as the foreground process group.
	CLAUDE_PID=$(tmux display-message -p -t %0 '#{pane_pid}')
	export CLAUDE_PID
}

teardown() {
	pigeon_test_teardown
}

# hook FIXTURE: runs `pigeon hook claude` on a recorded payload, as Claude
# Code would for the agent in pane %0, and fails if it wrote to stdout or
# exited non-zero.
hook() {
	local out rc
	out=$(TMUX_PANE=%0 "$PIGEON" hook claude <"$FIXTURES/$1.json")
	rc=$?
	if [ "$rc" != 0 ] || [ -n "$out" ]; then
		printf 'pigeon hook claude <%s: exit %s, stdout: %s\n' "$1" "$rc" "$out" >&2
		return 1
	fi
}

state() { opt %0 @pigeon-state; }
wait_text() { opt %0 @pigeon-wait; }
seq() { opt %0 @pigeon-seq; }

@test "SessionStart clears a state left from before" {
	pstate %0 claude done
	hook session-start
	[ "$(state)" = "" ]
}

@test "UserPromptSubmit: running" {
	hook user-prompt-submit
	[ "$(state)" = running ]
	[ "$(opt %0 @pigeon-agent)" = claude ]
}

@test "AskUserQuestion: needs-input, waiting on the question's header" {
	hook user-prompt-submit
	hook pre-tool-use-ask-user-question
	[ "$(state)" = needs-input ]
	[ "$(wait_text)" = 'question: Color' ]
}

@test "AskUserQuestion's PermissionRequest and the permission_prompt fallback are no new transition" {
	hook user-prompt-submit
	hook pre-tool-use-ask-user-question
	n=$(seq)
	hook permission-request-ask-user-question
	hook notification-permission-prompt
	[ "$(seq)" = "$n" ]
	[ "$(wait_text)" = 'question: Color' ]
}

@test "ExitPlanMode: needs-input, waiting on plan approval, and its PermissionRequest repeats it" {
	hook user-prompt-submit
	hook pre-tool-use-exit-plan-mode
	[ "$(state)" = needs-input ]
	[ "$(wait_text)" = 'plan approval' ]
	n=$(seq)
	hook permission-request-exit-plan-mode
	[ "$(seq)" = "$n" ]
}

@test "answering: PostToolUse and PostToolUseFailure mean running again" {
	hook pre-tool-use-ask-user-question
	hook post-tool-use-ask-user-question
	[ "$(state)" = running ]
	[ "$(wait_text)" = "" ]
	hook permission-request-write
	hook post-tool-use-failure-bash
	[ "$(state)" = running ]
}

@test "PermissionRequest for any other tool waits on that tool's permission" {
	hook user-prompt-submit
	hook permission-request-write
	[ "$(state)" = needs-input ]
	[ "$(wait_text)" = 'Write permission' ]
}

@test "PreToolUse for any other tool changes nothing" {
	hook user-prompt-submit
	n=$(seq)
	hook pre-tool-use-write
	[ "$(state)" = running ]
	[ "$(seq)" = "$n" ]
}

@test "permission_prompt alone waits on 'permission'" {
	# A sandboxed command's network request fires only this notification.
	hook user-prompt-submit
	hook notification-permission-prompt
	[ "$(state)" = needs-input ]
	[ "$(wait_text)" = permission ]
}

@test "an MCP elicitation, as a dialog or a URL: needs-input, waiting on MCP input" {
	hook user-prompt-submit
	hook constructed-notification-elicitation-dialog
	[ "$(state)" = needs-input ]
	[ "$(wait_text)" = 'MCP input' ]
	hook post-tool-use-write
	hook constructed-notification-elicitation-url-dialog
	[ "$(wait_text)" = 'MCP input' ]
}

@test "idle_prompt clears a running that Esc left behind" {
	hook user-prompt-submit
	hook notification-idle-prompt
	[ "$(state)" = "" ]
}

@test "idle_prompt clears a needs-input that Esc left behind" {
	# Esc after approving a command fires no event at all.
	hook user-prompt-submit
	hook permission-request-write
	hook notification-idle-prompt
	[ "$(state)" = "" ]
}

@test "idle_prompt leaves a done for you to visit" {
	hook user-prompt-submit
	hook stop
	hook notification-idle-prompt
	[ "$(state)" = done ]
}

@test "Stop: done, waiting on nothing" {
	hook user-prompt-submit
	hook stop
	[ "$(state)" = done ]
	[ "$(wait_text)" = "" ]
}

@test "StopFailure: done, with the error type, and nothing of the assistant's message" {
	hook user-prompt-submit
	hook constructed-stop-failure-rate-limit
	[ "$(state)" = done ]
	[ "$(wait_text)" = rate_limit ]
	[[ $(tmux show-options -p -t %0) != *Partial* ]]
}

@test "a Bash call moved to the background at its timeout: the Stop while it runs is not done" {
	# Recorded: the PostToolUse names the task and its timeout, the agent ends
	# its turn while the task runs, and Claude Code wakes it when the task ends.
	hook user-prompt-submit
	hook post-tool-use-bash-moved
	[ "$(opt %0 @pigeon-bg)" = ' bax4nwmsk' ]
	n=$(seq)
	hook stop-bash-moved-running
	[ "$(state)" = running ]
	[ "$(seq)" = "$n" ]
	[ "$(opt %0 @pigeon-attn)" = "" ]
	hook user-prompt-submit-task-notification
	hook stop
	[ "$(state)" = done ]
}

@test "a Bash call the agent ran in the background itself: its Stop is done, as a server's must be" {
	hook user-prompt-submit
	hook post-tool-use-bash-background
	[ "$(opt %0 @pigeon-bg)" = "" ]
	hook stop-bash-background-running
	[ "$(state)" = done ]
}

@test "a moved task that has ended holds back no Stop, and leaves the record" {
	hook user-prompt-submit
	hook post-tool-use-bash-moved
	# This Stop's only running task is another one, so bax4nwmsk has ended.
	hook stop-bash-background-running
	[ "$(state)" = done ]
	[ "$(opt %0 @pigeon-bg)" = "" ]
}

@test "a PostToolUse that moved nothing still costs one tmux call" {
	hook user-prompt-submit
	record_tmux
	PATH="$RECORD_PATH:$PATH" hook post-tool-use-bash-background
	[ "$(tmux_calls)" -eq 1 ]
	# A Stop with no background task running reads no record.
	: >"$TMUX_CALLS"
	PATH="$RECORD_PATH:$PATH" hook stop
	[ "$(state)" = done ]
	[ "$(grep -c pigeon-bg "$TMUX_CALLS")" -eq 0 ]
}

@test "SessionEnd: off" {
	hook user-prompt-submit
	hook session-end
	[ "$(state)" = "" ]
}

@test "an event Pigeon doesn't map changes nothing" {
	hook user-prompt-submit
	n=$(seq)
	hook subagent-stop
	[ "$(state)" = running ]
	[ "$(seq)" = "$n" ]
}

@test "the recorded session, replayed in order, takes the states the mapping says" {
	hook session-start
	hook user-prompt-submit
	[ "$(state)" = running ]
	hook pre-tool-use-ask-user-question
	hook permission-request-ask-user-question
	hook notification-permission-prompt
	[ "$(state)" = needs-input ]
	hook post-tool-use-ask-user-question
	[ "$(state)" = running ]
	hook stop
	[ "$(state)" = done ]
	# off to running, needs-input, running, done: four transitions.
	[ "$(seq)" = 4 ]
}

@test "no payload writes to stdout, and each exits 0" {
	# Claude Code adds a UserPromptSubmit or SessionStart hook's stdout to the
	# model's context.
	for f in "$FIXTURES"/*.json; do
		name=${f##*/}
		hook "${name%.json}"
	done
}

@test "a child agent's events change nothing" {
	# A `claude -p` the pane's agent started inherits TMUX_PANE, but has no
	# terminal. The test process stands in: it doesn't own the pane's.
	hook user-prompt-submit
	n=$(seq)
	CLAUDE_PID=$$ hook stop
	[ "$(state)" = running ]
	[ "$(seq)" = "$n" ]
}

@test "an agent in the foreground of another terminal changes nothing" {
	# Such as one in a terminal launched from tmux, which inherits TMUX_PANE.
	# The pane in w1 owns its own terminal, not %0's.
	other=$(new_window w1)
	hook user-prompt-submit
	CLAUDE_PID=$(tmux display-message -p -t "$other" '#{pane_pid}') hook stop
	[ "$(state)" = running ]
}

@test "a background job on the pane's own terminal changes nothing" {
	# Such as `claude -p ... &` typed in the pane: the pane's terminal, but
	# not its foreground group. set -m gives the job its own group.
	pidfile=$BATS_TEST_TMPDIR/bg.pid
	p=$(tmux new-window -d -P -F '#{pane_id}' -t s -n w1 \
		"bash --norc -c 'set -m; sleep 100000 & echo \$! >$pidfile; wait'")
	wait_for "the background job's pid" test -s "$pidfile"
	# The pane's shell is its foreground: its event counts.
	CLAUDE_PID=$(tmux display-message -p -t "$p" '#{pane_pid}') TMUX_PANE=$p \
		"$PIGEON" hook claude <"$FIXTURES/user-prompt-submit.json"
	[ "$(opt "$p" @pigeon-state)" = running ]
	# The background job's does not.
	CLAUDE_PID=$(cat "$pidfile") TMUX_PANE=$p "$PIGEON" hook claude <"$FIXTURES/stop.json"
	[ "$(opt "$p" @pigeon-state)" = running ]
}

@test "the child check runs only for a transition, so the hot path runs no ps" {
	hook user-prompt-submit
	record_calls ps
	PATH="$RECORD_PATH:$PATH" hook post-tool-use-write
	[ "$(calls ps)" -eq 0 ]
	PATH="$RECORD_PATH:$PATH" hook stop
	[ "$(calls ps)" -eq 1 ]
	[ "$(state)" = done ]
}

@test "input that isn't a payload is logged; nothing changes" {
	run env TMUX_PANE=%0 "$PIGEON" hook claude <<<'not json'
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q 'stdin was not a hook payload' "$PIGEON_LOG"
	run env TMUX_PANE=%0 "$PIGEON" hook claude <<<'{"session_id": "x"}'
	[ "$status" -eq 0 ]
	grep -q 'names no hook_event_name' "$PIGEON_LOG"
	[ "$(state)" = "" ]
}

@test "without jq, the event is logged and nothing else happens" {
	mkdir -p "$BATS_TEST_TMPDIR/nojq"
	for tool in bash env tmux ps date mkdir wc mv; do
		ln -s "$(command -v "$tool")" "$BATS_TEST_TMPDIR/nojq/$tool"
	done
	run env TMUX_PANE=%0 PATH="$BATS_TEST_TMPDIR/nojq" "$PIGEON" hook claude <"$FIXTURES/stop.json"
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q 'jq is not installed' "$PIGEON_LOG"
	[ "$(state)" = "" ]
}

@test "an unknown harness is logged, exits 0 and prints nothing" {
	run env TMUX_PANE=%0 "$PIGEON" hook codex <"$FIXTURES/stop.json"
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q 'unknown harness: codex' "$PIGEON_LOG"
}
