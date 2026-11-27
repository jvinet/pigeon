#!/usr/bin/env bats
# `pigeon install claude` and `uninstall claude`, on a settings.json in a
# private HOME. tests/fixtures/claude/settings.json has the shape of a real
# one: other hooks in the same events, a matcher of "", permissions and env.

load helpers

setup() {
	pigeon_test_setup
	export HOME=$BATS_TEST_TMPDIR/home
	unset CLAUDE_CONFIG_DIR
	SETTINGS=$HOME/.claude/settings.json
	mkdir -p "$HOME/.claude"
	cp "$BATS_TEST_DIRNAME/fixtures/claude/settings.json" "$SETTINGS"
	ORIGINAL=$BATS_TEST_TMPDIR/original.json
	cp "$SETTINGS" "$ORIGINAL"
	CMD="$PIGEON_ROOT/bin/pigeon hook claude"
}

teardown() {
	pigeon_test_teardown
}

# ours [FILE]: the Pigeon hook entries, one "EVENT|MATCHER|COMMAND" line each.
ours() {
	jq -r '.hooks // {} | to_entries[] | .key as $ev | .value[] | (.matcher // "-") as $m
		| .hooks[] | select(.command | test("bin/pigeon.? hook claude$")) | "\($ev)|\($m)|\(.command)"' "${1:-$SETTINGS}"
}

# without_ours FILE: FILE with Pigeon's groups removed, keys sorted.
without_ours() {
	jq -S '.hooks |= (map_values(map(select(any(.hooks[]; .command | test("bin/pigeon.? hook claude$")) | not))) | with_entries(select(.value != [])))' "$1"
}

@test "install adds one hook per event, each running this checkout, synchronous, with a 5 s timeout" {
	run "$PIGEON" install claude
	[ "$status" -eq 0 ]
	[[ $output == *"claude: 10 hooks in $SETTINGS run $CMD"* ]]
	[ "$(ours | wc -l)" -eq 10 ]
	[ "$(ours | cut -d'|' -f1 | sort -u | wc -l)" -eq 10 ]
	[ "$(ours | grep -cv "|$CMD\$")" -eq 0 ]
	ours | grep -qx "PreToolUse|AskUserQuestion|ExitPlanMode|$CMD"
	ours | grep -qx "Notification|permission_prompt|elicitation_dialog|elicitation_url_dialog|idle_prompt|$CMD"
	[ "$(jq '[.hooks[][].hooks[] | select(.command | test("bin/pigeon")) | select(.timeout == 5 and .type == "command" and (has("async") | not))] | length' "$SETTINGS")" -eq 10 ]
}

@test "install keeps everything else in settings.json as it was" {
	"$PIGEON" install claude
	diff <(jq -S . "$ORIGINAL") <(without_ours "$SETTINGS")
}

@test "a second install replaces Pigeon's hooks rather than adding more" {
	"$PIGEON" install claude
	"$PIGEON" install claude
	[ "$(ours | wc -l)" -eq 10 ]
	diff <(jq -S . "$ORIGINAL") <(without_ours "$SETTINGS")
}

@test "install replaces the hooks of another checkout" {
	jq '.hooks.Stop += [{"hooks": [{"type": "command", "command": "/old/pigeon/bin/pigeon hook claude", "timeout": 5}]}]' \
		"$ORIGINAL" >"$SETTINGS"
	"$PIGEON" install claude
	[ "$(ours | wc -l)" -eq 10 ]
	[ "$(grep -c /old/pigeon "$SETTINGS")" -eq 0 ]
}

@test "install, then uninstall, leaves settings.json as it was under jq -S" {
	"$PIGEON" install claude
	run "$PIGEON" uninstall claude
	[ "$status" -eq 0 ]
	[[ $output == *"removed 10 hooks"* ]]
	diff <(jq -S . "$ORIGINAL") <(jq -S . "$SETTINGS")
}

@test "uninstall removes Pigeon's hooks from any group, and leaves the rest of the group" {
	"$PIGEON" install claude
	# Someone moved Pigeon's Stop hook into their own group.
	jq '.hooks.Stop |= [.[0] | .hooks += [{"type": "command", "command": "'"$CMD"'"}]]' "$SETTINGS" >"$SETTINGS.new"
	mv "$SETTINGS.new" "$SETTINGS"
	"$PIGEON" uninstall claude
	[ -z "$(ours)" ]
	diff <(jq -S . "$ORIGINAL") <(jq -S . "$SETTINGS")
}

@test "uninstall with nothing installed changes nothing" {
	run "$PIGEON" uninstall claude
	[ "$status" -eq 0 ]
	[[ $output == *"has no Pigeon hooks"* ]]
	cmp "$ORIGINAL" "$SETTINGS"
}

@test "each change saves the previous version first" {
	"$PIGEON" install claude
	cp "$SETTINGS" "$BATS_TEST_TMPDIR/installed.json"
	"$PIGEON" uninstall claude
	backups=$(find "$XDG_STATE_HOME/pigeon/backups" -name 'claude-settings.json.*' | sort)
	[ "$(printf '%s\n' "$backups" | wc -l)" -eq 2 ]
	cmp "$ORIGINAL" "$(printf '%s\n' "$backups" | head -1)"
	cmp "$BATS_TEST_TMPDIR/installed.json" "$(printf '%s\n' "$backups" | tail -1)"
}

@test "a settings.json that isn't JSON is left alone, and install fails" {
	printf '{"hooks": {\n' >"$SETTINGS"
	cp "$SETTINGS" "$BATS_TEST_TMPDIR/broken.json"
	run "$PIGEON" install claude
	[ "$status" -eq 1 ]
	[[ $output == *"was left as it was"* ]]
	cmp "$BATS_TEST_TMPDIR/broken.json" "$SETTINGS"
	[ -z "$(find "$HOME/.claude" -name '.settings.json.pigeon.*')" ]
}

@test "a settings.json whose hooks aren't an object is left alone" {
	printf '{"hooks": []}\n' >"$SETTINGS"
	run "$PIGEON" install claude
	[ "$status" -eq 1 ]
	[ "$(cat "$SETTINGS")" = '{"hooks": []}' ]
}

@test "with no settings.json, install creates one" {
	rm "$SETTINGS"
	"$PIGEON" install claude
	[ "$(ours | wc -l)" -eq 10 ]
	"$PIGEON" uninstall claude
	[ "$(jq -c . "$SETTINGS")" = '{}' ]
}

@test "a symlinked settings.json stays a link, and its target changes" {
	mkdir -p "$BATS_TEST_TMPDIR/dotfiles"
	mv "$SETTINGS" "$BATS_TEST_TMPDIR/dotfiles/settings.json"
	ln -s ../../dotfiles/settings.json "$SETTINGS"
	"$PIGEON" install claude
	[ -L "$SETTINGS" ]
	[ "$(ours "$BATS_TEST_TMPDIR/dotfiles/settings.json" | wc -l)" -eq 10 ]
}

@test "the file's mode is kept" {
	chmod 600 "$SETTINGS"
	"$PIGEON" install claude
	[ -n "$(find "$SETTINGS" -prune -perm 600)" ]
	chmod 644 "$SETTINGS"
	"$PIGEON" uninstall claude
	[ -n "$(find "$SETTINGS" -prune -perm 644)" ]
}

@test "CLAUDE_CONFIG_DIR names another settings directory" {
	export CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/elsewhere
	"$PIGEON" install claude
	[ "$(ours "$CLAUDE_CONFIG_DIR/settings.json" | wc -l)" -eq 10 ]
	cmp "$ORIGINAL" "$SETTINGS"
}

@test "a checkout path the shell would split is quoted, and the hook runs" {
	copy="$BATS_TEST_TMPDIR/my pigeon"
	mkdir -p "$copy"
	cp -R "$PIGEON_ROOT/bin" "$PIGEON_ROOT/lib" "$PIGEON_ROOT/integrations" "$copy/"
	"$copy/bin/pigeon" install claude
	cmd=$(jq -r '[.hooks.Stop[].hooks[].command | select(test("bin/pigeon"))][0]' "$SETTINGS")
	[ "$cmd" = "'$copy/bin/pigeon' hook claude" ]
	[ "$(ours | wc -l)" -eq 10 ]
	# Run it as Claude Code would: through a shell, with a payload on stdin.
	CLAUDE_PID=$(tmux display-message -p -t %0 '#{pane_pid}') TMUX_PANE=%0 \
		sh -c "$cmd" <"$BATS_TEST_DIRNAME/fixtures/claude/stop.json"
	[ "$(opt %0 @pigeon-state)" = done ]
	"$copy/bin/pigeon" uninstall claude
	diff <(jq -S . "$ORIGINAL") <(jq -S . "$SETTINGS")
}

@test "status says whether Claude Code runs this checkout" {
	run "$PIGEON" status
	[[ $output == *"claude   not installed"* ]]
	"$PIGEON" install claude
	run "$PIGEON" status
	[[ $output == *"claude   installed in $SETTINGS, from this checkout"* ]]
	sed -i.bak "s|$PIGEON_ROOT|/stale/copy|" "$SETTINGS"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"runs another checkout: /stale/copy/bin/pigeon hook claude"* ]]
}

@test "status names the events whose hook is missing" {
	"$PIGEON" install claude
	jq 'del(.hooks.StopFailure)' "$SETTINGS" >"$SETTINGS.new" && mv "$SETTINGS.new" "$SETTINGS"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"lacks hooks for: StopFailure"* ]]
}

@test "a harness Pigeon doesn't know is a usage error" {
	run "$PIGEON" install codex
	[ "$status" -eq 2 ]
	cmp "$ORIGINAL" "$SETTINGS"
}
