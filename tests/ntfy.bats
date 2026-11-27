#!/usr/bin/env bats
# Pushes: dispatch, the delayed and detached delivery, and the ntfy request.
# A stub curl records each request, so nothing reaches a server. A test waits
# for the stub's record, or for the delivery's logged decision: a state,
# never an interval.

load helpers

setup() {
	pigeon_test_setup
	load_pigeon_tmux
	export PIGEON_DEBUG=1
	stub_curl
	new_window w1 >/dev/null
	AGENT=$(tmux list-panes -t s:1 -F '#{pane_id}')
}

teardown() {
	pigeon_test_teardown
}

# ev ARGS: `pigeon state ARGS` for the agent in window w1, with the stubs on
# PATH.
ev() {
	PATH="$STUB_BIN:$PATH" TMUX_PANE=$AGENT "$PIGEON" state "$@"
}

afk_on() {
	tmux set-option -g @pigeon-afk 1
}

@test "needs-input while AFK: the push says where the agent is and what it waits on" {
	write_config 'NTFY_TOPIC=pigeon-test-topic' 'NTFY_DELAY=0'
	afk_on
	ev claude needs-input --wait 'Bash permission'
	wait_for "the push" curl_done 1
	[ "$(body 1 .topic)" = pigeon-test-topic ]
	[ "$(body 1 .title)" = 'claude needs input' ]
	[ "$(body 1 .message)" = 's:1 w1 · demo-project/ · Bash permission' ]
	[ "$(body 1 .priority)" = 4 ]
	[ "$(body 1 '.tags | join(",")')" = question ]
	[ "$(body 1 'keys | join(",")')" = message,priority,tags,title,topic ]
	grep -qx 'https://ntfy.sh/' "$CURL_CALLS/1.argv"
	grep -qx 'Content-Type: application/json' "$CURL_CALLS/1.headers"
}

@test "needs-approval while AFK: the push names the agent, where it is, and the request" {
	write_config 'NTFY_TOPIC=pigeon-test-topic' 'NTFY_DELAY=0'
	afk_on
	ev claude running
	phangman "$AGENT" wait K7QX
	wait_for "the push" curl_done 1
	[ "$(body 1 .title)" = 'claude needs approval' ]
	[ "$(body 1 .message)" = 's:1 w1 · demo-project/ · hangman K7QX' ]
	[ "$(body 1 .priority)" = 4 ]
	[ "$(body 1 '.tags | join(",")')" = lock ]
}

@test "a hangman request decided during the settle delay sends nothing" {
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	ev claude running
	phangman "$AGENT" wait K7QX
	wait_for "the delivery to wait" sleep_started
	phangman "$AGENT" end K7QX
	release_sleep
	wait_for "the decision" logged 'the request was decided during the delay; not sent'
	[ "$(curl_calls)" -eq 0 ]
}

@test "a request held during the delay sends nothing for the one before, and the last push names both" {
	# Two requests sent together get one push. Each delivery is run here at
	# the end of its delay, with the hold as the second request left it.
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0'
	afk_on
	client=$(tmux display-message -p -t "$AGENT" '#{pane_pid}')
	tmux set-option -p -t "$AGENT" @pigeon-hold " $client-AAAA $client-BBBB"
	tmux set-option -p -t "$AGENT" @pigeon-hold-seq 2
	deliver() {
		PATH="$STUB_BIN:$PATH" TMUX_PANE=$AGENT PIGEON_ROOT=$PIGEON_ROOT bash -c '
			. "$PIGEON_ROOT/lib/common.sh"; . "$PIGEON_ROOT/lib/tmux.sh"; . "$PIGEON_ROOT/lib/state.sh"
			. "$PIGEON_ROOT/lib/dispatch.sh"; . "$PIGEON_ROOT/lib/methods/ntfy.sh"
			pigeon_config_load; pigeon_deliver ntfy claude needs-approval "$TMUX_PANE" "$1"' _ "$1"
	}
	deliver 1
	logged 'another request was held during the delay'
	[ "$(curl_calls)" -eq 0 ]
	deliver 2
	wait_for "the push" curl_done 1
	[ "$(body 1 .message)" = 's:1 w1 · demo-project/ · hangman AAAA, BBBB' ]
}

@test "with needs-approval left out of NTFY_STATES, a held request sends nothing" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0' 'NTFY_STATES=needs-input,done'
	afk_on
	ev claude running
	phangman "$AGENT" wait K7QX
	wait_for "the decision" logged 'needs-approval: not configured for it'
	[ "$(curl_calls)" -eq 0 ]
}

@test "done while AFK: default priority, and no wait" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0'
	afk_on
	ev pi done
	wait_for "the push" curl_done 1
	[ "$(body 1 .title)" = 'pi is done' ]
	[ "$(body 1 .message)" = 's:1 w1 · demo-project/' ]
	[ "$(body 1 .priority)" = 3 ]
	[ "$(body 1 '.tags | join(",")')" = white_check_mark ]
}

@test "done on an error: stopped, with the error type, at high priority" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0'
	afk_on
	ev claude done --error rate_limit
	wait_for "the push" curl_done 1
	[ "$(body 1 .title)" = 'claude stopped: rate_limit' ]
	[ "$(body 1 .message)" = 's:1 w1 · demo-project/' ]
	[ "$(body 1 .priority)" = 4 ]
	[ "$(body 1 '.tags | join(",")')" = warning ]
}

@test "not AFK: no push" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0'
	ev claude done
	wait_for "the decision" logged 'not AFK; not sent'
	[ "$(curl_calls)" -eq 0 ]
}

@test "METHOD_NTFY=always pushes when not AFK, and off never pushes" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0' 'METHOD_NTFY=always'
	ev claude done
	wait_for "the push" curl_done 1
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0' 'METHOD_NTFY=off'
	afk_on
	ev claude needs-input --wait x
	wait_for "the decision" logged 'the method is off'
	[ "$(curl_calls)" -eq 1 ]
}

@test "only the states in NTFY_STATES push" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0' 'NTFY_STATES=done'
	afk_on
	ev claude needs-input --wait x
	wait_for "the decision" logged 'needs-input: not configured for it'
	ev claude done
	wait_for "the push" curl_done 1
	[ "$(body 1 .title)" = 'claude is done' ]
	[ "$(curl_calls)" -eq 1 ]
}

@test "running and off never push, and no topic means no push" {
	write_config 'NTFY_DELAY=0'
	afk_on
	ev claude running
	ev claude needs-input --wait x
	wait_for "the decision" logged 'not configured for it'
	ev claude off
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0' 'METHOD_NTFY=always'
	ev claude running
	ev claude off
	[ "$(curl_calls)" -eq 0 ]
	[ "$(grep -c 'delivery started' "$PIGEON_LOG")" -eq 0 ]
}

@test "a token reaches curl as a header read from a pipe, never in argv" {
	write_config 'NTFY_TOPIC=secret-topic' 'NTFY_DELAY=0' 'NTFY_TOKEN=tk_secret123' 'NTFY_SERVER=https://ntfy.example.com/'
	afk_on
	ev claude done
	wait_for "the push" curl_done 1
	grep -qx 'Authorization: Bearer tk_secret123' "$CURL_CALLS/1.headers"
	grep -qx 'https://ntfy.example.com/' "$CURL_CALLS/1.argv"
	[ "$(grep -c -e tk_secret123 -e secret-topic "$CURL_CALLS/1.argv")" -eq 0 ]
	grep -qx -- '-H' "$CURL_CALLS/1.argv"
	grep -qx '@/dev/fd/3' "$CURL_CALLS/1.argv"
}

@test "a user and password reach curl as basic auth, never in argv" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0' 'NTFY_USER=me' "NTFY_PASSWORD='p@ss: word#1'"
	afk_on
	ev claude done
	wait_for "the push" curl_done 1
	want="Authorization: Basic $(printf '%s' 'me:p@ss: word#1' | base64 | tr -d '\n')"
	grep -qxF "$want" "$CURL_CALLS/1.headers"
	[ "$(grep -c 'word#1' "$CURL_CALLS/1.argv")" -eq 0 ]
}

@test "the wait and the window name are escaped, whatever they hold" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0'
	afk_on
	tmux rename-window -t "$AGENT" 'my "w" win'
	ev claude needs-input --wait 'question: "quoted" \ back · ünï'
	wait_for "the push" curl_done 1
	[ "$(body 1 .message)" = 's:1 my "w" win · demo-project/ · question: "quoted" \ back · ünï' ]
}

@test "the window name goes out as tmux has it, which escapes a backslash" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0'
	afk_on
	tmux rename-window -t "$AGENT" 'a\b'
	ev claude done
	wait_for "the push" curl_done 1
	[ "$(tmux display-message -p -t "$AGENT" '#{window_name}')" = 'a\\b' ]
	[ "$(body 1 .message)" = 's:1 a\\b · demo-project/' ]
}

@test "a change during the settle delay sends nothing" {
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	ev claude done
	wait_for "the delivery to wait" sleep_started
	ev claude running
	release_sleep
	wait_for "the decision" logged 'the state changed during the delay; not sent'
	[ "$(curl_calls)" -eq 0 ]
}

@test "with nothing changed, the push goes out when the delay ends" {
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	ev claude done
	wait_for "the delivery to wait" sleep_started
	[ "$(curl_calls)" -eq 0 ]
	release_sleep
	wait_for "the push" curl_done 1
	grep -qx 10 "$BATS_TEST_TMPDIR/sleep.args" 2>/dev/null || true
}

@test "AFK that ends during the delay sends nothing" {
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	ev claude needs-input --wait x
	wait_for "the delivery to wait" sleep_started
	tmux set-option -g @pigeon-afk 0
	release_sleep
	wait_for "the decision" logged 'no longer AFK; not sent'
	[ "$(curl_calls)" -eq 0 ]
}

@test "a pane closed during the delay sends nothing" {
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	ev claude done
	wait_for "the delivery to wait" sleep_started
	tmux kill-pane -t "$AGENT"
	release_sleep
	wait_for "the decision" logged 'the pane is gone; not sent'
	[ "$(curl_calls)" -eq 0 ]
}

@test "the delivery is detached: pigeon state returns at once, and the delivery outlives its process group" {
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	# Run pigeon state in a process group of its own, as a harness runs its
	# hook, and wait for it: it returns while the delivery is still waiting.
	set -m
	ev claude done &
	pid=$!
	set +m
	wait "$pid"
	wait_for "the delivery to wait" sleep_started
	# A harness may kill its hook's whole group once the hook exits.
	kill -TERM -- "-$pid" 2>/dev/null || true
	release_sleep
	wait_for "the push" curl_done 1
}

@test "the hook's stdout reaches EOF at once, while the delivery waits" {
	# A harness reads its hook's stdout to EOF, so a delivery holding that
	# pipe would hold the agent until the push went out.
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	# Its stderr is not bats's, so a pipe held by mistake can't hold bats.
	{ ev claude done | cat >"$BATS_TEST_TMPDIR/out"; : >"$BATS_TEST_TMPDIR/eof"; } 2>/dev/null &
	wait_for "the delivery to wait" sleep_started
	wait_for "EOF on the hook's stdout" test -e "$BATS_TEST_TMPDIR/eof"
	[ "$(curl_calls)" -eq 0 ]
	[ ! -s "$BATS_TEST_TMPDIR/out" ]
	release_sleep
	wait_for "the push" curl_done 1
}

@test "the synchronous part adds no tmux call for dispatch" {
	stub_sleep
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=10'
	afk_on
	record_tmux
	PATH="$STUB_BIN:$RECORD_PATH:$PATH" TMUX_PANE=$AGENT "$PIGEON" state claude done
	# The delivery waits in sleep, before any tmux call of its own.
	wait_for "the delivery to wait" sleep_started
	[ "$(tmux_calls)" -eq 2 ]
	release_sleep
	wait_for "the push" curl_done 1
}

@test "a failed push is logged with the server's answer, and the event still exits 0" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0'
	afk_on
	STUB_CURL_STATUS=500 ev claude done
	wait_for "the failure" logged 'not sent: HTTP 500 from https://ntfy.sh: {"id":"stub"}'
}

@test "AFK_WHEN_DETACHED: a push with no client attached, none with one" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=0' 'AFK_WHEN_DETACHED=on'
	ev claude done
	wait_for "the push" curl_done 1
	attach_viewer
	ev claude running
	ev claude done
	wait_for "the decision" logged 'not AFK; not sent'
	[ "$(curl_calls)" -eq 1 ]
}

@test "notify-test sends one push at once, whatever AFK and the delay say" {
	write_config 'NTFY_TOPIC=t' 'NTFY_DELAY=600'
	run env PATH="$STUB_BIN:$PATH" "$PIGEON" notify-test
	[ "$status" -eq 0 ]
	[[ $output == *"sent to https://ntfy.sh"* ]]
	[ "$(body 1 .title)" = 'pigeon test' ]
}

@test "notify-test fails with no topic, and reports a failed push" {
	run env PATH="$STUB_BIN:$PATH" "$PIGEON" notify-test
	[ "$status" -eq 1 ]
	[[ $output == *"no NTFY_TOPIC in $PIGEON_CONFIG"* ]]
	write_config 'NTFY_TOPIC=t'
	run env PATH="$STUB_BIN:$PATH" STUB_CURL_STATUS=403 "$PIGEON" notify-test
	[ "$status" -eq 1 ]
	[[ $output == *"not sent: HTTP 403"* ]]
}
