#!/usr/bin/env bats
# `pigeon install pi` and `uninstall pi`, on a Pi settings.json in a private
# HOME, shaped like a real one: another extension, and other settings.

load helpers

setup() {
	pigeon_test_setup
	export HOME=$BATS_TEST_TMPDIR/home
	unset PI_CODING_AGENT_DIR
	SETTINGS=$HOME/.pi/agent/settings.json
	mkdir -p "${SETTINGS%/*}"
	cp "$BATS_TEST_DIRNAME/fixtures/pi/settings.json" "$SETTINGS"
	ORIGINAL=$BATS_TEST_TMPDIR/original.json
	cp "$SETTINGS" "$ORIGINAL"
	EXT=$PIGEON_ROOT/integrations/pi/pigeon.ts
}

teardown() {
	pigeon_test_teardown
}

exts() {
	jq -r '.extensions[]?' "${1:-$SETTINGS}"
}

@test "install adds this checkout's extension after the others, and keeps the rest" {
	run "$PIGEON" install pi
	[ "$status" -eq 0 ]
	[[ $output == *"pi: $SETTINGS loads $EXT"* ]]
	[ "$(exts)" = "/home/user/src/hangman/integrations/pi/hangman.ts
$EXT" ]
	diff <(jq -S 'del(.extensions)' "$ORIGINAL") <(jq -S 'del(.extensions)' "$SETTINGS")
}

@test "a second install, or one from another checkout, leaves one Pigeon extension" {
	jq '.extensions += ["/old/pigeon/integrations/pi/pigeon.ts"]' "$ORIGINAL" >"$SETTINGS"
	"$PIGEON" install pi
	"$PIGEON" install pi
	[ "$(exts | grep -c 'pigeon.ts$')" -eq 1 ]
	[ "$(exts | grep -c /old/pigeon)" -eq 0 ]
}

@test "install, then uninstall, leaves settings.json as it was under jq -S" {
	"$PIGEON" install pi
	run "$PIGEON" uninstall pi
	[ "$status" -eq 0 ]
	[[ $output == *"removed the Pigeon extension"* ]]
	diff <(jq -S . "$ORIGINAL") <(jq -S . "$SETTINGS")
}

@test "with no extensions list, install makes one and uninstall takes it away" {
	jq 'del(.extensions)' "$ORIGINAL" >"$SETTINGS"
	cp "$SETTINGS" "$ORIGINAL"
	"$PIGEON" install pi
	[ "$(exts)" = "$EXT" ]
	"$PIGEON" uninstall pi
	diff <(jq -S . "$ORIGINAL") <(jq -S . "$SETTINGS")
}

@test "uninstall with nothing installed changes nothing" {
	run "$PIGEON" uninstall pi
	[ "$status" -eq 0 ]
	[[ $output == *"loads no Pigeon extension"* ]]
	cmp "$ORIGINAL" "$SETTINGS"
}

@test "each change saves the previous version first" {
	"$PIGEON" install pi
	backup=$(find "$XDG_STATE_HOME/pigeon/backups" -name 'pi-settings.json.*')
	cmp "$ORIGINAL" "$backup"
}

@test "a settings.json that isn't JSON, or whose extensions aren't a list, is left alone" {
	printf '{"extensions": \n' >"$SETTINGS"
	cp "$SETTINGS" "$BATS_TEST_TMPDIR/broken.json"
	run "$PIGEON" install pi
	[ "$status" -eq 1 ]
	cmp "$BATS_TEST_TMPDIR/broken.json" "$SETTINGS"
	printf '{"extensions": "one.ts"}\n' >"$SETTINGS"
	run "$PIGEON" install pi
	[ "$status" -eq 1 ]
	[ "$(cat "$SETTINGS")" = '{"extensions": "one.ts"}' ]
}

@test "PI_CODING_AGENT_DIR names another agent directory" {
	export PI_CODING_AGENT_DIR=$BATS_TEST_TMPDIR/agent
	"$PIGEON" install pi
	[ "$(exts "$PI_CODING_AGENT_DIR/settings.json")" = "$EXT" ]
	cmp "$ORIGINAL" "$SETTINGS"
}

@test "a symlinked settings.json stays a link" {
	mkdir -p "$BATS_TEST_TMPDIR/dotfiles"
	mv "$SETTINGS" "$BATS_TEST_TMPDIR/dotfiles/settings.json"
	ln -s "$BATS_TEST_TMPDIR/dotfiles/settings.json" "$SETTINGS"
	"$PIGEON" install pi
	[ -L "$SETTINGS" ]
	exts "$BATS_TEST_TMPDIR/dotfiles/settings.json" | grep -qxF "$EXT"
}

@test "install all wires Claude Code, Pi, OpenCode and maki, and uninstall all unwires them" {
	run "$PIGEON" install all
	[ "$status" -eq 0 ]
	[[ $output == *"claude: 10 hooks"* ]]
	[[ $output == *"pi: $SETTINGS loads $EXT"* ]]
	[[ $output == *"opencode: $XDG_CONFIG_HOME/opencode/plugins/pigeon -> "* ]]
	[[ $output == *"maki: $XDG_DATA_HOME/maki/site/pack/pigeon/start/pigeon -> "* ]]
	run "$PIGEON" uninstall all
	[ "$status" -eq 0 ]
	diff <(jq -S . "$ORIGINAL") <(jq -S . "$SETTINGS")
	[ ! -L "$XDG_CONFIG_HOME/opencode/plugins/pigeon" ]
	[ ! -L "$XDG_DATA_HOME/maki/site/pack/pigeon/start/pigeon" ]
}

@test "status says whether Pi loads this checkout's extension" {
	run "$PIGEON" status
	[[ $output == *"pi       not installed"* ]]
	"$PIGEON" install pi
	run "$PIGEON" status
	[[ $output == *"pi       installed in $SETTINGS, from this checkout"* ]]
	jq '.extensions += ["/stale/pigeon/integrations/pi/pigeon.ts"]' "$SETTINGS" >"$SETTINGS.new"
	mv "$SETTINGS.new" "$SETTINGS"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"loads another checkout: /stale/pigeon/integrations/pi/pigeon.ts"* ]]
}
