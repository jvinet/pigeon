#!/usr/bin/env bash
# hax as the tests see it. It records its arguments and pid in $FAKE_HAX_DIR,
# reports idle at startup as hax does, then reads commands from its terminal,
# one per line, and prints the OSC 7501 report each names:
#
#   working, blocked, done, error, idle   that state
#   clear                                 the withdrawal hax sends on Ctrl-Z
#   exit [N]                              clear, then exit with status N
#
# It ignores SIGINT, as hax handles Ctrl-C itself.
dir=${FAKE_HAX_DIR:?}
trap '' INT
printf '%s\n' "$@" >"$dir/args"
# The pid last: a test waits for it, then reads the arguments.
printf '%s\n' "$$" >"$dir/pid.tmp"
mv "$dir/pid.tmp" "$dir/pid"
report() {
	printf '\033]7501;state=%s:app=hax\033\134' "$1"
}
report idle
while IFS=' ' read -r cmd arg; do
	case $cmd in
	working | blocked | done | error | idle) report "$cmd" ;;
	clear) printf '\033]7501;state=clear\033\134' ;;
	exit)
		printf '\033]7501;state=clear\033\134'
		exit "${arg:-0}"
		;;
	esac
done
