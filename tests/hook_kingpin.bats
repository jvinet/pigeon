#!/usr/bin/env bats
# `pigeon hook kingpin <event>`: kingpin runs it, as the notify command in its
# config, each time a run changes in a way its person would want to know, and
# once more as it exits.

load helpers

setup() {
	pigeon_test_setup
	# The pane's own process stands in for kingpin: it owns the pane's
	# terminal as the foreground process group, as kingpin in a pane does.
	KINGPIN=$(tmux display-message -p -t %0 '#{pane_pid}')
}

teardown() {
	pigeon_test_teardown
}

# kingpin EVENT [VAR=VALUE...]: runs `pigeon hook kingpin EVENT` as kingpin
# does in pane %0, with every variable kingpin sets, empty unless given, and
# fails if it wrote to stdout or exited non-zero.
kingpin() {
	local event=$1 out rc
	shift
	out=$(env KINGPIN_PID="$KINGPIN" KINGPIN_RUN=r-1 KINGPIN_QUESTIONS= KINGPIN_PAUSED_ROLE= \
		KINGPIN_REASON= KINGPIN_READY= TMUX_PANE=%0 "$@" "$PIGEON" hook kingpin "$event")
	rc=$?
	if [ "$rc" != 0 ] || [ -n "$out" ]; then
		printf 'pigeon hook kingpin %s: exit %s, stdout: %s\n' "$event" "$rc" "$out" >&2
		return 1
	fi
}

state() { opt %0 @pigeon-state; }
agent() { opt %0 @pigeon-agent; }
wait_text() { opt %0 @pigeon-wait; }
attn() { opt %0 @pigeon-attn; }

# seen: the window's attention goes, as a visit to it clears it.
seen() {
	tmux set-option -wu -t "$(window_of %0)" @pigeon-attn
}

@test "running: the pane runs, as kingpin's" {
	kingpin running
	[ "$(state)" = running ]
	[ "$(agent)" = kingpin ]
	[ "$(attn)" = "" ]
}

@test "questions: needs-input, waiting on how many, and a window nobody views gets attention" {
	kingpin running
	kingpin questions KINGPIN_QUESTIONS=2
	[ "$(state)" = needs-input ]
	[ "$(wait_text)" = "2 questions" ]
	[ "$(attn)" = 1 ]
	seen
	kingpin running
	kingpin questions KINGPIN_QUESTIONS=1
	[ "$(wait_text)" = "1 question" ]
	kingpin questions KINGPIN_QUESTIONS=x
	[ "$(wait_text)" = questions ]
}

@test "paused: needs-input, waiting on the stopped turn's role" {
	kingpin running
	kingpin paused KINGPIN_PAUSED_ROLE=sidekick
	[ "$(state)" = needs-input ]
	[ "$(wait_text)" = "sidekick's turn stopped" ]
	kingpin paused
	[ "$(wait_text)" = "turn stopped" ]
}

@test "stopped: done, stopped on the reason" {
	kingpin running
	kingpin stopped KINGPIN_REASON='--max-rounds is 3, and round 3 still has blocking findings'
	[ "$(state)" = done ]
	[ "$(wait_text)" = "--max-rounds is 3, and round 3 still has blocking findings" ]
	[ "$(attn)" = 1 ]
}

@test "ended: done when ready to merge, stopped on the reason when not" {
	kingpin running
	kingpin ended KINGPIN_REASON='ready to merge: https://github.com/o/r/pull/1, round 1' KINGPIN_READY=true
	[ "$(state)" = done ]
	[ "$(wait_text)" = "" ]
	kingpin running
	kingpin ended KINGPIN_REASON='canceled by a person' KINGPIN_READY=false
	[ "$(state)" = done ]
	[ "$(wait_text)" = "canceled by a person" ]
}

@test "a reason's control characters are spaces, and it keeps 100 characters" {
	long=$(printf 'x%.0s' $(seq 1 150))
	kingpin stopped KINGPIN_REASON="$(printf 'two\033[31mlines\nhere')"
	[ "$(wait_text)" = "two [31mlines here" ]
	kingpin stopped KINGPIN_REASON="$long"
	[ "$(wait_text)" = "${long:0:100}" ]
}

@test "exit: the pane goes off once its done was seen" {
	kingpin running
	kingpin ended KINGPIN_REASON=ready KINGPIN_READY=true
	seen
	kingpin exit
	[ "$(state)" = "" ]
	[ "$(agent)" = "" ]
}

@test "exit keeps a done nobody has seen, for the tab to stay red" {
	kingpin running
	kingpin stopped KINGPIN_REASON='checks still pending'
	kingpin exit
	[ "$(state)" = done ]
	[ "$(attn)" = 1 ]
}

@test "exit while the run works or waits: off" {
	kingpin running
	kingpin exit
	[ "$(state)" = "" ]
	kingpin questions KINGPIN_QUESTIONS=1
	kingpin exit
	[ "$(state)" = "" ]
}

@test "exit leaves another agent's state alone" {
	pstate %0 claude running
	kingpin exit
	[ "$(state)" = running ]
	[ "$(agent)" = claude ]
}

@test "a kingpin that doesn't own the pane's terminal changes nothing" {
	# Such as a kingpin an agent runs in its Bash tool, which inherits the
	# agent's TMUX_PANE. The test process stands in: it owns no terminal.
	kingpin running KINGPIN_PID=$$
	[ "$(state)" = "" ]
	kingpin running
	kingpin exit KINGPIN_PID=$$
	[ "$(state)" = running ]
	pstate %0 claude running
	kingpin stopped KINGPIN_PID=$$ KINGPIN_REASON=x
	[ "$(state)" = running ]
	[ "$(agent)" = claude ]
}

@test "a usage error is logged, exits 0, prints nothing and changes nothing" {
	run env KINGPIN_PID="$KINGPIN" TMUX_PANE=%0 "$PIGEON" hook kingpin
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q "one argument, the event, not ''" "$PIGEON_LOG"
	run env KINGPIN_PID="$KINGPIN" TMUX_PANE=%0 "$PIGEON" hook kingpin running extra
	[ "$status" -eq 0 ]
	grep -q "not 'running extra'" "$PIGEON_LOG"
	run env KINGPIN_PID="$KINGPIN" TMUX_PANE=%0 "$PIGEON" hook kingpin started
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q "unknown event 'started'" "$PIGEON_LOG"
	run env KINGPIN_PID=12x TMUX_PANE=%0 "$PIGEON" hook kingpin running
	[ "$status" -eq 0 ]
	grep -q "KINGPIN_PID is not a process id: '12x'" "$PIGEON_LOG"
	run env -u KINGPIN_PID TMUX_PANE=%0 "$PIGEON" hook kingpin running
	[ "$status" -eq 0 ]
	grep -q "KINGPIN_PID is not a process id: ''" "$PIGEON_LOG"
	[ "$(state)" = "" ]
}

@test "with no TMUX_PANE, it exits 0 and touches nothing" {
	run env -u TMUX_PANE KINGPIN_PID="$KINGPIN" "$PIGEON" hook kingpin running
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[ "$(state)" = "" ]
	run env -u TMUX_PANE KINGPIN_PID="$KINGPIN" "$PIGEON" hook kingpin exit
	[ "$status" -eq 0 ]
	[ -z "$output" ]
}

@test "a repeated running costs one tmux call and no ps; exit costs no ps when it keeps the done" {
	kingpin running
	record_tmux
	record_calls ps
	PATH="$RECORD_PATH:$PATH" kingpin running
	[ "$(tmux_calls)" -eq 1 ]
	[ "$(calls ps)" -eq 0 ]
	kingpin stopped KINGPIN_REASON=x
	: >"$TMUX_CALLS"
	: >"$BATS_TEST_TMPDIR/ps-calls"
	PATH="$RECORD_PATH:$PATH" kingpin exit
	[ "$(tmux_calls)" -eq 1 ]
	[ "$(calls ps)" -eq 0 ]
	[ "$(state)" = done ]
}

@test "questions while AFK push 'kingpin needs input', and a stop 'kingpin stopped: <reason>'" {
	stub_curl
	write_config 'NTFY_TOPIC=pigeon-test-topic' 'NTFY_DELAY=0'
	tmux set-option -g @pigeon-afk 1
	PATH="$STUB_BIN:$PATH" kingpin running
	PATH="$STUB_BIN:$PATH" kingpin questions KINGPIN_QUESTIONS=2
	wait_for "the push" curl_done 1
	[ "$(body 1 .title)" = 'kingpin needs input' ]
	[ "$(body 1 .message)" = 's:0 w0 · demo-project/ · 2 questions' ]
	PATH="$STUB_BIN:$PATH" kingpin stopped KINGPIN_REASON='checks still fail after 2 fixes'
	wait_for "the second push" curl_done 2
	[ "$(body 2 .title)" = 'kingpin stopped: checks still fail after 2 fixes' ]
	PATH="$STUB_BIN:$PATH" kingpin running
	PATH="$STUB_BIN:$PATH" kingpin ended KINGPIN_REASON=ready KINGPIN_READY=true
	wait_for "the third push" curl_done 3
	[ "$(body 3 .title)" = 'kingpin is done' ]
}
