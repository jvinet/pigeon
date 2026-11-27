#!/usr/bin/env bats
# `pigeon hook hangman wait|end`: hangman's client runs it while its request
# waits on the operator. The pane holds the request in @pigeon-hold, apart
# from the agent's own state.

load helpers

setup() {
	pigeon_test_setup
	FIXTURES=$BATS_TEST_DIRNAME/fixtures/claude
	# The pane's own process stands in for a client the agent runs: it owns
	# the pane's terminal as the foreground process group.
	CLIENT=$(tmux display-message -p -t %0 '#{pane_pid}')
	CLAUDE_PID=$CLIENT
	export CLAUDE_PID
}

teardown() {
	pigeon_test_teardown
}

# hangman EVENT PID CODE [PANE]: runs `pigeon hook hangman EVENT` as hangman's
# client PID would for request CODE in PANE (default %0), and fails if it
# wrote to stdout or exited non-zero.
hangman() {
	local out rc
	out=$(HANGMAN_PID=$2 HANGMAN_REQUEST_CODE=$3 HANGMAN_REQUEST_ID=req-$3 TMUX_PANE=${4:-%0} \
		"$PIGEON" hook hangman "$1")
	rc=$?
	if [ "$rc" != 0 ] || [ -n "$out" ]; then
		printf 'pigeon hook hangman %s: exit %s, stdout: %s\n' "$1" "$rc" "$out" >&2
		return 1
	fi
}

# hook FIXTURE: a recorded Claude Code payload, for the agent in pane %0.
hook() {
	TMUX_PANE=%0 "$PIGEON" hook claude <"$FIXTURES/$1.json"
}

hold() { opt "${1:-%0}" @pigeon-hold; }
state() { opt "${1:-%0}" @pigeon-state; }

# clients FILE...: starts window w1, whose shell runs one sleep per FILE in
# its foreground group and writes each sleep's pid to that FILE, and prints
# the window's pane. The sleeps stand in for clients the agent runs at once.
# One more sleep keeps the shell, and so the pane, alive after a test kills
# them all; the shell reaps each one that dies.
clients() {
	local f script="" pane
	for f in "$@"; do
		script="$script sleep 100000 & echo \$! >$f;"
	done
	pane=$(tmux new-window -d -P -F '#{pane_id}' -t s -n w1 "bash --norc -c '$script sleep 100000 & wait'")
	for f in "$@"; do
		wait_for "client pid in $f" test -s "$f" || return 1
	done
	printf '%s\n' "$pane"
}

@test "wait: the pane holds the request, and a window nobody views gets attention" {
	pstate %0 claude running
	hangman wait "$CLIENT" K7QX
	[ "$(hold)" = " $CLIENT-K7QX" ]
	[ "$(opt %0 @pigeon-attn)" = 1 ]
	[ "$(opt %0 @pigeon-hold-seq)" = 1 ]
	# The agent's own state is untouched.
	[ "$(state)" = running ]
}

@test "wait in a window a client views: held, and no attention" {
	load_pigeon_tmux
	attach_viewer
	hangman wait "$CLIENT" K7QX
	[ "$(hold)" = " $CLIENT-K7QX" ]
	[ "$(opt %0 @pigeon-attn)" = "" ]
}

@test "end: the pane lets the request go, and keeps the agent's state" {
	pstate %0 claude running
	hangman wait "$CLIENT" K7QX
	hangman end "$CLIENT" K7QX
	[ "$(hold)" = "" ]
	[ "$(state)" = running ]
}

@test "two requests in one pane are held apart: ending one keeps the other" {
	p=$(clients "$BATS_TEST_TMPDIR/a" "$BATS_TEST_TMPDIR/b")
	a=$(cat "$BATS_TEST_TMPDIR/a")
	b=$(cat "$BATS_TEST_TMPDIR/b")
	hangman wait "$a" AAAA "$p"
	hangman wait "$b" BBBB "$p"
	[ "$(hold "$p")" = " $a-AAAA $b-BBBB" ]
	hangman end "$a" AAAA "$p"
	[ "$(hold "$p")" = " $b-BBBB" ]
	hangman end "$b" BBBB "$p"
	[ "$(hold "$p")" = "" ]
}

@test "a client whose pid begins another's ends only its own request" {
	# The entry's '-' ends the pid, so ending 12 leaves 123 alone.
	tmux set-option -p -t %0 @pigeon-hold " $CLIENT-K7QX ${CLIENT}0-ZZZZ"
	hangman end "$CLIENT" K7QX
	[ "$(hold)" = " ${CLIENT}0-ZZZZ" ]
}

@test "a repeated wait from the same client adds nothing" {
	hangman wait "$CLIENT" K7QX
	hangman wait "$CLIENT" K7QX
	[ "$(hold)" = " $CLIENT-K7QX" ]
	[ "$(opt %0 @pigeon-hold-seq)" = 1 ]
}

@test "a client that isn't the pane agent's holds nothing" {
	# Such as one an OpenCode bash tool runs: OpenCode runs tools in a service
	# that every TUI shares, whose TMUX_PANE is the pane that started it. The
	# test process stands in: it doesn't descend from the pane's agent.
	hangman wait $$ K7QX
	[ "$(hold)" = "" ]
	[ "$(opt %0 @pigeon-attn)" = "" ]
}

@test "a client that doesn't own the terminal holds the pane when the agent that runs it does" {
	# Claude Code runs each Bash command in a session of its own: the client
	# owns nothing, but the agent above it does. Here the client is a
	# background job in its own process group (set -m), under the pane's
	# shell, which owns the terminal.
	pidfile=$BATS_TEST_TMPDIR/client.pid
	p=$(tmux new-window -d -P -F '#{pane_id}' -t s -n w1 \
		"bash --norc -c 'set -m; sleep 100000 & echo \$! >$pidfile; wait'")
	wait_for "the client's pid" test -s "$pidfile"
	client=$(cat "$pidfile")
	# The client itself doesn't own the terminal, so only the walk up finds it.
	tty=$(tmux display-message -p -t "$p" '#{pane_tty}')
	run bash -c '. "$1/lib/common.sh"; . "$1/lib/state.sh"; pigeon_owns_terminal "$2" "$3"' _ \
		"$PIGEON_ROOT" "$client" "$tty"
	[ "$status" -ne 0 ]
	hangman wait "$client" K7QX "$p"
	[ "$(hold "$p")" = " $client-K7QX" ]
}

@test "a dead client's entry goes at the next event" {
	p=$(clients "$BATS_TEST_TMPDIR/a" "$BATS_TEST_TMPDIR/b")
	a=$(cat "$BATS_TEST_TMPDIR/a")
	b=$(cat "$BATS_TEST_TMPDIR/b")
	hangman wait "$a" AAAA "$p"
	# Killed before its end, as SIGKILL would.
	kill -9 "$a"
	wait_for "client $a to exit" process_gone "$a"
	hangman wait "$b" BBBB "$p"
	[ "$(hold "$p")" = " $b-BBBB" ]
}

@test "a done while the pane holds a request is not a transition; after the end it is" {
	pstate %0 claude running
	hangman wait "$CLIENT" K7QX
	n=$(opt %0 @pigeon-seq)
	pstate %0 claude done
	[ "$(state)" = running ]
	[ "$(opt %0 @pigeon-seq)" = "$n" ]
	hangman end "$CLIENT" K7QX
	pstate %0 claude done
	[ "$(state)" = done ]
}

@test "a dead client's entry holds back no done, and goes with it" {
	p=$(clients "$BATS_TEST_TMPDIR/a")
	a=$(cat "$BATS_TEST_TMPDIR/a")
	pstate "$p" claude running
	hangman wait "$a" AAAA "$p"
	kill -9 "$a"
	wait_for "client $a to exit" process_gone "$a"
	pstate "$p" claude done
	[ "$(state "$p")" = done ]
	[ "$(hold "$p")" = "" ]
}

@test "a request in a Bash call moved to the background: held until the operator decides" {
	# Recorded payloads (V8): Claude Code moves the call at its timeout, the
	# agent ends its turn, and the request still waits on the operator.
	hook user-prompt-submit
	hangman wait "$CLIENT" K7QX
	hook post-tool-use-bash-moved
	hook stop-bash-moved-running
	[ "$(state)" = running ]
	[ "$(hold)" = " $CLIENT-K7QX" ]
	hangman end "$CLIENT" K7QX
	hook user-prompt-submit-task-notification
	hook stop
	[ "$(state)" = done ]
}

@test "wait costs two tmux calls and one ps, and end two tmux calls and no ps" {
	record_tmux
	record_calls ps
	PATH="$RECORD_PATH:$PATH" hangman wait "$CLIENT" K7QX
	[ "$(tmux_calls)" -eq 2 ]
	[ "$(calls ps)" -eq 1 ]
	: >"$TMUX_CALLS"
	: >"$BATS_TEST_TMPDIR/ps-calls"
	PATH="$RECORD_PATH:$PATH" hangman end "$CLIENT" K7QX
	[ "$(tmux_calls)" -eq 2 ]
	[ "$(calls ps)" -eq 0 ]
}

@test "a usage error is logged, exits 0, prints nothing and changes nothing" {
	run env HANGMAN_PID="$CLIENT" HANGMAN_REQUEST_CODE=K7QX TMUX_PANE=%0 "$PIGEON" hook hangman
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q "one argument, wait or end, not ''" "$PIGEON_LOG"
	run env HANGMAN_PID="$CLIENT" HANGMAN_REQUEST_CODE=K7QX TMUX_PANE=%0 "$PIGEON" hook hangman start
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q "not 'start'" "$PIGEON_LOG"
	run env HANGMAN_PID="$CLIENT" HANGMAN_REQUEST_CODE=K7QX TMUX_PANE=%0 "$PIGEON" hook hangman wait extra
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q "not 'wait extra'" "$PIGEON_LOG"
	run env HANGMAN_PID=12x HANGMAN_REQUEST_CODE=K7QX TMUX_PANE=%0 "$PIGEON" hook hangman wait
	[ "$status" -eq 0 ]
	grep -q "HANGMAN_PID is not a process id: '12x'" "$PIGEON_LOG"
	run env HANGMAN_PID="$CLIENT" HANGMAN_REQUEST_CODE='K7;QX' TMUX_PANE=%0 "$PIGEON" hook hangman wait
	[ "$status" -eq 0 ]
	grep -q "HANGMAN_REQUEST_CODE is not a request code" "$PIGEON_LOG"
	[ "$(hold)" = "" ]
}

@test "with no TMUX_PANE, it exits 0 and touches nothing" {
	run env -u TMUX_PANE HANGMAN_PID="$CLIENT" HANGMAN_REQUEST_CODE=K7QX "$PIGEON" hook hangman wait
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[ "$(hold)" = "" ]
}

@test "an end for a pane that never held the request changes nothing" {
	hangman end "$CLIENT" K7QX
	[ "$(tmux show-options -p -t %0 | grep -c pigeon-hold)" -eq 0 ]
}
