#!/usr/bin/env bats
# The config file: parsed, never sourced; defaults, quoting, comments,
# warnings, and the mode check.

load helpers

setup() {
	pigeon_test_setup
}

teardown() {
	pigeon_test_teardown
}

# load_config: runs pigeon_config_load in a subshell and prints every CFG_
# variable, then the warnings.
load_config() {
	bash -c '. "$1/lib/common.sh"; . "$1/lib/config.sh"; pigeon_config_load
		for k in $PIGEON_CONFIG_KEYS; do v=CFG_$k; printf "%s=[%s]\n" "$k" "${!v}"; done
		printf "%s" "$PIGEON_CONFIG_WARNINGS"' _ "$PIGEON_ROOT"
}

@test "with no config file, everything has its default and nothing warns" {
	run load_config
	[ "$status" -eq 0 ]
	[[ $output == *"NTFY_SERVER=[https://ntfy.sh]"* ]]
	[[ $output == *"NTFY_TOPIC=[]"* ]]
	[[ $output == *"NTFY_STATES=[needs-input,needs-approval,done]"* ]]
	[[ $output == *"NTFY_DELAY=[10]"* ]]
	[[ $output == *"METHOD_NTFY=[afk]"* ]]
	[[ $output == *"AFK_WHEN_DETACHED=[off]"* ]]
	[[ $output == *"AFK_IDLE_MINUTES=[0]"* ]]
	[[ $output != *"$PIGEON_CONFIG:"* ]]
}

@test "config.example parses with no warning" {
	mkdir -p "${PIGEON_CONFIG%/*}"
	cp "$PIGEON_ROOT/config.example" "$PIGEON_CONFIG"
	run load_config
	[[ $output == *"NTFY_SERVER=[https://ntfy.sh]"* ]]
	[[ $output == *"NTFY_TOPIC=[]"* ]]
	[[ $output == *"NTFY_DELAY=[10]"* ]]
	[[ $output != *"$PIGEON_CONFIG:"* ]]
}

@test "comments, inline comments, blank lines and spaces around the key" {
	write_config '# a comment' '' '   NTFY_TOPIC=abc   # my topic' 'NTFY_DELAY = 0' $'METHOD_NTFY=always\r'
	run load_config
	[[ $output == *"NTFY_TOPIC=[abc]"* ]]
	[[ $output == *"NTFY_DELAY=[0]"* ]]
	[[ $output == *"METHOD_NTFY=[always]"* ]]
	[[ $output != *"$PIGEON_CONFIG:"* ]]
}

@test "an empty value followed by a comment is empty, as in the shell" {
	# config.example's own NTFY_TOPIC line: a topic taken from it would send
	# pushes to a public topic named after the comment.
	write_config 'NTFY_TOPIC=                   # required to send' 'NTFY_TOKEN=#notacomment'
	run load_config
	[[ $output == *"NTFY_TOPIC=[]"* ]]
	[[ $output == *"NTFY_TOKEN=[#notacomment]"* ]]
}

@test "a # inside a value stays, and quotes keep spaces and a # after one" {
	write_config 'NTFY_PASSWORD=pass#word' "NTFY_USER='me and # you'  # comment" 'NTFY_TOKEN="tk_ #x"'
	run load_config
	[[ $output == *"NTFY_PASSWORD=[pass#word]"* ]]
	[[ $output == *"NTFY_USER=[me and # you]"* ]]
	[[ $output == *"NTFY_TOKEN=[tk_ #x]"* ]]
}

@test "the file is never run" {
	# shellcheck disable=SC2016 # the backticks are the point
	write_config "NTFY_TOPIC=\$(touch $BATS_TEST_TMPDIR/ran)" "touch $BATS_TEST_TMPDIR/ran2" 'NTFY_USER=`id`'
	run load_config
	[ ! -e "$BATS_TEST_TMPDIR/ran" ]
	[ ! -e "$BATS_TEST_TMPDIR/ran2" ]
	[[ $output == *"NTFY_TOPIC=[\$(touch $BATS_TEST_TMPDIR/ran)]"* ]]
	# shellcheck disable=SC2016 # literal backticks
	[[ $output == *'NTFY_USER=[`id`]'* ]]
	[[ $output == *"line 2 is not KEY=value"* ]]
}

@test "an unknown key and each bad value warn, and the key keeps its default" {
	write_config 'NTFY_TOPC=x' 'NTFY_DELAY=soon' 'METHOD_NTFY=sometimes' 'AFK_WHEN_DETACHED=yes' \
		'AFK_IDLE_MINUTES=-5' 'NTFY_STATES=done,running' 'NTFY_SERVER=ntfy.sh' "NTFY_TOKEN='open"
	run load_config
	[[ $output == *"line 1: unknown key NTFY_TOPC"* ]]
	[[ $output == *"line 2: NTFY_DELAY must be a whole number of seconds, not 'soon'"* ]]
	[[ $output == *"line 3: METHOD_NTFY must be always, afk or off, not 'sometimes'"* ]]
	[[ $output == *"line 4: AFK_WHEN_DETACHED must be on or off, not 'yes'"* ]]
	[[ $output == *"line 5: AFK_IDLE_MINUTES must be a whole number of minutes, not '-5'"* ]]
	[[ $output == *"line 6: NTFY_STATES can hold needs-input, needs-approval and done, not 'running'"* ]]
	[[ $output == *"line 7: NTFY_SERVER must start with https:// or http://, not 'ntfy.sh'"* ]]
	[[ $output == *"line 8: NTFY_TOKEN's quote is not closed"* ]]
	[[ $output == *"NTFY_DELAY=[10]"* ]]
	[[ $output == *"METHOD_NTFY=[afk]"* ]]
	[[ $output == *"NTFY_STATES=[needs-input,needs-approval,done]"* ]]
}

@test "NTFY_STATES takes needs-approval" {
	write_config 'NTFY_STATES=needs-approval'
	run load_config
	[[ $output == *"NTFY_STATES=[needs-approval]"* ]]
	[[ $output != *"$PIGEON_CONFIG:"* ]]
}

@test "a leading zero is decimal, and a trailing slash leaves the server" {
	write_config 'NTFY_DELAY=010' 'NTFY_SERVER=https://ntfy.example.com/'
	run load_config
	[[ $output == *"NTFY_DELAY=[10]"* ]]
	[[ $output == *"NTFY_SERVER=[https://ntfy.example.com]"* ]]
}

@test "the last line counts even with no newline" {
	mkdir -p "${PIGEON_CONFIG%/*}"
	printf 'NTFY_TOPIC=last' >"$PIGEON_CONFIG"
	run load_config
	[[ $output == *"NTFY_TOPIC=[last]"* ]]
}

@test "a config that group or others can read gets a warning" {
	write_config 'NTFY_TOPIC=x'
	run bash -c '. "$1/lib/common.sh"; . "$1/lib/config.sh"; pigeon_config_mode_warning; printf "%s" "$REPLY"' _ "$PIGEON_ROOT"
	[ -z "$output" ]
	chmod 640 "$PIGEON_CONFIG"
	run bash -c '. "$1/lib/common.sh"; . "$1/lib/config.sh"; pigeon_config_mode_warning; printf "%s" "$REPLY"' _ "$PIGEON_ROOT"
	[[ $output == *"can be read by group or others"*"chmod 600"* ]]
	chmod 604 "$PIGEON_CONFIG"
	run bash -c '. "$1/lib/common.sh"; . "$1/lib/config.sh"; pigeon_config_mode_warning; printf "%s" "$REPLY"' _ "$PIGEON_ROOT"
	[[ $output == *"can be read by group or others"* ]]
}

@test "status shows what the config says, and its warnings" {
	run "$PIGEON" status
	[[ $output == *"config   none at $PIGEON_CONFIG: tabs only, no pushes"* ]]
	write_config 'NTFY_TOPIC=abc' 'NTFY_DELAY=3' 'METHOD_NTFY=always'
	run "$PIGEON" status
	[[ $output == *"config   $PIGEON_CONFIG: ntfy always, to https://ntfy.sh, for needs-input,needs-approval,done, after 3 s"* ]]
	write_config 'NTFY_TOPIC=abc' 'NTFY_DELAY=never'
	chmod 644 "$PIGEON_CONFIG"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"NTFY_DELAY must be a whole number"* ]]
	[[ $output == *"can be read by group or others"* ]]
}
