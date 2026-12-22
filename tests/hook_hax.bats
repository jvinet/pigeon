#!/usr/bin/env bats
# hax: `pigeon hook hax`, the tap that reads the OSC 7501 reports in hax's
# output, and `pigeon run hax`, which opens the tap and execs hax. The tap's
# tests feed it bytes through a FIFO. The launcher's tests run it from an
# interactive shell in a pane, as you would, with a fake hax that prints a
# report when told.

load helpers

setup() {
	pigeon_test_setup
	export PIGEON_DEBUG=1
	FAKE_HAX=$BATS_TEST_DIRNAME/fixtures/hax/fake-hax.sh
	# The pane's own process owns its terminal, as hax does.
	OWNER=$(tmux display-message -p -t %0 '#{pane_pid}')
	TAP_PID=""
}

teardown() {
	[ -z "$TAP_PID" ] || kill "$TAP_PID" 2>/dev/null
	pigeon_test_teardown
}

state() { opt "${1:-%0}" @pigeon-state; }
wait_text() { opt "${1:-%0}" @pigeon-wait; }
state_is() { [ "$(state "${2:-%0}")" = "$1" ]; }

# start_tap PID: runs the tap for hax PID on pane %0, reading what feed
# writes, with $STUB_BIN first on PATH when set. stop_tap ends its input.
start_tap() {
	mkfifo "$BATS_TEST_TMPDIR/tap.fifo"
	PATH="${STUB_BIN:+$STUB_BIN:}$PATH" TMUX_PANE=%0 \
		"$PIGEON" hook hax "$1" <"$BATS_TEST_TMPDIR/tap.fifo" 3>&- &
	TAP_PID=$!
	exec 8>"$BATS_TEST_TMPDIR/tap.fifo"
}

# feed FORMAT: writes printf FORMAT to the tap. report STATE writes one
# report, as hax ends it.
feed() {
	# shellcheck disable=SC2059 # the format is the point
	printf "$1" >&8
}
report() {
	feed "\033]7501;state=$1:app=hax\033\134"
}

stop_tap() {
	exec 8>&-
	wait "$TAP_PID"
	TAP_PID=""
}

# shell_pane: starts window w1 running an interactive bash, as a terminal
# would, and prints its pane.
shell_pane() {
	tmux new-window -d -P -F '#{pane_id}' -t s -n w1 -c "$PANE_DIR" "bash --norc --noprofile -i"
}

# launch PANE DIR [ARGS]: types `pigeon run hax ARGS` into PANE's shell, with
# the fake hax recording into DIR, and waits for the fake to start.
launch() {
	local pane=$1 dir=$2
	shift 2
	mkdir -p "$dir"
	# The test server started before setup set PIGEON_DEBUG, so the pane
	# hasn't got it.
	tmux send-keys -t "$pane" "PIGEON_DEBUG=1 PIGEON_HAX=$FAKE_HAX FAKE_HAX_DIR=$dir $PIGEON run hax $*" Enter
	wait_for "the fake hax to start" test -s "$dir/pid"
}

# hax_says PANE LINE: types LINE into the fake hax in PANE.
hax_says() {
	tmux send-keys -t "$1" "$2" Enter
}

piped() { [ "$(opt "$1" pane_pipe)" = "$2" ]; }
tap_of() { opt "$1" @pigeon-tap; }
tap_is() { [ "$(tap_of "$1")" = "$2" ]; }
command_is() { [ "$(opt "$1" pane_current_command)" = "$2" ]; }

@test "tap: working is running, and done is done" {
	start_tap "$OWNER"
	report working
	wait_for running state_is running
	[ "$(opt %0 @pigeon-agent)" = hax ]
	report done
	wait_for done state_is done
	[ "$(wait_text)" = "" ]
	stop_tap
}

@test "tap: error is done, stopped on the error 'error'" {
	start_tap "$OWNER"
	report working
	report error
	wait_for done state_is done
	[ "$(wait_text)" = error ]
	stop_tap
}

@test "tap: blocked is needs-input, waiting for enter to continue" {
	start_tap "$OWNER"
	report working
	report blocked
	wait_for needs-input state_is needs-input
	[ "$(wait_text)" = "enter to continue" ]
	stop_tap
}

@test "tap: idle at startup is off, and so is idle after working (Esc, a pause)" {
	pstate %0 hax running
	start_tap "$OWNER"
	report idle
	wait_for "startup's idle to clear the pane" state_is ""
	report working
	wait_for running state_is running
	report idle
	wait_for "Esc's idle to clear the pane" state_is ""
	stop_tap
}

@test "tap: idle after done is you typing at the prompt, and done stays" {
	start_tap "$OWNER"
	report working
	report done
	report idle
	wait_for "the idle" logged "hax idle after done: typed at the prompt"
	[ "$(state)" = done ]
	stop_tap
}

@test "tap: clear is off, even from a hax that no longer owns the pane's terminal" {
	# On Ctrl-Z and at exit, hax has handed the terminal back before the tap
	# reads its clear. The test process stands in: it owns no pane's terminal.
	pstate %0 hax running
	start_tap "$$"
	feed '\033]7501;state=clear\033\134'
	wait_for "the clear" state_is ""
	stop_tap
}

@test "tap: a report from a hax that doesn't own the pane's terminal changes nothing" {
	start_tap "$$"
	report working
	wait_for "the drop" logged "does not own pane %0's terminal"
	[ "$(state)" = "" ]
	stop_tap
}

@test "tap: only an OSC 7501 report counts, not the words hax draws" {
	start_tap "$OWNER"
	# The spinner's text, a report's text as plain output, another OSC, a
	# report with no state, and a state hax doesn't send.
	feed '\033[2m⠋ working...\033[0m state=done:app=hax\r\n'
	feed '\033]7502;app=hax:state=done\033\134'
	feed '\033]7501;app=hax\033\134'
	report thinking
	report working
	wait_for running state_is running
	# Only the working was a transition.
	[ "$(opt %0 @pigeon-seq)" = 1 ]
	stop_tap
}

@test "tap: a state hax doesn't send is no report before an idle" {
	start_tap "$OWNER"
	report working
	wait_for running state_is running
	report thinking
	report idle
	wait_for "the idle after working to clear the pane" state_is ""
	stop_tap
}

@test "tap: a report's pairs may come in any order, and a BEL may end it" {
	start_tap "$OWNER"
	# A BEL ends the report; the ESC of whatever follows ends the record.
	feed '\033]7501;app=hax:state=working\a\033[0m'
	wait_for running state_is running
	stop_tap
}

@test "tap: when its input ends, the pane goes off and the tap's name goes" {
	tmux set-option -p -t %0 @pigeon-tap "$OWNER"
	start_tap "$OWNER"
	report working
	wait_for running state_is running
	stop_tap
	[ "$(state)" = "" ]
	[ "$(tap_of %0)" = "" ]
}

@test "tap: when a newer hax's tap took the pane, the old tap's end leaves its state" {
	tmux set-option -p -t %0 @pigeon-tap 999999
	start_tap "$OWNER"
	report working
	wait_for running state_is running
	stop_tap
	[ "$(state)" = running ]
	[ "$(tap_of %0)" = 999999 ]
}

@test "tap: done while AFK pushes 'hax is done', and an error 'hax stopped: error'" {
	stub_curl
	write_config 'NTFY_TOPIC=pigeon-test-topic' 'NTFY_DELAY=0'
	tmux set-option -g @pigeon-afk 1
	start_tap "$OWNER"
	report working
	report done
	wait_for "the push" curl_done 1
	[ "$(body 1 .title)" = 'hax is done' ]
	[ "$(body 1 .message)" = 's:0 w0 · demo-project/' ]
	report working
	report error
	wait_for "the second push" curl_done 2
	[ "$(body 2 .title)" = 'hax stopped: error' ]
	stop_tap
}

@test "tap: a bad pid is refused, and nothing changes" {
	run bash -c 'printf "\033]7501;state=working:app=hax\033\134" | TMUX_PANE=%0 "$1" hook hax nope' _ "$PIGEON"
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	logged "takes hax's process id, not 'nope'"
	[ "$(state)" = "" ]
}

@test "run hax: hax runs in the launcher's process, with its arguments and its exit status" {
	p=$(shell_pane)
	d=$BATS_TEST_TMPDIR/hax
	launch "$p" "$d" one "'two words'"
	wait_for "the tap" piped "$p" 1
	# exec: hax kept the launcher's pid, which the launcher gave the tap.
	[ "$(tap_of "$p")" = "$(cat "$d/pid")" ]
	[ "$(cat "$d/args")" = "$(printf 'one\ntwo words')" ]
	hax_says "$p" "exit 3"
	wait_for "the tap to close" piped "$p" 0
	tmux send-keys -t "$p" 'echo "rc=$?" >'"$BATS_TEST_TMPDIR/rc" Enter
	wait_for "the exit status" test -s "$BATS_TEST_TMPDIR/rc"
	[ "$(cat "$BATS_TEST_TMPDIR/rc")" = rc=3 ]
}

@test "run hax: the tap follows hax's reports through the pane's pipe" {
	p=$(shell_pane)
	launch "$p" "$BATS_TEST_TMPDIR/hax"
	hax_says "$p" working
	wait_for running state_is running "$p"
	hax_says "$p" done
	wait_for done state_is done "$p"
}

@test "run hax: when hax exits, the tap closes and the pane goes off" {
	p=$(shell_pane)
	launch "$p" "$BATS_TEST_TMPDIR/hax"
	hax_says "$p" working
	wait_for running state_is running "$p"
	hax_says "$p" exit
	wait_for "the tap to close" piped "$p" 0
	wait_for off state_is "" "$p"
	[ "$(tap_of "$p")" = "" ]
}

@test "run hax: when hax is killed and sends no clear, the tap still closes and the pane goes off" {
	p=$(shell_pane)
	d=$BATS_TEST_TMPDIR/hax
	launch "$p" "$d"
	hax_says "$p" working
	wait_for running state_is running "$p"
	kill -9 "$(cat "$d/pid")"
	wait_for "the tap to close" piped "$p" 0
	wait_for off state_is "" "$p"
}

@test "run hax: Ctrl-C in hax's process group leaves the tap's watcher running" {
	p=$(shell_pane)
	d=$BATS_TEST_TMPDIR/hax
	launch "$p" "$d"
	wait_for "the tap" piped "$p" 1
	# The whole group, as the terminal sends it; the fake hax ignores it.
	kill -INT -- "-$(cat "$d/pid")"
	hax_says "$p" working
	wait_for running state_is running "$p"
	hax_says "$p" exit
	wait_for "the tap to close" piped "$p" 0
}

@test "run hax: a pane that pipes its output elsewhere keeps that pipe, and hax runs untracked" {
	p=$(shell_pane)
	tmux pipe-pane -O -t "$p" "cat >>'$BATS_TEST_TMPDIR/mine'"
	launch "$p" "$BATS_TEST_TMPDIR/hax"
	wait_for "the warning" logged "already pipes its output elsewhere"
	[ "$(tap_of "$p")" = "" ]
	hax_says "$p" working
	# The fake's echo of the command reaches the pane's own pipe.
	wait_for "output in the pane's own pipe" grep -q working "$BATS_TEST_TMPDIR/mine"
	[ "$(state "$p")" = "" ]
}

@test "run hax: a tap an earlier hax left is replaced, and that hax's end leaves the new tap" {
	p=$(shell_pane)
	a=$BATS_TEST_TMPDIR/a
	b=$BATS_TEST_TMPDIR/b
	launch "$p" "$a"
	wait_for "a's tap" piped "$p" 1
	# Ctrl-Z stops hax a, and hax b starts in the same pane.
	tmux send-keys -t "$p" C-z
	wait_for "a to stop" sh -c "ps -o stat= -p $(cat "$a/pid") | grep -q T"
	launch "$p" "$b"
	wait_for "b's tap" tap_is "$p" "$(cat "$b/pid")"
	logged "replacing the tap of hax $(cat "$a/pid")"
	# Hax a ends while b runs: its watcher leaves b's tap open.
	kill -9 "$(cat "$a/pid")"
	wait_for "a's watcher" logged "hax $(cat "$a/pid") exited"
	[ "$(tap_of "$p")" = "$(cat "$b/pid")" ]
	hax_says "$p" working
	wait_for running state_is running "$p"
}

@test "run hax: the tap gets the pane's environment, quoted and escaped for tmux" {
	p=$(shell_pane)
	# A '#S' that tmux would expand as a format and a '%H' that it would as a
	# time, and a quote that sh would choke on.
	logdir="$BATS_TEST_TMPDIR/log #S %H it's"
	mkdir -p "$logdir"
	tmux send-keys -t "$p" "export PIGEON_LOG=\"$logdir/pigeon.log\"" Enter
	launch "$p" "$BATS_TEST_TMPDIR/hax"
	wait_for "the tap's line in the pane's log" grep -q "hax tap: pane $p follows hax" "$logdir/pigeon.log"
	hax_says "$p" working
	wait_for running state_is running "$p"
}

@test "run hax: with no terminal, hax runs with no tap" {
	d=$BATS_TEST_TMPDIR/hax
	mkdir -p "$d"
	# A FIFO, not a terminal, as hax's input, which keeps it running while
	# the test looks: a tap opened by mistake would close when hax exits.
	mkfifo "$BATS_TEST_TMPDIR/in"
	TMUX_PANE=%0 PIGEON_HAX=$FAKE_HAX FAKE_HAX_DIR=$d \
		"$PIGEON" run hax x <"$BATS_TEST_TMPDIR/in" >/dev/null 3>&- &
	hax=$!
	exec 8>"$BATS_TEST_TMPDIR/in"
	wait_for "the fake hax to start" test -s "$d/pid"
	[ "$(cat "$d/pid")" = "$hax" ]
	[ "$(opt %0 pane_pipe)" = 0 ]
	[ "$(tap_of %0)" = "" ]
	printf 'exit 4\n' >&8
	exec 8>&-
	rc=0
	wait "$hax" || rc=$?
	[ "$rc" -eq 4 ]
}

@test "run hax: no hax exits 127, and a hax that runs pigeon run hax stops at the depth limit" {
	# Not through bats's run, which warns on any 127.
	rc=0
	out=$(env PIGEON_HAX= PATH=/nonexistent "$BASH" "$PIGEON" run hax 2>&1) || rc=$?
	[ "$rc" -eq 127 ]
	[[ $out == *"hax is not on PATH; PIGEON_HAX names it"* ]]
	mkdir -p "$BATS_TEST_TMPDIR/loop"
	# A hax that runs pigeon run hax, which gives up by itself after 20 rounds,
	# so a launcher with no limit fails this test rather than hanging it.
	# shellcheck disable=SC2016 # the script's own expansions, run when it runs
	printf '#!/bin/sh\nn=$(($(cat "%s" 2>/dev/null || echo 0) + 1))\necho "$n" >"%s"\n[ "$n" -le 20 ] || exit 99\nexec "%s" run hax "$@"\n' \
		"$BATS_TEST_TMPDIR/rounds" "$BATS_TEST_TMPDIR/rounds" "$PIGEON" >"$BATS_TEST_TMPDIR/loop/hax"
	chmod +x "$BATS_TEST_TMPDIR/loop/hax"
	run env -u PIGEON_HAX PATH="$BATS_TEST_TMPDIR/loop:$PATH" "$PIGEON" run hax </dev/null
	[ "$status" -eq 126 ]
	[[ $output == *"runs pigeon run hax again; set PIGEON_HAX to the hax binary"* ]]
}

@test "status: no hax, a hax that reports no state, and one that does" {
	load_pigeon_tmux
	PIGEON_HAX=$BATS_TEST_TMPDIR/none run "$PIGEON" status
	[[ $output == *"hax      not installed (PIGEON_HAX names $BATS_TEST_TMPDIR/none, which is not a program)"* ]]
	printf '#!/bin/sh\necho old hax\n' >"$BATS_TEST_TMPDIR/old-hax"
	chmod +x "$BATS_TEST_TMPDIR/old-hax"
	PIGEON_HAX=$BATS_TEST_TMPDIR/old-hax run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"reports no state to the terminal (OSC 7501, hax after 0.7.0)"* ]]
	PIGEON_HAX=$FAKE_HAX run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"hax      $FAKE_HAX reports its state; Pigeon follows each hax that pigeon run hax starts"* ]]
}

@test "status fails when a pane runs hax with no tap" {
	load_pigeon_tmux
	# A copy of bash named hax, as tmux sees the program's name. Not sleep:
	# where it is BusyBox, a copy named hax runs no applet at all.
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	cp "$(type -P bash)" "$BATS_TEST_TMPDIR/bin/hax"
	p=$(tmux new-window -d -P -F '#{pane_id}' -t s -n w1 "$BATS_TEST_TMPDIR/bin/hax" -c 'read -r _')
	wait_for "hax in the pane" command_is "$p" hax
	PIGEON_HAX=$FAKE_HAX run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"hax      runs untracked in $p: start hax with pigeon run hax, as alias hax='pigeon run hax' does"* ]]
	tmux set-option -p -t "$p" @pigeon-tap 12345
	PIGEON_HAX=$FAKE_HAX run "$PIGEON" status
	[ "$status" -eq 0 ]
}

@test "install hax prints the alias to add, and uninstall hax says there is nothing to remove" {
	run "$PIGEON" install hax
	[ "$status" -eq 0 ]
	[[ $output == *"alias hax='pigeon run hax'"* ]]
	run "$PIGEON" uninstall hax
	[ "$status" -eq 0 ]
	[[ $output == *"nothing to remove"* ]]
}

@test "help lists run hax and hook hax" {
	run "$PIGEON" help
	[[ $output == *"run hax [ARGS]"* ]]
	[[ $output == *"hook hax PID"* ]]
	[[ $output == *"install <claude|pi|opencode|hax|maki|all>"* ]]
}

@test "reset leaves the name of a tap that is still open" {
	tmux set-option -p -t %0 @pigeon-tap 12345
	run "$PIGEON" reset
	[ "$status" -eq 0 ]
	[ "$(tap_of %0)" = 12345 ]
}
