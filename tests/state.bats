#!/usr/bin/env bats
# `pigeon state`: the pane's options, transitions, attention, and the event
# mode rules (no stdout, exit 0, errors only in the log).

load helpers

setup() {
	pigeon_test_setup
}

teardown() {
	pigeon_test_teardown
}

@test "a transition writes the pane's state and agent" {
	pstate %0 claude running
	[ "$(opt %0 @pigeon-state)" = running ]
	[ "$(opt %0 @pigeon-agent)" = claude ]
	[ "$(opt %0 @pigeon-wait)" = "" ]
}

@test "needs-input carries what it waits on" {
	pstate %0 claude needs-input --wait 'Bash permission'
	[ "$(opt %0 @pigeon-state)" = needs-input ]
	[ "$(opt %0 @pigeon-wait)" = 'Bash permission' ]
}

@test "done carries the error it stopped on, and a plain done carries none" {
	pstate %0 claude done --error rate_limit
	[ "$(opt %0 @pigeon-state)" = done ]
	[ "$(opt %0 @pigeon-wait)" = rate_limit ]
	pstate %0 claude running
	pstate %0 claude done
	[ "$(opt %0 @pigeon-wait)" = "" ]
}

@test "running and off carry no wait, even when given one" {
	pstate %0 claude needs-input --wait 'Bash permission'
	pstate %0 claude running --wait ignored
	[ "$(opt %0 @pigeon-wait)" = "" ]
}

@test "each transition bumps the counter" {
	pstate %0 claude running
	[ "$(opt %0 @pigeon-seq)" = 1 ]
	pstate %0 claude needs-input --wait x
	[ "$(opt %0 @pigeon-seq)" = 2 ]
	pstate %0 claude done
	[ "$(opt %0 @pigeon-seq)" = 3 ]
	pstate %0 claude off
	[ "$(opt %0 @pigeon-seq)" = 4 ]
}

@test "repeating the state, agent and wait is not a transition" {
	pstate %0 claude running
	pstate %0 claude running
	pstate %0 claude running
	[ "$(opt %0 @pigeon-seq)" = 1 ]
	pstate %0 claude needs-input --wait 'Bash permission'
	pstate %0 claude needs-input --wait 'Bash permission'
	[ "$(opt %0 @pigeon-seq)" = 2 ]
}

@test "the same state with a new wait is a transition" {
	pstate %0 claude needs-input --wait 'Bash permission'
	pstate %0 claude needs-input --wait 'Write permission'
	[ "$(opt %0 @pigeon-seq)" = 2 ]
	[ "$(opt %0 @pigeon-wait)" = 'Write permission' ]
}

@test "off clears the pane's state, agent and wait, and off again is no transition" {
	pstate %0 claude needs-input --wait 'Bash permission'
	pstate %0 claude off
	[ "$(opt %0 @pigeon-state)" = "" ]
	[ "$(opt %0 @pigeon-agent)" = "" ]
	[ "$(opt %0 @pigeon-wait)" = "" ]
	pstate %0 claude off
	[ "$(opt %0 @pigeon-seq)" = 2 ]
}

@test "off on a pane that never had a state writes nothing" {
	pstate %0 claude off
	[ "$(opt %0 @pigeon-seq)" = "" ]
}

@test "a needs-input or done nobody views sets the window's attention" {
	pstate %0 claude needs-input --wait x
	[ "$(opt @0 @pigeon-attn)" = 1 ]
	p=$(new_window w1)
	pstate "$p" pi done
	[ "$(opt "$(window_of "$p")" @pigeon-attn)" = 1 ]
}

@test "running sets no attention" {
	pstate %0 claude running
	[ "$(opt @0 @pigeon-attn)" = "" ]
}

@test "a transition in the window a client views sets no attention" {
	attach_viewer
	pstate %0 claude done
	[ "$(opt %0 @pigeon-state)" = done ]
	[ "$(opt @0 @pigeon-attn)" = "" ]
	# A window the client is not viewing still gets it.
	p=$(new_window w1)
	pstate "$p" claude needs-input --wait x
	[ "$(opt "$(window_of "$p")" @pigeon-attn)" = 1 ]
}

@test "a trailing semicolon in the wait is kept" {
	# tmux ends a command at an argument that ends with ';'.
	pstate %0 claude needs-input --wait 'question: Plan;'
	[ "$(opt %0 @pigeon-wait)" = 'question: Plan;' ]
	[ "$(opt %0 @pigeon-seq)" = 1 ]
	pstate %0 claude needs-input --wait 'a\;'
	[ "$(opt %0 @pigeon-wait)" = 'a\;' ]
}

@test "control characters in the wait become spaces, and it is cut to 100 characters" {
	pstate %0 claude needs-input --wait $'two\nlines\tand\033[31m escape  '
	[ "$(opt %0 @pigeon-wait)" = 'two lines and [31m escape' ]
	long=$(printf 'x%.0s' {1..150})
	pstate %0 claude needs-input --wait "$long"
	[ "$(opt %0 @pigeon-wait)" = "${long:0:100}" ]
}

@test "a wait holding the reply separator reads back whole" {
	pstate %0 claude needs-input --wait 'a|b|c'
	pstate %0 claude needs-input --wait 'a|b|c'
	[ "$(opt %0 @pigeon-wait)" = 'a|b|c' ]
	[ "$(opt %0 @pigeon-seq)" = 1 ]
}

@test "with no UTF-8 locale, a repeated non-ASCII wait is still no transition" {
	# tmux prints each non-ASCII character as '_' to a client with no UTF-8
	# locale, unless TMUX is set (3.5a and 3.8). If Pigeon ever read the
	# wait without TMUX, the repeat would look new.
	LC_ALL=C LANG=C pstate %0 claude needs-input --wait 'question: Couleur préférée'
	LC_ALL=C LANG=C pstate %0 claude needs-input --wait 'question: Couleur préférée'
	[ "$(opt %0 @pigeon-seq)" = 1 ]
	[ "$(opt %0 @pigeon-wait)" = 'question: Couleur préférée' ]
}

@test "format characters in the wait stay literal" {
	pstate %0 claude needs-input --wait '#{session_name} #(id) ##'
	[ "$(opt %0 @pigeon-wait)" = '#{session_name} #(id) ##' ]
}

@test "a killed pane's options go with it, and an event for it changes nothing" {
	p=$(split %0)
	pstate "$p" claude needs-input --wait x
	tmux kill-pane -t "$p"
	pstate "$p" claude running
	[ "$(tmux list-panes -a -F '#{pane_id} #{@pigeon-state}')" = '%0 ' ]
	[ ! -s "$PIGEON_LOG" ]
}

@test "an event for a killed pane exits at once: one read, no write" {
	p=$(split %0)
	tmux kill-pane -t "$p"
	record_tmux
	TMUX_PANE=$p PATH="$RECORD_PATH:$PATH" "$PIGEON" state claude running
	[ "$(tmux_calls)" -eq 1 ]
	grep -q '^display-message ' "$TMUX_CALLS"
}

@test "a repeated state costs one tmux call, a read" {
	# PostToolUse repeats running after every tool call, so this is the hot path.
	pstate %0 claude running
	record_tmux
	TMUX_PANE=%0 PATH="$RECORD_PATH:$PATH" "$PIGEON" state claude running
	[ "$(tmux_calls)" -eq 1 ]
	# A transition is one read and one write.
	: >"$TMUX_CALLS"
	TMUX_PANE=%0 PATH="$RECORD_PATH:$PATH" "$PIGEON" state claude done
	[ "$(tmux_calls)" -eq 2 ]
}

@test "--pid: an agent that owns the pane's terminal counts" {
	pstate %0 pi running --pid "$(tmux display-message -p -t %0 '#{pane_pid}')"
	[ "$(opt %0 @pigeon-state)" = running ]
}

@test "--pid: a process that doesn't own the pane's terminal changes nothing" {
	# A `pi -p` that Pi's bash tool started: TMUX_PANE, but no terminal.
	pstate %0 pi running --pid $$
	[ "$(opt %0 @pigeon-state)" = "" ]
}

@test "--pid that isn't a number is a usage error: logged, exit 0, nothing changed" {
	run env TMUX_PANE=%0 "$PIGEON" state pi running --pid 12ab
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q -- "--pid takes a process id, not '12ab'" "$PIGEON_LOG"
	[ "$(opt %0 @pigeon-state)" = "" ]
}

@test "with no TMUX_PANE, it exits 0 and touches nothing" {
	run env -u TMUX_PANE "$PIGEON" state claude running
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[ "$(opt %0 @pigeon-state)" = "" ]
}

@test "with no tmux server, it exits 0 and prints nothing" {
	kill_test_server
	run env TMUX_PANE=%0 "$PIGEON" state claude running
	[ "$status" -eq 0 ]
	[ -z "$output" ]
}

@test "a usage error exits 0, prints nothing, and is logged" {
	for args in "" "claude" "claude sleeping" "claude running --bogus" "claude needs-input --wait" "cl/aude running"; do
		# shellcheck disable=SC2086 # each case is a word list
		run env TMUX_PANE=%0 "$PIGEON" state $args
		[ "$status" -eq 0 ]
		[ -z "$output" ]
	done
	[ "$(grep -c ' error ' "$PIGEON_LOG")" -eq 6 ]
	[ "$(opt %0 @pigeon-state)" = "" ]
}

@test "event mode: stdout is dropped, stray stderr goes to the log, and the exit status is 0" {
	run bash -c '. "$1/lib/common.sh"; pigeon_event_mode; echo out; echo "stray error" >&2; exit 3' _ "$PIGEON_ROOT"
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	grep -q 'stray error' "$PIGEON_LOG"
}

@test "a tmux that fails loudly still leaves no output and exit 0" {
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	printf '#!/bin/sh\necho "tmux exploded" >&2\nexit 1\n' >"$BATS_TEST_TMPDIR/bin/tmux"
	chmod +x "$BATS_TEST_TMPDIR/bin/tmux"
	run env TMUX_PANE=%0 PATH="$BATS_TEST_TMPDIR/bin:$PATH" "$PIGEON" state claude running
	[ "$status" -eq 0 ]
	[ -z "$output" ]
}

@test "it works when run through a symlink" {
	ln -s "$PIGEON" "$BATS_TEST_TMPDIR/pigeon"
	TMUX_PANE=%0 "$BATS_TEST_TMPDIR/pigeon" state pi running
	[ "$(opt %0 @pigeon-state)" = running ]
}
