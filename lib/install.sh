# shellcheck shell=bash
# `pigeon install` and `pigeon uninstall`: wire Pigeon into each harness, and
# take it out again. For Claude Code and Pi, each edits one file. It saves a
# copy in $PIGEON_STATE_DIR/backups first, and replaces the file in one step,
# only after jq has parsed the new version. For OpenCode and maki, install makes
# one symlink. Uninstall removes exactly what install added.

PIGEON_HARNESSES="claude pi opencode hax maki"
: "${PIGEON_STATE_DIR:=${XDG_STATE_HOME:-$HOME/.local/state}/pigeon}"

# A Claude Code hook entry is Pigeon's when its command runs bin/pigeon hook
# claude, from any checkout, so installing from a new one replaces a stale
# entry rather than adding a second.
PIGEON_CLAUDE_IS_OURS='def is_pigeon: (.command? // "") | type == "string" and test("bin/pigeon'"'"'?[[:space:]]+hook[[:space:]]+claude[[:space:]]*$");'

# Removes Pigeon's hook entries, then each matcher group and each event that
# held one and is left empty. Groups and events it never touched stay as they
# were, empty or not.
# shellcheck disable=SC2016 # $before is a jq variable
PIGEON_CLAUDE_STRIP="$PIGEON_CLAUDE_IS_OURS"'
def has_pigeon: (.hooks? // []) | any(.[]; is_pigeon);
def strip_pigeon:
  if (.hooks | type) == "object" then
    .hooks as $before
    | .hooks |= with_entries(
        if (.value | type) == "array" and any(.value[]; has_pigeon) then
          .value |= map(if has_pigeon then (.hooks |= map(select(is_pigeon | not))) | select(.hooks | length > 0) else . end)
          | select(.value | length > 0)
        else . end)
    | if .hooks == {} and $before != {} then del(.hooks) else . end
  else . end;'

# pigeon_install_cmd install|uninstall HARNESS: the command.
pigeon_install_cmd() {
	local action=$1 which=${2-} h rc=0
	case $which in
	all) which=$PIGEON_HARNESSES ;;
	claude | pi | opencode | hax | maki) ;;
	*)
		printf 'usage: pigeon %s <claude|pi|opencode|hax|maki|all>\n' "$action" >&2
		return 2
		;;
	esac
	if ! command -v jq >/dev/null 2>&1; then
		printf 'pigeon %s: jq is not installed\n' "$action" >&2
		return 1
	fi
	for h in $which; do
		"pigeon_${action}_$h" || rc=1
	done
	return "$rc"
}

# pigeon_resolve_link PATH: prints PATH with every symlink followed, so a
# settings file that is a link into a dotfiles repo stays a link.
pigeon_resolve_link() {
	local path=$1 link
	while [ -L "$path" ]; do
		link=$(readlink "$path")
		case $link in
		/*) path=$link ;;
		*) path=${path%/*}/$link ;;
		esac
	done
	printf '%s\n' "$path"
}

# pigeon_rewrite_json FILE NAME PROGRAM [JQ ARGS]: replaces FILE with the
# output of jq PROGRAM run on it, or on {} when FILE is missing or empty. A
# copy is saved first as backups/NAME.<time>. The new version goes to a temp
# file beside FILE, which takes FILE's mode, and replaces FILE only after jq
# has parsed it as an object.
pigeon_rewrite_json() {
	local file=$1 name=$2 program=$3 target dir tmp backup
	shift 3
	target=$(pigeon_resolve_link "$file")
	dir=${target%/*}
	mkdir -p "$dir" "$PIGEON_STATE_DIR/backups" || return 1
	tmp=$(mktemp "$dir/.${target##*/}.pigeon.XXXXXX") || return 1
	if [ -s "$target" ]; then
		backup=$PIGEON_STATE_DIR/backups/$name.$(date +%Y%m%dT%H%M%S).$$
		if ! cp -p "$target" "$backup" || ! cp -p "$target" "$tmp" ||
			! jq "$@" "$program" "$target" >"$tmp"; then
			rm -f "$tmp"
			printf 'pigeon: %s was left as it was\n' "$file" >&2
			return 1
		fi
		PIGEON_BACKUP=$backup
	else
		PIGEON_BACKUP=""
		if ! printf '{}\n' | jq "$@" "$program" >"$tmp"; then
			rm -f "$tmp"
			return 1
		fi
	fi
	if ! jq -e 'type == "object"' "$tmp" >/dev/null 2>&1; then
		rm -f "$tmp"
		printf 'pigeon: the new %s did not parse; %s was left as it was\n' "${target##*/}" "$file" >&2
		return 1
	fi
	mv -f "$tmp" "$target"
}

# pigeon_checkout: prints this checkout's absolute path, symlinks resolved.
pigeon_checkout() {
	(cd "$PIGEON_ROOT" && pwd -P)
}

# pigeon_claude_settings: prints the path of Claude Code's user settings.
pigeon_claude_settings() {
	printf '%s/settings.json\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
}

# pigeon_bin_word: prints this checkout's bin/pigeon as one shell word,
# single-quoted only when the shell needs it.
pigeon_bin_word() {
	local bin
	bin=$(pigeon_checkout)/bin/pigeon
	case $bin in
	*[!A-Za-z0-9_./+-]*) bin="'${bin//\'/\'\\\'\'}'" ;;
	esac
	printf '%s\n' "$bin"
}

# pigeon_claude_command: prints the hook command install writes.
pigeon_claude_command() {
	printf '%s hook claude\n' "$(pigeon_bin_word)"
}

pigeon_install_claude() {
	local file cmd n
	file=$(pigeon_claude_settings)
	cmd=$(pigeon_claude_command)
	# shellcheck disable=SC2016 # $tpl, $e and $bin are jq variables
	pigeon_rewrite_json "$file" claude-settings.json "$PIGEON_CLAUDE_STRIP"'
strip_pigeon
| if (.hooks // {} | type) != "object" then error("hooks is not an object") else . end
| reduce ($tpl[0].hooks | to_entries[]) as $e (.;
    .hooks[$e.key] = ((.hooks[$e.key] // []) + ($e.value | map(.hooks |= map(.command |= sub("^@PIGEON@"; $bin))))))' \
		--slurpfile tpl "$PIGEON_ROOT/integrations/claude/hooks.json" --arg bin "$(pigeon_bin_word)" || return 1
	n=$(jq "$PIGEON_CLAUDE_IS_OURS"' [.hooks[]?[]?.hooks[]? | select(is_pigeon)] | length' "$file")
	printf 'claude: %s hooks in %s run %s\n' "$n" "$file" "$cmd"
	[ -z "$PIGEON_BACKUP" ] || printf '        the previous version is saved as %s\n' "$PIGEON_BACKUP"
}

pigeon_uninstall_claude() {
	local file before after
	file=$(pigeon_claude_settings)
	if [ ! -s "$file" ]; then
		printf 'claude: nothing to remove; %s does not exist\n' "$file"
		return 0
	fi
	before=$(jq "$PIGEON_CLAUDE_IS_OURS"' [.hooks[]?[]?.hooks[]? | select(is_pigeon)] | length' "$file") || return 1
	if [ "$before" = 0 ]; then
		printf 'claude: nothing to remove; %s has no Pigeon hooks\n' "$file"
		return 0
	fi
	pigeon_rewrite_json "$file" claude-settings.json "$PIGEON_CLAUDE_STRIP strip_pigeon" || return 1
	after=$(jq "$PIGEON_CLAUDE_IS_OURS"' [.hooks[]?[]?.hooks[]? | select(is_pigeon)] | length' "$file")
	printf 'claude: removed %d hooks from %s\n' "$((before - after))" "$file"
	printf '        the previous version is saved as %s\n' "$PIGEON_BACKUP"
}

# pigeon_claude_wiring: one line for `pigeon status` on Claude Code's hooks.
# Returns 1 when they are installed but wrong: a stale checkout, or an event
# missing.
pigeon_claude_wiring() {
	local file want have events missing="" stale ev
	file=$(pigeon_claude_settings)
	want=$(pigeon_claude_command)
	if [ ! -s "$file" ] || ! command -v jq >/dev/null 2>&1; then
		printf 'claude   not installed (%s)\n' "$file"
		return 0
	fi
	have=$(jq -r "$PIGEON_CLAUDE_IS_OURS"' [.hooks // {} | to_entries[] | .key as $ev | .value[]?.hooks[]? | select(is_pigeon) | "\($ev)|\(.command)"] | .[]' "$file" 2>/dev/null)
	if [ -z "$have" ]; then
		printf 'claude   not installed (%s)\n' "$file"
		return 0
	fi
	stale=$(printf '%s\n' "$have" | while IFS= read -r line; do
		[ "${line#*|}" = "$want" ] || printf '%s\n' "${line#*|}"
	done | sort -u)
	if [ -n "$stale" ]; then
		printf 'claude   %s runs another checkout: %s; run: pigeon install claude\n' "$file" "$(printf '%s' "$stale" | tr '\n' ' ')"
		return 1
	fi
	events=$(jq -r '.hooks | keys[]' "$PIGEON_ROOT/integrations/claude/hooks.json")
	for ev in $events; do
		case "
$have" in
		*"
$ev|"*) ;;
		*) missing="$missing $ev" ;;
		esac
	done
	if [ -n "$missing" ]; then
		printf 'claude   %s lacks hooks for:%s; run: pigeon install claude\n' "$file" "$missing"
		return 1
	fi
	printf 'claude   installed in %s, from this checkout\n' "$file"
}

# Pi: integrations/pi/pigeon.ts, listed in "extensions" in
# ~/.pi/agent/settings.json ($PI_CODING_AGENT_DIR moves the directory). An
# entry is Pigeon's when it is a path to integrations/pi/pigeon.ts, from any
# checkout, so installing from a new one replaces a stale entry.
PIGEON_PI_IS_OURS='def is_pigeon: type == "string" and test("(^|/)integrations/pi/pigeon\\.ts$");'

pigeon_pi_settings() {
	printf '%s/settings.json\n' "${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
}

pigeon_pi_extension() {
	printf '%s/integrations/pi/pigeon.ts\n' "$(pigeon_checkout)"
}

pigeon_install_pi() {
	local file ext
	file=$(pigeon_pi_settings)
	ext=$(pigeon_pi_extension)
	# shellcheck disable=SC2016 # $ext is a jq variable
	pigeon_rewrite_json "$file" pi-settings.json "$PIGEON_PI_IS_OURS"'
if (.extensions // [] | type) != "array" then error("extensions is not an array") else . end
| .extensions = ((.extensions // []) | map(select(is_pigeon | not))) + [$ext]' --arg ext "$ext" || return 1
	printf 'pi: %s loads %s\n' "$file" "$ext"
	[ -z "$PIGEON_BACKUP" ] || printf '    the previous version is saved as %s\n' "$PIGEON_BACKUP"
}

pigeon_uninstall_pi() {
	local file before
	file=$(pigeon_pi_settings)
	if [ ! -s "$file" ]; then
		printf 'pi: nothing to remove; %s does not exist\n' "$file"
		return 0
	fi
	before=$(jq "$PIGEON_PI_IS_OURS"' [.extensions[]? | select(is_pigeon)] | length' "$file") || return 1
	if [ "$before" = 0 ]; then
		printf 'pi: nothing to remove; %s loads no Pigeon extension\n' "$file"
		return 0
	fi
	# An extensions list left empty was install's, and goes too.
	pigeon_rewrite_json "$file" pi-settings.json "$PIGEON_PI_IS_OURS"'
.extensions |= map(select(is_pigeon | not)) | if .extensions == [] then del(.extensions) else . end' || return 1
	printf 'pi: removed the Pigeon extension from %s\n' "$file"
	printf '    the previous version is saved as %s\n' "$PIGEON_BACKUP"
}

# pigeon_pi_wiring: one line for `pigeon status` on Pi's extension. Returns 1
# when it is installed from another checkout.
pigeon_pi_wiring() {
	local file want have stale
	file=$(pigeon_pi_settings)
	want=$(pigeon_pi_extension)
	if [ ! -s "$file" ] || ! command -v jq >/dev/null 2>&1; then
		printf 'pi       not installed (%s)\n' "$file"
		return 0
	fi
	have=$(jq -r "$PIGEON_PI_IS_OURS"' .extensions[]? | select(is_pigeon)' "$file" 2>/dev/null)
	if [ -z "$have" ]; then
		printf 'pi       not installed (%s)\n' "$file"
		return 0
	fi
	stale=$(printf '%s\n' "$have" | grep -vxF -- "$want")
	if [ -n "$stale" ]; then
		printf 'pi       %s loads another checkout: %s; run: pigeon install pi\n' "$file" "$(printf '%s' "$stale" | tr '\n' ' ')"
		return 1
	fi
	printf 'pi       installed in %s, from this checkout\n' "$file"
}

# OpenCode and maki each load a directory of this checkout, integrations/NAME,
# through a symlink in a directory of their own, so no config file is edited.
# The link is Pigeon's when its target ends in /integrations/NAME, from any
# checkout, so installing from a new one replaces a stale link, even a
# dangling one.

# pigeon_link_exists LINK: true when anything is there, even a dangling link.
pigeon_link_exists() {
	[ -e "$1" ] || [ -L "$1" ]
}

# pigeon_link_ours NAME LINK: true when LINK is a symlink to some checkout's
# integrations/NAME.
pigeon_link_ours() {
	[ -L "$2" ] || return 1
	case $(readlink "$2") in
	*/integrations/"$1" | */integrations/"$1"/) return 0 ;;
	esac
	return 1
}

# pigeon_link_install NAME LINK: makes LINK point at this checkout's
# integrations/NAME, and says so.
pigeon_link_install() {
	local name=$1 link=$2 target
	target=$(pigeon_checkout)/integrations/$name
	if pigeon_link_exists "$link" && ! pigeon_link_ours "$name" "$link"; then
		printf '%s: %s exists and is not Pigeon'"'"'s; left as it is\n' "$name" "$link" >&2
		return 1
	fi
	mkdir -p "${link%/*}" || return 1
	# -n replaces the link itself rather than following it into a directory.
	ln -sfn "$target" "$link" || return 1
	printf '%s: %s -> %s\n' "$name" "$link" "$target"
}

# pigeon_link_uninstall NAME LINK: removes LINK if it is Pigeon's.
pigeon_link_uninstall() {
	local name=$1 link=$2
	if ! pigeon_link_exists "$link"; then
		printf '%s: nothing to remove; %s does not exist\n' "$name" "$link"
		return 0
	fi
	if ! pigeon_link_ours "$name" "$link"; then
		printf '%s: %s is not Pigeon'"'"'s; left as it is\n' "$name" "$link" >&2
		return 1
	fi
	rm -f "$link" || return 1
	printf '%s: removed %s\n' "$name" "$link"
}

# pigeon_link_wiring NAME LINK: one line for `pigeon status`. Returns 1 when
# LINK leads to another checkout, or is something that isn't Pigeon's.
pigeon_link_wiring() {
	local name=$1 link=$2 have
	if ! pigeon_link_exists "$link"; then
		printf '%-8s not installed (%s)\n' "$name" "$link"
		return 0
	fi
	if ! pigeon_link_ours "$name" "$link"; then
		printf '%-8s %s is not Pigeon'"'"'s plugin\n' "$name" "$link"
		return 1
	fi
	have=$(readlink "$link")
	if [ "${have%/}" != "$(pigeon_checkout)/integrations/$name" ]; then
		printf '%-8s %s links another checkout: %s; run: pigeon install %s\n' "$name" "$link" "$have" "$name"
		return 1
	fi
	printf '%-8s installed as %s, from this checkout\n' "$name" "$link"
}

# OpenCode 2: a TUI plugin directory, linked as plugins/pigeon in OpenCode's
# config directory.
pigeon_opencode_link() {
	printf '%s/opencode/plugins/pigeon\n' "${XDG_CONFIG_HOME:-$HOME/.config}"
}

pigeon_install_opencode() {
	pigeon_link_install opencode "$(pigeon_opencode_link)" || return 1
	printf '          OpenCode loads it when its service starts: run opencode service restart, or quit every OpenCode\n'
}

pigeon_uninstall_opencode() {
	pigeon_link_uninstall opencode "$(pigeon_opencode_link)"
}

pigeon_opencode_wiring() {
	pigeon_link_wiring opencode "$(pigeon_opencode_link)"
}

# maki: a package placed by hand, in a group of its own (pack/pigeon) in maki's
# data directory. maki grants it what its plugin.toml asks for, and loads it at
# each start.
PIGEON_MAKI_START=maki/site/pack/pigeon/start

pigeon_maki_data() {
	printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}"
}

pigeon_maki_link() {
	printf '%s/%s/pigeon\n' "$(pigeon_maki_data)" "$PIGEON_MAKI_START"
}

pigeon_install_maki() {
	pigeon_link_install maki "$(pigeon_maki_link)" || return 1
	printf '      a maki that runs now loads it on /reload\n'
}

pigeon_uninstall_maki() {
	pigeon_link_uninstall maki "$(pigeon_maki_link)" || return 1
	# The directories were install's, or are empty all the same: each goes, up
	# to the first with something else in it.
	(cd "$(pigeon_maki_data)" && rmdir -p "$PIGEON_MAKI_START") 2>/dev/null
	return 0
}

pigeon_maki_wiring() {
	pigeon_link_wiring maki "$(pigeon_maki_link)"
}

# hax runs no hooks and has no config to edit. Pigeon follows a hax that
# `pigeon run hax` starts (lib/hooks/hax.sh), and an alias makes that the hax
# you type. Only an interactive shell expands it, so the hax subagents that
# hax runs through its bash tool start hax itself.
PIGEON_HAX_ALIAS="alias hax='pigeon run hax'"

pigeon_install_hax() {
	printf "hax: nothing to edit; Pigeon follows a hax that pigeon run hax starts. Add to your shell's rc file:\n"
	printf '     %s\n' "$PIGEON_HAX_ALIAS"
}

pigeon_uninstall_hax() {
	printf "hax: nothing to remove; take %s out of your shell's rc file\n" "$PIGEON_HAX_ALIAS"
}

# pigeon_hax_wiring: one line for `pigeon status` on hax. Its wiring is an
# alias that no other process can see, so this checks what it can: that the
# hax on PATH reports its state (OSC 7501, hax after 0.7.0), and that no pane
# runs hax without a tap. Returns 1 when one does.
pigeon_hax_wiring() {
	local hax line untracked=""
	hax=${PIGEON_HAX:-$(type -P hax 2>/dev/null)}
	if [ -z "$hax" ] || [ ! -x "$hax" ]; then
		printf 'hax      not installed%s\n' "${PIGEON_HAX:+ (PIGEON_HAX names $PIGEON_HAX, which is not a program)}"
		return 0
	fi
	if ! grep -a -q -F ']7501;state=' "$hax" 2>/dev/null; then
		printf 'hax      %s reports no state to the terminal (OSC 7501, hax after 0.7.0), so Pigeon sees only its hangman requests\n' "$hax"
		return 0
	fi
	# A pane whose foreground program is hax, with no tap.
	while IFS= read -r line; do
		case $line in
		*"|hax|") untracked="$untracked ${line%%|*}" ;;
		esac
	done <<EOF
$(tmux list-panes -a -F '#{pane_id}|#{pane_current_command}|#{@pigeon-tap}' 2>/dev/null)
EOF
	if [ -n "$untracked" ]; then
		printf 'hax      runs untracked in%s: start hax with pigeon run hax, as %s does\n' "$untracked" "$PIGEON_HAX_ALIAS"
		return 1
	fi
	printf 'hax      %s reports its state; Pigeon follows each hax that pigeon run hax starts\n' "$hax"
}
