#!/usr/bin/env bats
# `pigeon install opencode` and `uninstall opencode`: a symlink in OpenCode's
# plugins directory, in a private XDG_CONFIG_HOME.

load helpers

setup() {
	pigeon_test_setup
	export HOME=$BATS_TEST_TMPDIR/home
	mkdir -p "$HOME"
	LINK=$XDG_CONFIG_HOME/opencode/plugins/pigeon
	TARGET=$PIGEON_ROOT/integrations/opencode
}

teardown() {
	pigeon_test_teardown
}

@test "install links this checkout's plugin directory into OpenCode's plugins" {
	run "$PIGEON" install opencode
	[ "$status" -eq 0 ]
	[[ $output == *"opencode: $LINK -> $TARGET"* ]]
	[ -L "$LINK" ]
	[ "$(readlink "$LINK")" = "$TARGET" ]
	[ -f "$LINK/tui.ts" ]
}

@test "a second install, or one over another checkout's link, even a dangling one, leaves one link to here" {
	# Run from a copy of the checkout: a broken install that followed the link
	# writes into the checkout it runs from, and must not damage this one.
	copy=$BATS_TEST_TMPDIR/checkout
	mkdir -p "$copy"
	cp -R "$PIGEON_ROOT/bin" "$PIGEON_ROOT/lib" "$PIGEON_ROOT/integrations" "$copy/"
	target=$copy/integrations/opencode
	mkdir -p "${LINK%/*}"
	ln -s /old/pigeon/integrations/opencode "$LINK"
	"$copy/bin/pigeon" install opencode
	"$copy/bin/pigeon" install opencode
	[ "$(readlink "$LINK")" = "$target" ]
	[ "$(find "${LINK%/*}" -mindepth 1 | wc -l)" -eq 1 ]
	# A link replaced without -n is followed, and lands inside the checkout.
	[ ! -e "$target/opencode" ]
	[ ! -L "$target/opencode" ]
}

@test "install leaves a pigeon entry that isn't Pigeon's alone" {
	mkdir -p "$LINK"
	: >"$LINK/mine.ts"
	run "$PIGEON" install opencode
	[ "$status" -eq 1 ]
	[[ $output == *"is not Pigeon's; left as it is"* ]]
	[ -f "$LINK/mine.ts" ]
	rm -r "$LINK"
	ln -s /somewhere/else "$LINK"
	run "$PIGEON" install opencode
	[ "$status" -eq 1 ]
	[ "$(readlink "$LINK")" = /somewhere/else ]
}

@test "uninstall removes the link, and nothing else" {
	mkdir -p "${LINK%/*}"
	: >"${LINK%/*}/other-plugin.ts"
	"$PIGEON" install opencode
	run "$PIGEON" uninstall opencode
	[ "$status" -eq 0 ]
	[ ! -e "$LINK" ]
	[ ! -L "$LINK" ]
	[ -f "${LINK%/*}/other-plugin.ts" ]
	[ -f "$TARGET/tui.ts" ]
}

@test "uninstall leaves an entry that isn't Pigeon's, and with nothing installed changes nothing" {
	run "$PIGEON" uninstall opencode
	[ "$status" -eq 0 ]
	[[ $output == *"nothing to remove"* ]]
	mkdir -p "$LINK"
	run "$PIGEON" uninstall opencode
	[ "$status" -eq 1 ]
	[ -d "$LINK" ]
	# A link of someone else's, which rm -f would remove.
	rmdir "$LINK"
	ln -s /somewhere/else "$LINK"
	run "$PIGEON" uninstall opencode
	[ "$status" -eq 1 ]
	[ "$(readlink "$LINK")" = /somewhere/else ]
}

@test "status says whether OpenCode loads this checkout's plugin" {
	# With all else in order, the exit status is the link's.
	load_pigeon_tmux
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"opencode not installed ($LINK)"* ]]
	"$PIGEON" install opencode
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"opencode installed as $LINK, from this checkout"* ]]
	ln -sfn /stale/pigeon/integrations/opencode "$LINK"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"links another checkout: /stale/pigeon/integrations/opencode"* ]]
	rm "$LINK"
	mkdir "$LINK"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"is not Pigeon's plugin"* ]]
}
