#!/usr/bin/env bats
# The commands for people: help, version, status and reset.

load helpers

setup() {
	pigeon_test_setup
}

teardown() {
	pigeon_test_teardown
}

@test "help lists the commands" {
	run "$PIGEON" help
	[ "$status" -eq 0 ]
	[[ $output == *"state <agent>"* ]]
	[[ $output == *"hook hangman <wait|end>"* ]]
	[[ $output == *"hook kingpin <running|questions|paused|stopped|ended|exit>"* ]]
	[[ $output == *"panes [--client CLIENT | --popup CLIENT]"* ]]
	[[ $output == *"reset"* ]]
	[[ $output == *"  version "* ]]
}

@test "help lists every option that pigeon state takes" {
	run "$PIGEON" help
	[ "$status" -eq 0 ]
	usage=$(sed -n "s/^PIGEON_STATE_USAGE='\(.*\)'\$/\1/p" "$PIGEON_ROOT/lib/state.sh")
	opts=$(printf '%s\n' "$usage" | grep -o '\[--[a-z]* [A-Z]*\]')
	# The shims pass --pid, so the list read from state.sh must hold it.
	[[ $opts == *"[--pid PID]"* ]]
	while IFS= read -r opt; do
		[[ $output == *"$opt"* ]] || {
			echo "help lacks $opt"
			return 1
		}
	done <<<"$opts"
}

# release: prints PIGEON_VERSION, as bin/pigeon sets it.
release() {
	sed -n 's/^PIGEON_VERSION=//p' "$PIGEON"
}

# copy_checkout DIR: copies bin/ and lib/, all that pigeon version runs, to
# DIR, so the test decides what git finds there.
copy_checkout() {
	mkdir -p "$1"
	cp -R "$PIGEON_ROOT/bin" "$PIGEON_ROOT/lib" "$1/"
}

# commit_all DIR: makes DIR a git repository with one commit of its files.
# The test's HOME has no git config, so the commit names its own author.
commit_all() {
	git -c init.defaultBranch=main init -q "$1"
	git -C "$1" add -A
	git -C "$1" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false commit -qm test
}

@test "version prints the release, and the commit of its git checkout" {
	[[ $(release) =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
	co=$BATS_TEST_TMPDIR/co
	copy_checkout "$co"
	commit_all "$co"
	commit=$(git -C "$co" rev-parse --short HEAD)
	run "$co/bin/pigeon" version
	[ "$status" -eq 0 ]
	[ "$output" = "pigeon $(release) ($commit)" ]
	# An untracked file changes nothing.
	touch "$co/notes.txt"
	run "$co/bin/pigeon" --version
	[ "$status" -eq 0 ]
	[ "$output" = "pigeon $(release) ($commit)" ]
}

@test "version marks a checkout whose tracked files changed -dirty" {
	co=$BATS_TEST_TMPDIR/co
	copy_checkout "$co"
	commit_all "$co"
	commit=$(git -C "$co" rev-parse --short HEAD)
	printf '# changed\n' >>"$co/lib/common.sh"
	run "$co/bin/pigeon" version
	[ "$status" -eq 0 ]
	[ "$output" = "pigeon $(release) ($commit-dirty)" ]
}

@test "version prints no commit for a copy that isn't a git checkout, even inside a repository" {
	outer=$BATS_TEST_TMPDIR/dotfiles
	copy_checkout "$outer/pigeon"
	run "$outer/pigeon/bin/pigeon" version
	[ "$status" -eq 0 ]
	[ "$output" = "pigeon $(release)" ]
	# A copy kept in another repository, such as your dotfiles, isn't at
	# that repository's commit.
	commit_all "$outer"
	run "$outer/pigeon/bin/pigeon" version
	[ "$status" -eq 0 ]
	[ "$output" = "pigeon $(release)" ]
}

@test "an unknown command exits 2 with the usage on stderr" {
	run "$PIGEON" fly
	[ "$status" -eq 2 ]
	[[ $output == *"unknown command: fly"* ]]
}

@test "reset clears every pane's state, every window's attention and manual AFK" {
	load_pigeon_tmux
	p=$(new_window w1)
	pstate %0 claude needs-input --wait x
	pstate "$p" pi done
	tmux set-option -p -t %0 @pigeon-bg ' bax4nwmsk'
	phangman "$p" wait K7QX
	tmux set-option -g @pigeon-afk 1
	run "$PIGEON" reset
	[ "$status" -eq 0 ]
	[[ $output == *"cleared 2 panes and 2 windows"* ]]
	[ -z "$(tmux list-panes -a -F '#{@pigeon-state}#{@pigeon-agent}#{@pigeon-wait}#{@pigeon-seq}#{@pigeon-attn}#{@pigeon-bg}#{@pigeon-hold}#{@pigeon-hold-seq}')" ]
	[ "$(tmux show-options -gv @pigeon-afk)" = 0 ]
	# Configuration stays.
	[ -n "$(tmux show-options -gv @pigeon-fmt-tab)" ]
}

@test "status lists the panes that have a state, and says pigeon.tmux is loaded from here" {
	load_pigeon_tmux
	p=$(new_window w1)
	pstate "$p" claude needs-input --wait 'Bash permission'
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"pigeon.tmux loaded from this checkout; AFK key: <prefix> BSpace, panes key: <prefix> P"* ]]
	[[ $output == *"$p"*"s:1"*"w1"*"claude"*"needs-input"*"Bash permission (attention)"* ]]
	[[ $output != *"%0 "* ]]
	[[ $output == *"manual: off"* ]]
}

@test "status lists a pane that holds a hangman request as needs-approval, with its code" {
	load_pigeon_tmux
	p=$(new_window w1)
	pstate "$p" claude running
	phangman "$p" wait K7QX
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"$p"*"s:1"*"w1"*"claude"*"needs-approval"*"hangman K7QX (attention)"* ]]
	# Needs-input shows over it, as in the tab.
	pstate "$p" claude needs-input --wait 'Bash permission'
	run "$PIGEON" status
	[[ $output == *"$p"*"needs-input"*"Bash permission"* ]]
}

# client_toml LINE...: writes hangman's client.toml under the test's config dir.
client_toml() {
	mkdir -p "$XDG_CONFIG_HOME/hangman"
	printf '%s\n' "$@" >"$XDG_CONFIG_HOME/hangman/client.toml"
}

@test "status: hangman's notify runs this checkout, from its path or a link on PATH" {
	load_pigeon_tmux
	run "$PIGEON" status
	[[ $output == *"hangman  not set up ($XDG_CONFIG_HOME/hangman/client.toml)"* ]]
	client_toml 'url = "http://broker:7700"'
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"has no notify, so a request waiting on you shows nothing; add: notify = [\"$PIGEON_ROOT/bin/pigeon\", \"hook\", \"hangman\"]"* ]]
	client_toml 'url = "http://broker:7700"' "notify = [\"$PIGEON_ROOT/bin/pigeon\", \"hook\", \"hangman\"]"
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"hangman  notify in $XDG_CONFIG_HOME/hangman/client.toml runs this checkout"* ]]
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	ln -s "$PIGEON_ROOT/bin/pigeon" "$BATS_TEST_TMPDIR/bin/pigeon"
	client_toml 'notify = ["pigeon", "hook", "hangman"]'
	PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"runs this checkout"* ]]
}

@test "status fails when hangman's notify runs another checkout" {
	load_pigeon_tmux
	mkdir -p "$BATS_TEST_TMPDIR/other/bin"
	printf '#!/bin/sh\n' >"$BATS_TEST_TMPDIR/other/bin/pigeon"
	chmod +x "$BATS_TEST_TMPDIR/other/bin/pigeon"
	client_toml "notify = [\"$BATS_TEST_TMPDIR/other/bin/pigeon\", \"hook\", \"hangman\"]"
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"notify runs $BATS_TEST_TMPDIR/other/bin/pigeon, not this checkout's $PIGEON_ROOT/bin/pigeon"* ]]
}

# kingpin_yaml LINE...: writes kingpin's config.yaml under the test's config dir.
kingpin_yaml() {
	mkdir -p "$XDG_CONFIG_HOME/kingpin"
	printf '%s\n' "$@" >"$XDG_CONFIG_HOME/kingpin/config.yaml"
}

@test "status: kingpin's notify runs this checkout, quoted or not, from its path or a link on PATH" {
	load_pigeon_tmux
	yaml=$XDG_CONFIG_HOME/kingpin/config.yaml
	run "$PIGEON" status
	[[ $output == *"kingpin  not set up ($yaml)"* ]]
	# A profile named notify is not the key.
	kingpin_yaml 'profiles:' '  notify: {harness: claude, model: opus}'
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"kingpin  $yaml has no notify, so a run shows nothing; add: notify: [\"$PIGEON_ROOT/bin/pigeon\", \"hook\", \"kingpin\"]"* ]]
	kingpin_yaml 'prompts: default' "notify: [\"$PIGEON_ROOT/bin/pigeon\", \"hook\", \"kingpin\"]  # Pigeon"
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"kingpin  notify in $yaml runs this checkout"* ]]
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	ln -s "$PIGEON_ROOT/bin/pigeon" "$BATS_TEST_TMPDIR/bin/pigeon"
	kingpin_yaml "notify: [ pigeon, 'hook', kingpin ]"
	PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"kingpin  notify in $yaml runs this checkout"* ]]
}

@test "status: kingpin's notify that status can't read, or that runs another hook, is no failure" {
	load_pigeon_tmux
	yaml=$XDG_CONFIG_HOME/kingpin/config.yaml
	kingpin_yaml 'notify:' "  - $PIGEON_ROOT/bin/pigeon" '  - hook' '  - kingpin'
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"kingpin  $yaml's notify is not a list on one line, which status can't read: notify:"* ]]
	kingpin_yaml "notify: [\"$PIGEON_ROOT/bin/pigeon\", \"hook\", \"hangman\"]"
	run "$PIGEON" status
	[ "$status" -eq 0 ]
	[[ $output == *"kingpin  $yaml's notify doesn't run pigeon hook kingpin"* ]]
}

@test "status fails when kingpin's notify runs another checkout, and reads \$KINGPIN_CONFIG" {
	load_pigeon_tmux
	mkdir -p "$BATS_TEST_TMPDIR/other/bin"
	printf '#!/bin/sh\n' >"$BATS_TEST_TMPDIR/other/bin/pigeon"
	chmod +x "$BATS_TEST_TMPDIR/other/bin/pigeon"
	printf 'notify: ["%s", "hook", "kingpin"]\n' "$BATS_TEST_TMPDIR/other/bin/pigeon" >"$BATS_TEST_TMPDIR/kingpin.yaml"
	KINGPIN_CONFIG=$BATS_TEST_TMPDIR/kingpin.yaml run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"kingpin  $BATS_TEST_TMPDIR/kingpin.yaml's notify runs $BATS_TEST_TMPDIR/other/bin/pigeon, not this checkout's $PIGEON_ROOT/bin/pigeon"* ]]
}

@test "status fails when pigeon.tmux is not loaded" {
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"pigeon.tmux is not loaded; add to ~/.tmux.conf: run-shell '$PIGEON_ROOT/pigeon.tmux'"* ]]
}

@test "status fails when pigeon.tmux was loaded from another checkout" {
	load_pigeon_tmux
	tmux set-option -g @pigeon-root /somewhere/else
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"loaded from /somewhere/else, not from this checkout"* ]]
}

@test "pigeon run through a symlink, as from PATH, finds its checkout" {
	load_pigeon_tmux
	mkdir -p "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/rel/bin"
	# An absolute link, as `ln -s <checkout>/bin/pigeon ~/.local/bin/pigeon`
	# makes, and a relative link to that link, both run from another directory.
	ln -s "$PIGEON_ROOT/bin/pigeon" "$BATS_TEST_TMPDIR/bin/pigeon"
	ln -s ../../bin/pigeon "$BATS_TEST_TMPDIR/rel/bin/pigeon"
	for link in "$BATS_TEST_TMPDIR/bin/pigeon" "$BATS_TEST_TMPDIR/rel/bin/pigeon"; do
		run bash -c 'cd / && exec "$0" status' "$link"
		[ "$status" -eq 0 ]
		[[ $output == *"pigeon.tmux loaded from this checkout"* ]]
	done
}

@test "status fails when there is no tmux server" {
	kill_test_server
	run "$PIGEON" status
	[ "$status" -eq 1 ]
	[[ $output == *"no server"* ]]
}

@test "a test never reads your real Claude Code, Pi, maki or kingpin settings" {
	run "$PIGEON" status
	[[ $output == *"claude   not installed ($BATS_TEST_TMPDIR/home/.claude/settings.json)"* ]]
	[[ $output == *"pi       not installed ($BATS_TEST_TMPDIR/home/.pi/agent/settings.json)"* ]]
	[[ $output == *"maki     not installed ($BATS_TEST_TMPDIR/data/maki/"* ]]
	[[ $output == *"kingpin  not set up ($XDG_CONFIG_HOME/kingpin/config.yaml)"* ]]
}

@test "a test's teardown ends what its panes started, even a job in a group of its own" {
	# As the child-agent and hangman tests start one. 300 s, not 100000: if
	# this rule breaks, the job it leaks is gone in five minutes.
	pidfile=$BATS_TEST_TMPDIR/job.pid
	tmux new-window -d -t s -n w1 "bash --norc -c 'set -m; sleep 300 & echo \$! >$pidfile; wait'"
	wait_for "the job's pid" test -s "$pidfile"
	job=$(cat "$pidfile")
	# With run, as bats calls teardown: not under set -e. The server exits by
	# itself once its panes' processes end, and the kill-server after fails.
	run pigeon_test_teardown
	[ "$status" -eq 0 ]
	wait_for "the job to end" process_gone "$job"
}
