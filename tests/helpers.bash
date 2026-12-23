# shellcheck shell=bash
# Helpers for the bats suites. Each test gets its own tmux server, and TMUX
# points at it, so neither the test nor Pigeon can reach the tmux you work in.

PIGEON_ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)
PIGEON=$PIGEON_ROOT/bin/pigeon

# Pane commands run this, which waits without reading the terminal.
PANE_CMD='sleep 100000'

# pigeon_test_setup: starts the test's tmux server, with session "s" whose
# window 0 ("w0") holds one pane, %0, in the directory demo-project. Called
# from each suite's setup().
pigeon_test_setup() {
	unset TMUX TMUX_PANE PIGEON_DEBUG CLAUDE_PID CLAUDE_CONFIG_DIR PI_CODING_AGENT_DIR KINGPIN_CONFIG
	export PIGEON_LOG=$BATS_TEST_TMPDIR/pigeon.log
	export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
	# Never your config: a test must not send a real push.
	export XDG_CONFIG_HOME=$BATS_TEST_TMPDIR/config
	export PIGEON_CONFIG=$XDG_CONFIG_HOME/pigeon/config
	# Nor your harness settings, which pigeon status reads under HOME and
	# XDG_DATA_HOME.
	export HOME=$BATS_TEST_TMPDIR/home
	export XDG_DATA_HOME=$BATS_TEST_TMPDIR/data
	PANE_DIR=$BATS_TEST_TMPDIR/demo-project
	mkdir -p "$HOME" "$PANE_DIR"
	TEST_SERVER=pigeon-test-$$-$BATS_SUITE_TEST_NUMBER
	VIEWER_SERVER=""
	tmux -L "$TEST_SERVER" -f /dev/null new-session -d -s s -x 120 -y 20 -n w0 -c "$PANE_DIR" "$PANE_CMD"
	TEST_SOCKET=$(tmux -L "$TEST_SERVER" display-message -p '#{socket_path}')
	export TMUX="$TEST_SOCKET,0,0"
}

# pigeon_test_teardown: ends what the test's panes started, kills the test's
# servers and removes their sockets, which tmux 3.8 leaves behind. Called
# from teardown().
pigeon_test_teardown() {
	local name sids
	[ -n "${TEST_SERVER:-}" ] || return 0
	# A pane's process leads a session, and whatever it starts stays in that
	# session. Killing the server hangs up only the terminal's foreground
	# group, so a background job in a group of its own (set -m) lived on,
	# reparented to init: two sleep 100000 per run until 2026-11-26.
	sids=$(tmux -L "$TEST_SERVER" list-panes -a -F '#{pane_pid}' 2>/dev/null | paste -sd, -)
	[ -z "$sids" ] || pkill -KILL -s "$sids" 2>/dev/null
	for name in ${VIEWER_SERVER:-} "$TEST_SERVER"; do
		tmux -L "$name" kill-server 2>/dev/null
		if [ -n "${TEST_SOCKET:-}" ]; then
			rm -f "${TEST_SOCKET%/*}/$name"
		fi
	done
	return 0
}

# kill_test_server: kills the test's tmux server and waits until its process
# has exited. `tmux kill-server` returns before the server is gone, and a
# client that connects meanwhile gets "server exited unexpectedly".
kill_test_server() {
	local pid
	pid=$(tmux display-message -p '#{pid}' 2>/dev/null)
	tmux kill-server 2>/dev/null
	if [ -n "$pid" ]; then
		wait_for "tmux server $pid to exit" process_gone "$pid"
	fi
}

# process_gone PID: true once PID has exited.
process_gone() {
	if kill -0 "$1" 2>/dev/null; then
		return 1
	fi
}

# load_pigeon_tmux: runs pigeon.tmux, as `run-shell` in tmux.conf would.
load_pigeon_tmux() {
	"$PIGEON_ROOT/pigeon.tmux"
}

# new_window NAME: adds a window to session s and prints its pane's id. A
# window started from outside tmux with no -c starts in the caller's directory.
new_window() {
	tmux new-window -d -P -F '#{pane_id}' -t s -n "$1" -c "$PANE_DIR" "$PANE_CMD"
}

# split PANE: adds a pane to PANE's window and prints its id.
split() {
	tmux split-window -d -P -F '#{pane_id}' -t "$1" -c "$PANE_DIR" "$PANE_CMD"
}

# window_of PANE: prints the id of PANE's window.
window_of() {
	tmux display-message -p -t "$1" '#{window_id}'
}

# pstate PANE ARGS: runs `pigeon state ARGS` as an agent in PANE would, and
# fails if it wrote to stdout or exited non-zero.
pstate() {
	local pane=$1 out rc
	shift
	out=$(TMUX_PANE=$pane "$PIGEON" state "$@")
	rc=$?
	if [ "$rc" != 0 ] || [ -n "$out" ]; then
		printf 'pigeon state %s in %s: exit %s, stdout: %s\n' "$*" "$pane" "$rc" "$out" >&2
		return 1
	fi
}

# phangman PANE EVENT CODE: runs `pigeon hook hangman EVENT` for request CODE
# as hangman's client in PANE would, the pane's own process standing in for
# the client (it owns the pane's terminal), with $STUB_BIN first on PATH when
# set. Fails if it wrote to stdout or exited non-zero.
phangman() {
	local pane=$1 out rc client
	client=$(tmux display-message -p -t "$pane" '#{pane_pid}')
	out=$(PATH="${STUB_BIN:+$STUB_BIN:}$PATH" TMUX_PANE=$pane HANGMAN_PID=$client \
		HANGMAN_REQUEST_CODE=$3 "$PIGEON" hook hangman "$2")
	rc=$?
	if [ "$rc" != 0 ] || [ -n "$out" ]; then
		printf 'pigeon hook hangman %s in %s: exit %s, stdout: %s\n' "$2" "$pane" "$rc" "$out" >&2
		return 1
	fi
}

# record_calls NAME: makes a NAME that appends each call's arguments to
# $BATS_TEST_TMPDIR/NAME-calls, one line per call, then runs the real NAME.
# Put $RECORD_PATH first on PATH to use it.
record_calls() {
	local real
	real=$(command -v "$1")
	RECORD_PATH=$BATS_TEST_TMPDIR/record
	mkdir -p "$RECORD_PATH"
	printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexec "%s" "$@"\n' \
		"$BATS_TEST_TMPDIR/$1-calls" "$real" >"$RECORD_PATH/$1"
	chmod +x "$RECORD_PATH/$1"
	: >"$BATS_TEST_TMPDIR/$1-calls"
}

# calls NAME: how many calls to NAME were recorded.
calls() {
	local n
	n=$(wc -l <"$BATS_TEST_TMPDIR/$1-calls")
	echo $((n))
}

# record_tmux: record_calls tmux, with $TMUX_CALLS naming its record.
record_tmux() {
	record_calls tmux
	# shellcheck disable=SC2034 # the suites read it
	TMUX_CALLS=$BATS_TEST_TMPDIR/tmux-calls
}

# tmux_calls: how many tmux calls were recorded.
tmux_calls() {
	calls tmux
}

# write_config LINE...: writes the test's Pigeon config, one KEY=value per
# argument, mode 600.
write_config() {
	mkdir -p "${PIGEON_CONFIG%/*}"
	printf '%s\n' "$@" >"$PIGEON_CONFIG"
	chmod 600 "$PIGEON_CONFIG"
}

# stub_curl: puts a curl in $STUB_BIN that records call N as
# $CURL_CALLS/N.argv (one argument per line), N.headers (each -H, and the
# lines of each -H @FILE it reads) and N.body (stdin), then N.done, last, for
# a test to wait on. It answers with $STUB_CURL_STATUS (default 200).
stub_curl() {
	STUB_BIN=$BATS_TEST_TMPDIR/stub
	CURL_CALLS=$BATS_TEST_TMPDIR/curl-calls
	mkdir -p "$STUB_BIN" "$CURL_CALLS"
	cat >"$STUB_BIN/curl" <<EOF
#!/usr/bin/env bash
dir='$CURL_CALLS'
n=1
while [ -e "\$dir/\$n.argv" ]; do n=\$((n + 1)); done
printf '%s\n' "\$@" >"\$dir/\$n.argv"
: >"\$dir/\$n.headers"
while [ \$# -gt 0 ]; do
	if [ "\$1" = -H ] && [ \$# -gt 1 ]; then
		case \$2 in
		@*) cat "\${2#@}" >>"\$dir/\$n.headers" ;;
		*) printf '%s\n' "\$2" >>"\$dir/\$n.headers" ;;
		esac
		shift
	fi
	shift
done
cat >"\$dir/\$n.body"
: >"\$dir/\$n.done"
printf '{"id":"stub"}\n%s' "\${STUB_CURL_STATUS:-200}"
EOF
	chmod +x "$STUB_BIN/curl"
}

# curl_calls: how many calls the stub curl has finished.
curl_calls() {
	local n=0
	while [ -e "$CURL_CALLS/$((n + 1)).done" ]; do n=$((n + 1)); done
	echo "$n"
}

# curl_done N: true once the stub curl has finished call N.
curl_done() {
	[ -e "$CURL_CALLS/$1.done" ]
}

# body N FILTER: runs jq FILTER on the body of curl call N.
body() {
	jq -r "$2" "$CURL_CALLS/$1.body"
}

# stub_sleep: puts a sleep in $STUB_BIN that, rather than sleeping, marks that
# it started and blocks until release_sleep. A settle delay then ends when the
# test says, not when a clock does. Call stub_curl first.
#
# Both ends open the FIFO read-write, which never blocks, so neither waits
# forever for the other: a stub nobody releases gives up after 60 s, and
# release_sleep fails, rather than hangs, when no stub is waiting.
stub_sleep() {
	SLEEP_FIFO=$BATS_TEST_TMPDIR/sleep.fifo
	mkfifo "$SLEEP_FIFO"
	printf '#!/usr/bin/env bash\n: >"%s"\nexec 3<>"%s"\nread -t 60 -r _ <&3\n: >"%s"\n' \
		"$BATS_TEST_TMPDIR/sleep.started" "$SLEEP_FIFO" "$BATS_TEST_TMPDIR/sleep.released" >"$STUB_BIN/sleep"
	chmod +x "$STUB_BIN/sleep"
}

# sleep_started: true once a delivery is waiting in the stub sleep.
sleep_started() {
	[ -e "$BATS_TEST_TMPDIR/sleep.started" ]
}

# sleep_released: true once the stub sleep has read its release.
sleep_released() {
	[ -e "$BATS_TEST_TMPDIR/sleep.released" ]
}

# release_sleep: ends the stub sleep a delivery is waiting in, and waits until
# it has read the release, holding the FIFO open until then.
release_sleep() {
	local rc=0
	wait_for "a delivery to wait in sleep" sleep_started || return 1
	rm -f "$BATS_TEST_TMPDIR/sleep.started" "$BATS_TEST_TMPDIR/sleep.released"
	exec 7<>"$SLEEP_FIFO"
	printf 'go\n' >&7
	wait_for "the stub sleep to read its release" sleep_released || rc=1
	exec 7>&-
	return "$rc"
}

# logged TEXT: true once the log holds TEXT.
logged() {
	grep -qF -- "$1" "$PIGEON_LOG" 2>/dev/null
}

# opt TARGET NAME: prints a user option as a format sees it from TARGET.
opt() {
	tmux display-message -p -t "$1" "#{$2}"
}

# fmt WINDOW NAME: expands @pigeon-fmt-NAME in WINDOW's context, as that
# window's entry in the status line would.
fmt() {
	tmux display-message -p -t "$1" "#{E:@pigeon-fmt-$2}"
}

# wait_for DESCRIPTION COMMAND [ARGS]: waits until COMMAND succeeds. The
# deadline only stops a broken build from hanging; it never decides a verdict.
wait_for() {
	local what=$1 i
	shift
	for ((i = 0; i < 400; i++)); do
		if "$@"; then
			return 0
		fi
		sleep 0.025
	done
	printf 'gave up waiting for %s\n' "$what" >&2
	return 1
}

# attach_viewer [SESSION]: attaches a real client to SESSION (default s), in
# a pane of a second private server, so the status line is really drawn and
# the client really views a window.
attach_viewer() {
	VIEWER_SERVER=$TEST_SERVER-v
	# -u: a client with no UTF-8 locale draws the marker '…' as '_'.
	tmux -L "$VIEWER_SERVER" -f /dev/null new-session -d -s v -x 120 -y 10 \
		"env -u TMUX tmux -u -S '$TEST_SOCKET' attach-session -t '${1:-s}'"
	tmux -L "$VIEWER_SERVER" set-option -g remain-on-exit on
	wait_for "the viewer to attach" clients_attached 1
}

# clients_attached N: true when N clients are attached to the test server.
clients_attached() {
	[ "$(tmux list-clients -F x | grep -c x)" -eq "$1" ]
}

# viewer_line: the viewer's last row, the drawn status line, with its colors
# as SGR escape sequences.
viewer_line() {
	tmux -u -L "$VIEWER_SERVER" capture-pane -p -e -t v | tail -n 1
}

# viewer_shows TEXT: true when the drawn status line contains TEXT.
viewer_shows() {
	case $(viewer_line) in *"$1"*) return 0 ;; esac
	return 1
}

# viewer_lacks TEXT: true when the drawn status line does not contain TEXT.
# Use it, not `! viewer_shows`: bats does not fail a test on a negated
# command.
viewer_lacks() {
	if viewer_shows "$1"; then
		return 1
	fi
}

# viewer_press KEY...: types KEYs into the viewer, as a person at it would.
viewer_press() {
	tmux -L "$VIEWER_SERVER" send-keys -t v "$@"
}
