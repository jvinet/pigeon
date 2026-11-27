#!/usr/bin/env bats
# AFK Mode: `pigeon afk`, and effective AFK from the manual flag and the two
# optional rules.

load helpers

setup() {
	pigeon_test_setup
	load_pigeon_tmux
}

teardown() {
	pigeon_test_teardown
}

# effective: prints "on (WHY)" or "off", from pigeon_effective_afk.
effective() {
	PATH="${STUB_BIN:+$STUB_BIN:}$PATH" bash -c '. "$1/lib/common.sh"; . "$1/lib/config.sh"; . "$1/lib/afk.sh"
		pigeon_config_load
		if pigeon_effective_afk; then echo "on ($PIGEON_AFK_WHY)"; else echo off; fi' _ "$PIGEON_ROOT"
}

# stub_date_after MINUTES: a date whose +%s is MINUTES after the newest
# client's last input, as if no one had typed since.
stub_date_after() {
	local newest
	newest=$(tmux list-clients -F '#{client_activity}' | sort -n | tail -1)
	STUB_BIN=$BATS_TEST_TMPDIR/stub
	mkdir -p "$STUB_BIN"
	printf '#!/bin/sh\necho %s\n' "$((newest + $1 * 60))" >"$STUB_BIN/date"
	chmod +x "$STUB_BIN/date"
}

@test "pigeon afk on, off and toggle set the flag the key toggles" {
	run "$PIGEON" afk on
	[ "$status" -eq 0 ]
	[ "$output" = "AFK: on (manual)" ]
	[ "$(tmux show-options -gv @pigeon-afk)" = 1 ]
	run "$PIGEON" afk toggle
	[ "$output" = "AFK: off" ]
	[ "$(tmux show-options -gv @pigeon-afk)" = 0 ]
	run "$PIGEON" afk toggle
	[ "$(tmux show-options -gv @pigeon-afk)" = 1 ]
	run "$PIGEON" afk off
	[ "$(tmux show-options -gv @pigeon-afk)" = 0 ]
}

@test "pigeon afk with no argument shows the status, and the rules" {
	write_config 'AFK_IDLE_MINUTES=5'
	run "$PIGEON" afk
	[ "$status" -eq 0 ]
	[[ $output == *"manual: off"* ]]
	[[ $output == *"when detached: off"* ]]
	[[ $output == *"idle minutes: 5"* ]]
}

@test "pigeon afk with anything else is a usage error" {
	run "$PIGEON" afk maybe
	[ "$status" -eq 2 ]
	[ "$(tmux show-options -gv @pigeon-afk)" = 0 ]
}

@test "manual AFK holds whatever the rules say" {
	tmux set-option -g @pigeon-afk 1
	attach_viewer
	[ "$(effective)" = "on (manual)" ]
}

@test "with both rules off, only manual AFK counts" {
	[ "$(effective)" = off ]
}

@test "AFK_WHEN_DETACHED: AFK with no client attached, not with one" {
	write_config 'AFK_WHEN_DETACHED=on'
	[ "$(effective)" = "on (detached)" ]
	attach_viewer
	[ "$(effective)" = off ]
}

@test "AFK_IDLE_MINUTES: AFK once no client has had input for N minutes" {
	write_config 'AFK_IDLE_MINUTES=10'
	attach_viewer
	stub_date_after 9
	[ "$(effective)" = off ]
	stub_date_after 11
	[ "$(effective)" = "on (idle)" ]
}

@test "AFK_IDLE_MINUTES: with no client attached, no client has had input, so it holds" {
	write_config 'AFK_IDLE_MINUTES=10'
	[ "$(effective)" = "on (idle)" ]
}

@test "AFK_IDLE_MINUTES: the newest client's input counts" {
	write_config 'AFK_IDLE_MINUTES=1'
	attach_viewer
	first=$(tmux list-clients -F '#{client_activity}')
	# A second client attaches at least 2 s later, so its input is newer.
	wait_for "the clock to pass $((first + 2))" clock_past $((first + 2))
	tmux -L "$VIEWER_SERVER" new-window -d -t v "env -u TMUX tmux -u -S '$TEST_SOCKET' attach-session -t s"
	wait_for "the second client" clients_attached 2
	# 61 s after the first client's input, but under 60 after the second's.
	STUB_BIN=$BATS_TEST_TMPDIR/stub
	mkdir -p "$STUB_BIN"
	printf '#!/bin/sh\necho %s\n' "$((first + 61))" >"$STUB_BIN/date"
	chmod +x "$STUB_BIN/date"
	[ "$(effective)" = off ]
}

# clock_past T: true once the clock reads more than T seconds.
clock_past() {
	[ "$(date +%s)" -gt "$1" ]
}

@test "status shows effective AFK and why" {
	write_config 'AFK_WHEN_DETACHED=on'
	run "$PIGEON" status
	[[ $output == *"AFK      on (detached); manual: off, when detached: on, idle minutes: 0"* ]]
}
