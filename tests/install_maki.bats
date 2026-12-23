#!/usr/bin/env bats
# `pigeon install maki` and `uninstall maki`: a symlink in maki's package
# directory, in a private XDG_DATA_HOME. The rules that this link shares with
# OpenCode's have their tests in install_opencode.bats.

load helpers

setup() {
	pigeon_test_setup
	PACK=$XDG_DATA_HOME/maki/site/pack
	LINK=$PACK/pigeon/start/pigeon
	TARGET=$PIGEON_ROOT/integrations/maki
}

teardown() {
	pigeon_test_teardown
}

@test "install links this checkout's package into maki's packages" {
	run "$PIGEON" install maki
	[ "$status" -eq 0 ]
	[[ $output == *"maki: $LINK -> $TARGET"* ]]
	[[ $output == *"/reload"* ]]
	[ "$(readlink "$LINK")" = "$TARGET" ]
	# What maki looks for in a package: its manifest, and its entry points.
	[ -f "$LINK/plugin.toml" ]
	[ -f "$LINK/plugin/pigeon.lua" ]
}

@test "with no XDG_DATA_HOME, maki's data is in ~/.local/share" {
	unset XDG_DATA_HOME
	link=$HOME/.local/share/maki/site/pack/pigeon/start/pigeon
	run "$PIGEON" install maki
	[ "$status" -eq 0 ]
	[ "$(readlink "$link")" = "$TARGET" ]
	run "$PIGEON" status
	[[ $output == *"maki     installed as $link, from this checkout"* ]]
}

@test "install replaces a stale checkout's package, and leaves one that isn't Pigeon's" {
	mkdir -p "${LINK%/*}"
	ln -s /old/pigeon/integrations/maki "$LINK"
	run "$PIGEON" install maki
	[ "$status" -eq 0 ]
	[ "$(readlink "$LINK")" = "$TARGET" ]
	# Another harness's part of Pigeon is not maki's.
	ln -sfn /old/pigeon/integrations/opencode "$LINK"
	run "$PIGEON" install maki
	[ "$status" -eq 1 ]
	[[ $output == *"is not Pigeon's; left as it is"* ]]
	[ "$(readlink "$LINK")" = /old/pigeon/integrations/opencode ]
}

@test "uninstall removes the link and the directories install made for it" {
	mkdir -p "$PACK/other/start/theirs"
	"$PIGEON" install maki
	run "$PIGEON" uninstall maki
	[ "$status" -eq 0 ]
	[[ $output == *"maki: removed $LINK"* ]]
	[ ! -e "$PACK/pigeon" ]
	[ -d "$PACK/other/start/theirs" ]
	[ -f "$TARGET/plugin.toml" ]
	run "$PIGEON" uninstall maki
	[ "$status" -eq 0 ]
	[[ $output == *"nothing to remove"* ]]
}

@test "uninstall leaves nothing in a data directory that had no maki" {
	mkdir -p "$XDG_DATA_HOME"
	"$PIGEON" install maki
	run "$PIGEON" uninstall maki
	[ "$status" -eq 0 ]
	[ -d "$XDG_DATA_HOME" ]
	[ -z "$(ls -A "$XDG_DATA_HOME")" ]
}

@test "uninstall keeps what else is in the link's directories" {
	"$PIGEON" install maki
	mkdir -p "$PACK/pigeon/start/theirs"
	run "$PIGEON" uninstall maki
	[ "$status" -eq 0 ]
	[ ! -L "$LINK" ]
	[ -d "$PACK/pigeon/start/theirs" ]
	mkdir "$LINK"
	run "$PIGEON" uninstall maki
	[ "$status" -eq 1 ]
	[ -d "$LINK" ]
}

@test "status says whether maki loads this checkout's package" {
	# With all else in order, the exit status is the link's.
	load_pigeon_tmux
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"maki     not installed ($LINK)"* ]]
	"$PIGEON" install maki
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"maki     installed as $LINK, from this checkout"* ]]
	ln -sfn /stale/pigeon/integrations/maki "$LINK"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"links another checkout: /stale/pigeon/integrations/maki; run: pigeon install maki"* ]]
	rm "$LINK"
	mkdir "$LINK"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"maki     $LINK is not Pigeon's plugin"* ]]
}
