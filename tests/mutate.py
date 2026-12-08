#!/usr/bin/env python3
"""Mutation check: break each rule once and confirm its tests go red.

    make mutate                # or: python3 tests/mutate.py [NAME-SUBSTRING]

A test is evidence only if it fails when the rule it pins is broken. Each
mutation below replaces one exact, single-occurrence piece of source with a
broken version, runs the bats tests its filter selects, and restores the file
byte for byte. A mutation the tests still pass is a rule no test pins, and the
run fails.

Add a mutation with each rule. `old` must occur exactly once in `file`. A
rule kept by two layers is broken in both at once: give `file`, `old` and
`new` as tuples of the same length.
"""
import os
import subprocess
import sys

BS = chr(92)  # a backslash, built so no quoting layer can double or drop it
# The Pi extension's unit test, which needs no Pi.
PI_UNIT = ["node", "--disable-warning=MODULE_TYPELESS_PACKAGE_JSON", "integrations/pi/test/unit.mjs"]
# The OpenCode plugin's unit test, which needs no OpenCode.
OC_UNIT = ["node", "--preserve-symlinks", "--disable-warning=MODULE_TYPELESS_PACKAGE_JSON", "integrations/opencode/test/unit.mjs"]

MUTATIONS = [
    # (what the rule is, file, old, new, bats --filter regex)
    # pigeon state
    ("a repeated state is not a transition", "lib/state.sh",
     '\tif [ "$state" = "$cur_state" ] && [ "$agent" = "$cur_agent" ] && [ "$text" = "$cur_text" ]; then',
     "\tif false; then", "not a transition"),
    ("off on a pane with no state writes nothing", "lib/state.sh",
     '\tif [ "$state" = off ] && [ "$cur_state" = off ]; then', "\tif false; then",
     "touches nothing|writes nothing"),
    ("a killed pane exits at once (display-message succeeds for it)", "lib/state.sh",
     '\tif [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then', '\tif [ -z "$reply" ]; then', "exits at once"),
    ("attention only when nobody views the window", "lib/state.sh",
     "'#{==:#{window_active_clients},0}'", "'1'", "client views sets no attention|you watch colors nothing"),
    ("each transition bumps the counter", "lib/state.sh",
     "\tcmd+=(" + BS + "; set-option -p -t \"$pane\" -F @pigeon-seq '#{e|+:#{?@pigeon-seq,#{@pigeon-seq},0},1}')",
     "\t:", "bumps the counter"),
    ("reset turns manual AFK off", "lib/state.sh",
     "\tcmd+=(set-option -g @pigeon-afk 0)", "\tcmd+=(set-option -g @pigeon-unused 0)", "reset clears"),
    ("a trailing ';' is escaped for tmux", "lib/tmux.sh",
     "\t*" + BS + ';) REPLY="${REPLY%?}' + BS + BS + ';" ;;', "\t*" + BS + ";) ;;", "trailing semicolon"),
    ("control characters are removed", "lib/common.sh",
     "\ttext=${text//[[:cntrl:]]/ }", "\t:", "control characters"),
    ("the last field keeps the rest, separators included", "lib/common.sh",
     "\tPIGEON_FIELDS[i]=$rest\n}", "\tPIGEON_FIELDS[i]=${rest%%|*}\n}", "reply separator"),
    ("event mode always exits 0", "lib/common.sh", "\ttrap 'exit 0' EXIT", "\t:", "event mode"),
    ("event mode drops stdout", "lib/common.sh", "\texec >/dev/null", "\t:", "event mode"),
    # pigeon.tmux
    # needs-input is the chain's first test, so a needs-input that never
    # colors is one beaten by whatever comes after it.
    ("needs-input beats done and needs-approval", "pigeon.tmux",
     "#{?$(any_pane needs-input),#[#{@pigeon-needs-input-style}],",
     "#{?$(any_pane needs-input-not),#[#{@pigeon-needs-input-style}],",
     "needs-input beats done|needs-input beats needs-approval"),
    ("needs-approval beats done", "pigeon.tmux",
     "#{?$any_held,#[#{@pigeon-needs-approval-style}],#{?$(any_pane done),#[#{@pigeon-done-style}],}}",
     "#{?$(any_pane done),#[#{@pigeon-done-style}],#{?$any_held,#[#{@pigeon-needs-approval-style}],}}",
     "which beats done"),
    ("the held-pane loop takes one argument", "pigeon.tmux",
     "any_held='#{P:#{?@pigeon-hold,1,}}'", "any_held='#{P:#{?@pigeon-hold,1,},}'",
     "gets the needs-approval style"),
    ("done beats running: a colored tab shows no marker", "pigeon.tmux",
     'fmt_running="#{?$(any_pane running),#{?#{E:@pigeon-fmt-tab},,#{@pigeon-running-marker}},}"',
     'fmt_running="#{?$(any_pane running),#{@pigeon-running-marker},}"', "done beats running"),
    ("the pane loop takes one argument", "pigeon.tmux",
     "\tprintf '#{P:#{?#{==:#{@pigeon-state},%s},1,}}' \"$1\"",
     "\tprintf '#{P:#{?#{==:#{@pigeon-state},%s},1,},}' \"$1\"", "visits the active pane"),
    ("the visit hook acts only while a client views the window", "pigeon.tmux",
     "visit=\"if-shell -F '#{&&:#{window_active_clients},#{@pigeon-attn}}' 'set-option -wqu @pigeon-attn'\"",
     "visit=\"if-shell -F '#{@pigeon-attn}' 'set-option -wqu @pigeon-attn'\"", "no client attached"),
    ("session-window-changed clears on a visit", "pigeon.tmux",
     "tmux set-hook -g 'session-window-changed[110]'", "tmux set-hook -g 'session-closed[110]'",
     "until a client views"),
    ("client-session-changed clears on a switch", "pigeon.tmux",
     "\tset-hook -g 'client-session-changed[110]'", "\tset-hook -g 'session-closed[111]'", "switching the client"),
    # tmux 3.8 fires client-session-changed on attach as well as
    # client-attached, so only removing both turns the attach test red.
    ("attaching clears (client-session-changed and client-attached both removed)", "pigeon.tmux",
     "\tset-hook -g 'client-session-changed[110]' \"$visit\" " + BS + "; " + BS + "\n\tset-hook -g 'client-attached[110]'",
     "\tset-hook -g 'session-closed[111]' \"$visit\" " + BS + "; " + BS + "\n\tset-hook -g 'session-closed[112]'",
     "attaching to a session"),
    ("a look option you set is kept", "pigeon.tmux",
     '\tif [ -z "$(tmux show-options -gqv "$1")" ]; then', "\tif true; then", "a look option you set"),
    ("loading again keeps manual AFK", "pigeon.tmux",
     "set_default @pigeon-afk 0", "tmux set-option -g @pigeon-afk 0", "keeps manual AFK"),
    ("a key you rebound is left alone (the AFK key and the panes key)", "pigeon.tmux",
     '\t\t*"$mark"*) tmux unbind-key -T prefix "$bound" ;;', '\t\t*) tmux unbind-key -T prefix "$bound" ;;',
     "not one you rebound"),
    ("the AFK key is bound", "pigeon.tmux",
     "bind_key afk @pigeon-afk set-option", "bind_key afk-unset @pigeon-afk set-option", "toggles AFK"),
    ("the panes key is bound", "pigeon.tmux",
     "bind_key panes 'pigeon panes --popup'", "bind_key panes-unset 'pigeon panes --popup'",
     "the client that pressed it"),
    ("the panes key passes the client that pressed it", "pigeon.tmux",
     "--popup #{q:client_name}'", "--popup'", "the client that pressed it"),
    # bin/pigeon finds its checkout through a symlink, as on PATH
    ("bin/pigeon follows a symlink to its checkout", "bin/pigeon",
     'while [ -L "$pigeon_bin" ]; do', "while false; do", "pigeon run through a symlink"),
    ("a relative link resolves from the link's own directory", "bin/pigeon",
     "*) pigeon_bin=${pigeon_bin%/*}/$pigeon_link ;;", "*) pigeon_bin=$pigeon_link ;;",
     "pigeon run through a symlink"),
    # pigeon help
    ("help lists --pid, which the shims pass to pigeon state", "bin/pigeon",
     " [--error TYPE] [--pid PID]'", " [--error TYPE]'", "help lists every option"),
    ("help lists hook hangman", "bin/pigeon", "\t\t'  hook hangman <wait|end>' " + BS + "\n", "",
     "help lists the commands"),
    ("help lists hook kingpin", "bin/pigeon",
     "\t\t'  hook kingpin <running|questions|paused|stopped|ended|exit>' " + BS + "\n", "", "help lists the commands"),
    ("help lists panes", "bin/pigeon", "\t\t'  panes [--client CLIENT | --popup CLIENT]' " + BS + "\n", "",
     "help lists the commands"),
    ("help lists version", "bin/pigeon",
     "\t\t'  version           the release, and the commit this checkout is at' " + BS + "\n", "",
     "help lists the commands"),
    # pigeon version
    ("version reads the commit from its own checkout's .git only", "bin/pigeon",
     '\tif [ -e "$PIGEON_ROOT/.git" ]; then', "\tif true; then", "version prints no commit"),
    ("version marks a changed checkout -dirty", "bin/pigeon",
     "describe --always --dirty --exclude='*'", "describe --always --exclude='*'", "changed -dirty"),
    ("--version is version", "bin/pigeon", "version | --version)", "version)", "the commit of its git checkout"),
    # pigeon status, whose panes section pigeon panes reads
    ("status and panes show a held pane as needs-approval", "lib/panes.sh",
     '\t\t\tif [ -n "$codes" ] && [ "$state" != needs-input ]; then', "\t\t\tif false; then",
     "as needs-approval, with its code|prints the rows"),
    ("status names the panes key", "lib/status.sh",
     "; AFK key: <prefix> %s, panes key: <prefix> %s", "; AFK key: <prefix> %s", "status lists the panes"),
    ("status fails on a notify that runs another checkout", "lib/status.sh",
     '\tif [ "$prog" != "$want" ]; then\n\t\tprintf "hangman ', '\tif false; then\n\t\tprintf "hangman ',
     "notify runs another checkout"),
    ("status follows a notify's link on PATH to its checkout", "lib/status.sh",
     '\twhile [ -n "$prog" ] && [ -L "$prog" ]; do', "\twhile false; do", "a link on PATH"),
    ("status checks which checkout tmux loaded", "lib/status.sh",
     '\telif [ "$loaded" != "$root" ]; then', "\telif false; then", "another checkout"),
    # pigeon panes: the rows
    ("panes: a newline in a wait set by hand stays on its row", "lib/panes.sh",
     '\t\t\t\twaits[n - 1]="${waits[n - 1]} $line"', "\t\t\t\t:", "with a newline"),
    ("panes: a pane whose only hangman client has died is not listed", "lib/panes.sh",
     '\t\tif [ -n "$state" ] || [ -n "$codes" ]; then', "\t\tif true; then", "has died"),
    # pigeon panes: the list
    ("panes: the list starts on a needs-input pane", "lib/panes.sh",
     "\t\t\tneeds-input) rank=0 ;;", "\t\t\tneeds-input) rank=6 ;;", "most needs you"),
    ("panes: the list starts on a pane you haven't seen, among equals", "lib/panes.sh",
     '\t\t\t[ "${PIGEON_PANE_ATTN[i]}" = 1 ] || rank=$((rank + 1))', "\t\t\t:", "haven't seen"),
    ("panes: the list reads again while it is open", "lib/panes.sh",
     '\t\tif [ $((SECONDS - read_at)) -ge "$PIGEON_PANES_REFRESH" ]; then',
     '\t\tif [ "$read_at" -lt 0 ]; then', "shows at the next read"),
    ("panes: the selection keeps its pane across a read", "lib/panes.sh",
     "\t\t\t\tPIGEON_PANES_SEL=$i\n\t\t\t\treturn 0\n", "\t\t\t\tbreak\n", "keeps its pane"),
    ("panes: j moves down", "lib/panes.sh", "\t\tj) pigeon_panes_move 1 ;;", "\t\tj) ;;", "move the selection"),
    ("panes: Down moves down", "lib/panes.sh",
     "\t\t\t'[B' | OB) pigeon_panes_move 1 ;;", "\t\t\t'[B' | OB) ;;", "move the selection"),
    ("panes: the selection stops at the bottom", "lib/panes.sh",
     '\t[ "$i" -lt "$PIGEON_PANE_COUNT" ] || i=$((PIGEON_PANE_COUNT - 1))', "\t:", "move the selection"),
    ("panes: the selection stops at the top", "lib/panes.sh", '\t[ "$i" -ge 0 ] || i=0', "\t:", "move the selection"),
    ("panes: each frame reads the terminal's size", "lib/panes.sh",
     "\tsize=$(stty size 2>/dev/null)\n\tlines=", '\tsize=""\n\tlines=', "a resize shows"),
    ("panes: the list scrolls to the selection", "lib/panes.sh",
     '\t[ "$PIGEON_PANES_SEL" -lt $((top + body)) ] || top=$((PIGEON_PANES_SEL - body + 1))', "\t:", "scrolls"),
    ("panes: Enter moves the client tmux picks", "lib/panes.sh",
     '\t\ttmux switch-client -Z -t "$PIGEON_PANES_SEL_ID" 2>/dev/null', "\t\ttrue", "Enter moves the client"),
    ("panes: --client names the client that Enter moves", "lib/panes.sh",
     'tmux switch-client -c "$1" -Z -t', "tmux switch-client -Z -t", "names the client"),
    ("panes: Enter ends the list", "lib/panes.sh",
     '\t\t\tif pigeon_panes_go "$client"; then\n\t\t\t\texit 0\n',
     '\t\t\tif pigeon_panes_go "$client"; then\n\t\t\t\t:\n', "ends the list"),
    ("panes: q ends the list", "lib/panes.sh", "\t\tq) exit 0 ;;", "\t\tq) ;;", "give the terminal back"),
    ("panes: a lone Esc ends the list", "lib/panes.sh", '\t\t\t"") exit 0 ;;', '\t\t\t"") ;;',
     "give the terminal back"),
    ("panes: the terminal's settings are put back", "lib/panes.sh",
     '\t[ -z "${PIGEON_PANES_TTY:-}" ] || stty "$PIGEON_PANES_TTY" 2>/dev/null', "\t:", "give the terminal back"),
    ("panes: the main screen and the cursor are put back", "lib/panes.sh",
     "\tprintf '" + BS + "033[?7h" + BS + "033[?25h" + BS + "033[?1049l'", "\tprintf ''", "give the terminal back"),
    ("panes: a state shows in its style", "lib/panes.sh",
     '\t\tcodes="$codes;$((base + n))"', '\t\tcodes="$codes"', "shows in its style"),
    ("panes: a style's colourN", "lib/panes.sh",
     'codes="$codes;$((base + 8));5;$((10#$n))"', 'codes="$codes"', "shows in its style"),
    ("panes: a style's #rrggbb", "lib/panes.sh",
     'codes="$codes;$((base + 8));2;$((16#${val:1:2}));$((16#${val:3:2}));$((16#${val:5:2}))"',
     'codes="$codes"', "shows in its style"),
    ("panes: running shows in @pigeon-running-style", "lib/panes.sh",
     "\trunning) sgr=$PIGEON_PANES_SGR_RUNNING ;;", "\trunning) ;;", "shows in its style"),
    ("panes: @pigeon-running-style defaults to green", "pigeon.tmux",
     "set_default @pigeon-running-style 'bg=green,fg=black'", "", "shows in its style|get their defaults"),
    # pigeon panes: the popup
    ("panes: the popup opens on the client it names", "lib/panes.sh",
     'exec tmux display-popup -c "$client" -E', "exec tmux display-popup -E", "opens on the client it names"),
    ("panes: the popup's list moves the popup's client", "lib/panes.sh",
     '"$root/bin/pigeon" panes --client "$client"', '"$root/bin/pigeon" panes', "the client that pressed it"),
    ("panes: the popup is as tall as its rows", "lib/panes.sh",
     "\th=$((PIGEON_PANE_COUNT + 5))", "\th=100", "fits its rows"),
    ("panes: the popup is as wide as its rows", "lib/panes.sh",
     "\tw=$((PIGEON_PANES_WIDTH + 2))", "\tw=1000", "fits its rows"),
    ("panes: the popup is no wider than the client", "lib/panes.sh",
     '\t[ "$w" -le "$cw" ] || w=$cw', "\t:", "never larger than the client"),
    ("panes: the popup is no taller than the client", "lib/panes.sh",
     '\t[ "$h" -le "$ch" ] || h=$ch', "\t:", "never larger than the client"),
    ("panes: the state column fits needs-approval before a row needs it", "lib/panes.sh",
     "PIGEON_PANES_W_STATE=${#widest}", "PIGEON_PANES_W_STATE=5", "needs approval only after the popup opens"),
    # the suites: each test has its own HOME, so status reads no real harness settings
    ("each test gets its own HOME", "tests/helpers.bash",
     "\texport HOME=$BATS_TEST_TMPDIR/home\n", "", "never reads your real"),
    ("each test drops the KINGPIN_CONFIG it was started with", "tests/helpers.bash",
     " PI_CODING_AGENT_DIR KINGPIN_CONFIG\n", " PI_CODING_AGENT_DIR\n",
     ["env", "KINGPIN_CONFIG=/nonexistent/kingpin.yaml", "bats", "--filter", "never reads your real", "tests"]),
    ("a test's teardown ends what its panes started", "tests/helpers.bash",
     '\t[ -z "$sids" ] || pkill -KILL -s "$sids" 2>/dev/null\n', "", "teardown ends what its panes started"),
    # pigeon hook claude
    ("a dialog's PermissionRequest waits on the tool, not on a permission", "lib/hooks/claude.sh",
     "\tPermissionRequest) state=needs-input ;;", '\tPermissionRequest) state=needs-input text="$tool permission" ;;',
     "fallback are no new transition"),
    ("the permission_prompt fallback keeps the wait it found", "lib/hooks/claude.sh",
     "state=needs-input text=permission keep=1", "state=needs-input text=permission", "fallback are no new transition"),
    ("PreToolUse for any other tool is ignored", "lib/hooks/claude.sh",
     '\t\t\tpigeon_debug "claude PreToolUse for $tool: not a dialog; ignored"\n\t\t\treturn 0',
     "\t\t\tstate=needs-input", "PreToolUse for any other tool"),
    ("idle_prompt clears a stale needs-input", "lib/hooks/claude.sh",
     'idle_prompt) state=off from="running needs-input" ;;', 'idle_prompt) state=off from="running" ;;',
     "needs-input that Esc"),
    ("idle_prompt leaves a done", "lib/hooks/claude.sh",
     'idle_prompt) state=off from="running needs-input" ;;', "idle_prompt) state=off ;;", "leaves a done"),
    ("StopFailure carries the error type", "lib/hooks/claude.sh",
     "\tStopFailure) state=done text=${error:-unknown} ;;", "\tStopFailure) state=done ;;", "StopFailure"),
    ("a Stop while a moved Bash call runs is not done", "lib/hooks/claude.sh",
     '\t\tif [ -n "$running" ] && pigeon_claude_awaits_moved "$running"; then', "\t\tif false; then",
     "moved to the background at its timeout"),
    ("a Bash call moved to the background is recorded", "lib/hooks/claude.sh",
     '\t\t\ttmux set-option -p -a -t "$TMUX_PANE" @pigeon-bg " $moved" 2>/dev/null', "\t\t\t:",
     "moved to the background at its timeout"),
    ("only a Bash call that timed out counts as moved, not one run in the background", "lib/hooks/claude.sh",
     ' and .tool_response.timedOutAfterMs != null\n', "\n", "ran in the background itself"),
    ("a moved task that has ended leaves the record", "lib/hooks/claude.sh",
     '\tif [ "$still" != "$recorded" ]; then', "\tif false; then", "has ended"),
    ("a Stop with no background task running reads no record", "lib/hooks/claude.sh",
     '\t\tif [ -n "$running" ] && pigeon_claude_awaits_moved "$running"; then',
     '\t\tif pigeon_claude_awaits_moved "$running"; then', "moved nothing"),
    ("reset clears the record of moved tasks", "lib/state.sh",
     "\t\t\tset-option -pqu -t \"$p\" @pigeon-bg " + BS + "; ", "\t\t\t", "reset clears"),
    # pigeon hook hangman, and the hold in pigeon_transition
    ("a wait holds the request", "lib/hooks/hangman.sh",
     "@pigeon-hold \" $pid-$code\"", "@pigeon-unused \" $pid-$code\"", "holds the request"),
    ("an end lets the request go", "lib/hooks/hangman.sh",
     '\t\ttmux set-option -p -t "$pane" -F @pigeon-hold "#{s/ $pid-[A-Za-z0-9]*//:@pigeon-hold}" 2>/dev/null',
     "\t\t:", "lets the request go"),
    ("an end removes only its own client's entry", "lib/hooks/hangman.sh",
     '"#{s/ $pid-[A-Za-z0-9]*//:@pigeon-hold}" 2>/dev/null', '"#{s/ $pid[0-9]*-[A-Za-z0-9]*//:@pigeon-hold}" 2>/dev/null',
     "begins another's"),
    ("an end for a request the pane doesn't hold writes nothing", "lib/hooks/hangman.sh",
     '\t\t*)\n\t\t\tpigeon_debug "hangman end: pane $pane holds no request of client $pid"\n\t\t\treturn 0\n',
     "\t\t*)\n", "never held"),
    ("a repeated wait is no new request", "lib/hooks/hangman.sh",
     '\t*" $pid-"*)\n\t\tpigeon_debug "hangman wait:', '\t*" NOT-"*)\n\t\tpigeon_debug "hangman wait:',
     "repeated wait"),
    ("only a client the pane's agent runs holds it", "lib/hooks/hangman.sh",
     '\tif ! pigeon_pane_owns_pid "$pid" "$tty"; then', "\tif false; then", "isn't the pane agent's"),
    ("the walk goes up from the client to the agent", "lib/state.sh",
     "\t\t\t\tpid = parent[pid]\n", "\t\t\t\tbreak\n", "the agent that runs it does"),
    ("a wait drops a dead client's entry", "lib/hooks/hangman.sh",
     "\tfor p in $PIGEON_DEAD_HOLDS; do\n", "\tfor p in; do\n", "goes at the next event"),
    ("a wait in a window a client views sets no attention", "lib/hooks/hangman.sh",
     "'#{==:#{window_active_clients},0}'", "'1'", "views: held, and no attention"),
    ("each wait bumps the hold's counter", "lib/hooks/hangman.sh",
     "set-option -p -t \"$pane\" -F @pigeon-hold-seq '#{e|+:#{?@pigeon-hold-seq,#{@pigeon-hold-seq},0},1}'",
     "set-option -p -t \"$pane\" @pigeon-unused 1", "holds the request|repeated wait"),
    ("hook hangman takes exactly one argument", "lib/hooks/hangman.sh",
     "\tif [ $# -ne 1 ] || {", "\tif false || {", "usage error"),
    # pigeon hook kingpin, and the kingpin line of pigeon status
    ("pigeon hook kingpin reaches the kingpin hook", "bin/pigeon",
     "\tkingpin)\n\t\tshift\n", "\tkingpin-unused)\n\t\tshift\n", "the pane runs, as kingpin's"),
    ("kingpin's running is running", "lib/hooks/kingpin.sh",
     "\trunning) state=running ;;", "\trunning) state=done ;;", "the pane runs, as kingpin's"),
    ("kingpin's questions wait on how many", "lib/hooks/kingpin.sh",
     '\t\t*) text="$n questions" ;;', "\t\t*) text=questions ;;", "waiting on how many"),
    ("one question is one", "lib/hooks/kingpin.sh",
     '\t\t1) text="1 question" ;;', '\t\t1) text="1 questions" ;;', "waiting on how many"),
    ("kingpin's paused waits on the stopped turn's role", "lib/hooks/kingpin.sh",
     "\t\t\ttext=\"$KINGPIN_PAUSED_ROLE's turn stopped\"", "\t\t\ttext=\"turn stopped\"", "stopped turn's role"),
    ("kingpin's stopped carries the reason", "lib/hooks/kingpin.sh",
     "\t\ttext=${KINGPIN_REASON:-stopped}", "\t\ttext=stopped", "stopped on the reason"),
    ("a run that ended ready is done, with no reason", "lib/hooks/kingpin.sh",
     '\t\tif [ "${KINGPIN_READY-}" != true ]; then', "\t\tif true; then", "done when ready to merge"),
    ("a run that ended not ready stopped on the reason", "lib/hooks/kingpin.sh",
     '\t\tif [ "${KINGPIN_READY-}" != true ]; then', "\t\tif false; then", "done when ready to merge"),
    ("kingpin's text is cleaned", "lib/hooks/kingpin.sh",
     '\tpigeon_clean_text "$text"\n', '\tREPLY=$text\n', "control characters are spaces"),
    ("kingpin's events count only from the pane's own kingpin", "lib/hooks/kingpin.sh",
     '\tpigeon_transition kingpin "$state" "$REPLY" "" "" "$pid"', '\tpigeon_transition kingpin "$state" "$REPLY" "" "" ""',
     "doesn't own the pane's terminal"),
    ("kingpin's exit counts only from the pane's own kingpin", "lib/hooks/kingpin.sh",
     '\tpigeon_transition kingpin off "" "" "" "$1"', '\tpigeon_transition kingpin off "" "" "" ""',
     "doesn't own the pane's terminal"),
    ("exit keeps a done nobody has seen", "lib/hooks/kingpin.sh",
     '\tif [ "${PIGEON_FIELDS[1]}" = done ] && [ "${PIGEON_FIELDS[3]}" = 1 ]; then', "\tif false; then",
     "nobody has seen|costs one tmux call"),
    ("exit lets a seen done go", "lib/hooks/kingpin.sh",
     ' = done ] && [ "${PIGEON_FIELDS[3]}" = 1 ]; then', " = done ]; then", "done was seen"),
    ("exit leaves another agent's state alone", "lib/hooks/kingpin.sh",
     '\tif [ "${PIGEON_FIELDS[2]}" != kingpin ]; then', "\tif false; then", "another agent's state alone"),
    ("hook kingpin takes exactly one argument", "lib/hooks/kingpin.sh",
     "\tif [ $# -ne 1 ]; then\n\t\tpigeon_complain \"pigeon hook kingpin:", "\tif false; then\n\t\tpigeon_complain \"pigeon hook kingpin:",
     "usage error"),
    ("KINGPIN_PID must be a process id", "lib/hooks/kingpin.sh",
     '\tcase $pid in\n\t"" | *[!0-9]*)\n', "\tcase $pid in\n\tnot-a-pid)\n", "usage error"),
    ("status checks kingpin's notify", "lib/status.sh",
     '\tpigeon_kingpin_wiring "$root" || ok=1\n', "", "kingpin's notify"),
    ("status reads only a top-level notify", "lib/status.sh",
     "line=$(grep -E '^notify[[:space:]]*:'", "line=$(grep -E '^[[:space:]]*notify[[:space:]]*:'",
     "kingpin's notify runs this checkout"),
    ("status reads a list with items quoted or not", "lib/status.sh",
     "\tlist=${list//" + BS + "'/}\n", "", "kingpin's notify runs this checkout"),
    ("status reads no list it can't see whole", "lib/status.sh",
     "\t*'['*']'*) ;;\n\t*)\n\t\tprintf \"kingpin ", "\t*) ;;\n\tnone)\n\t\tprintf \"kingpin ",
     "can't read, or that runs another hook"),
    ("status reads kingpin's notify from $KINGPIN_CONFIG", "lib/status.sh",
     "file=${KINGPIN_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/kingpin/config.yaml}",
     "file=${XDG_CONFIG_HOME:-$HOME/.config}/kingpin/config.yaml", "runs another checkout, and reads"),
    ("status fails when kingpin's notify runs another checkout", "lib/status.sh",
     "\t\treturn 1\n\tfi\n\tprintf 'kingpin  notify in", "\t\treturn 0\n\tfi\n\tprintf 'kingpin  notify in",
     "runs another checkout, and reads"),
    ("a done while the pane holds a request is not a transition", "lib/state.sh",
     '\t\tif [ "$state" = done ] && [ -n "$REPLY" ]; then', "\t\tif false; then",
     "done while the pane holds|held until the operator decides"),
    ("a dead client holds nothing", "lib/state.sh",
     '\t\tif kill -0 "${entry%%-*}" 2>/dev/null; then', "\t\tif true; then",
     "holds back no done|goes at the next event"),
    ("a transition drops a dead client's entry", "lib/state.sh",
     "\tfor p in $PIGEON_DEAD_HOLDS; do\n", "\tfor p in; do\n", "holds back no done"),
    ("reset clears the holds", "lib/state.sh",
     "set-option -pqu -t \"$p\" @pigeon-hold " + BS + ";\n", BS + ";\n", "reset clears"),
    ("a child agent's event is dropped", "lib/state.sh",
     '\tif [ -n "$pid" ] && ! pigeon_owns_terminal "$pid" "$tty"; then', "\tif false; then", "child agent"),
    ("the agent must own the pane's terminal, not another", "lib/state.sh",
     '[ $# -eq 4 ] && [ "/dev/$1" = "$4" ] && [ "$2" = "$3" ]', '[ $# -eq 4 ] && [ "$2" = "$3" ]',
     "another terminal"),
    ("the agent must be the terminal's foreground group", "lib/state.sh",
     '[ $# -eq 4 ] && [ "/dev/$1" = "$4" ] && [ "$2" = "$3" ]', '[ $# -eq 4 ] && [ "/dev/$1" = "$4" ]',
     "background job"),
    ("the child check runs only for a transition", "lib/state.sh",
     '\tif [ "$state" = "$cur_state" ] && [ "$agent" = "$cur_agent" ] && [ "$text" = "$cur_text" ]; then\n'
     '\t\tpigeon_debug "$agent $state: pane $pane is already $state; not a transition"\n\t\treturn 0\n\tfi\n',
     "", "hot path runs no ps"),
    # pigeon install / uninstall claude
    ("a second install replaces Pigeon's hooks", "lib/install.sh",
     "\nstrip_pigeon\n| if (.hooks // {} | type)", "\n.\n| if (.hooks // {} | type)", "second install"),
    ("uninstall leaves the rest of a group", "lib/install.sh",
     "(.hooks |= map(select(is_pigeon | not)))", "(.hooks |= map(select(false)))", "rest of the group"),
    ("uninstall drops the groups and events it emptied", "lib/install.sh",
     "\n          | select(.value | length > 0)", "", "leaves settings.json as it was"),
    ("each change is saved first", "lib/install.sh",
     '! cp -p "$target" "$backup" ||', "! true ||", "saves the previous version"),
    ("the file keeps its mode", "lib/install.sh",
     '! cp -p "$target" "$tmp" ||', "! true ||", "mode is kept"),
    ("a symlinked settings.json stays a link", "lib/install.sh",
     '\ttarget=$(pigeon_resolve_link "$file")', "\ttarget=$file", "symlinked"),
    ("a checkout path the shell would split is quoted", "lib/install.sh",
     "\tcase $bin in\n\t*[!A-Za-z0-9_./+-]*)", "\tcase $bin in\n\tnever-matches)", "quoted"),
    ("status sees hooks from another checkout", "lib/install.sh",
     '[ "${line#*|}" = "$want" ] ||', "true ||", "runs this checkout"),
    ("status sees a missing event", "lib/install.sh",
     '\t\t*) missing="$missing $ev" ;;', "\t\t*) ;;", "missing"),
    # the config file
    ("a # after the whitespace that follows = starts a comment", "lib/config.sh",
     '\t\t\t[ -z "$lead" ] || value=" $value"', "\t\t\t:", "empty value followed by a comment"),
    ("a # inside a value stays", "lib/config.sh",
     "\t\t\tvalue=${value%%[[:space:]]#*}", "\t\t\tvalue=${value%%#*}", "inside a value stays"),
    ("an unknown key warns", "lib/config.sh",
     '\t\t\tpigeon_config_warn "line $n: unknown key $key"', "\t\t\t:", "unknown key"),
    ("a bad METHOD_NTFY keeps the default", "lib/config.sh",
     "\t\talways | afk | off) ;;", "\t\t*) ;;", "unknown key"),
    ("a leading zero is decimal", "lib/config.sh",
     "\t\tvalue=$((10#$value))", "\t\tvalue=$((value))", "leading zero"),
    ("a config others can read warns", "lib/config.sh",
     "-perm -040 -o -perm -004", "-perm -040", "group or others can read"),
    ("NTFY_STATES takes needs-approval", "lib/config.sh",
     "\t\t\tneeds-input | needs-approval | done) ;;", "\t\t\tneeds-input | done) ;;", "takes needs-approval"),
    # AFK
    ("the newest client's input counts", "lib/afk.sh",
     '\t\t[ "$t" -gt "$newest" ] && newest=$t', '\t\t[ "$newest" -eq 0 ] && newest=$t', "newest"),
    ("no client attached is AFK under the detached rule", "lib/afk.sh",
     '\tif [ -z "$activity" ]; then', "\tif false; then", "AFK_WHEN_DETACHED"),
    ("no client attached is AFK under the idle rule", "lib/afk.sh",
     '\t\t[ "$CFG_AFK_WHEN_DETACHED" = on ] && return 0\n\t\tPIGEON_AFK_WHY=idle\n\t\treturn 0',
     '\t\t[ "$CFG_AFK_WHEN_DETACHED" = on ] && return 0\n\t\tPIGEON_AFK_WHY=idle\n\t\treturn 1',
     "no client attached, no client"),
    ("the idle rule counts minutes", "lib/afk.sh",
     "-gt $((CFG_AFK_IDLE_MINUTES * 60))", "-gt $((CFG_AFK_IDLE_MINUTES * 600))", "for N minutes"),
    # dispatch and delivery
    ("not AFK at the event: no push", "lib/dispatch.sh",
     '\t\t\tif [ "$afk" = no ]; then', "\t\t\tif false; then", "not AFK: no push"),
    ("a method that is off sends nothing", "lib/dispatch.sh",
     "\t\talways) ;;", "\t\talways | off) ;;", "off never pushes"),
    ("only the states in the method's list push", "lib/methods/ntfy.sh",
     '\t*",$1,"*) return 0 ;;', "\t*) return 0 ;;", "NTFY_STATES"),
    ("a needs-approval delivery checks the hold's counter", "lib/dispatch.sh",
     "\t[ \"$state\" != needs-approval ] || counter=@pigeon-hold-seq\n", "\t:\n", "the last push names both"),
    ("a request decided during the delay sends nothing", "lib/dispatch.sh",
     '\t\tif [ -z "$REPLY" ]; then\n\t\t\tpigeon_debug "$name: pane $pane $state: the request was decided',
     '\t\tif false; then\n\t\t\tpigeon_debug "$name: pane $pane $state: the request was decided',
     "decided during the settle delay"),
    ("a needs-approval push is high priority, tagged lock", "lib/methods/ntfy.sh",
     "\tneeds-approval) priority=4 tag=lock ;;\n", "", "needs-approval while AFK"),
    ("a change during the delay sends nothing", "lib/dispatch.sh",
     '\tif [ "${PIGEON_FIELDS[1]}" != "$seq" ]; then', "\tif false; then", "change during the settle"),
    ("AFK must still hold when the delay ends", "lib/dispatch.sh",
     '\tif [ "$REPLY" = afk ] && ! pigeon_effective_afk "${PIGEON_FIELDS[2]}"; then', "\tif false; then",
     "AFK that ends during"),
    ("a pane gone by then sends nothing", "lib/dispatch.sh",
     '\tif [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then', "\tif false; then", "closed during the delay"),
    ("the delivery has its own process group", "lib/dispatch.sh",
     "\tset -m\n\t(", "\t(", "outlives its process group"),
    ("the delivery holds none of the hook's pipes (both layers)", ("lib/common.sh", "lib/dispatch.sh"),
     ("\texec >/dev/null\n\t[ -d", "\t\texec </dev/null >/dev/null\n"), ("\t[ -d", ""), "reaches EOF"),
    ("a failed push is logged", "lib/dispatch.sh",
     '\t\tpigeon_log error "$name: pane $pane $state: not sent: $PIGEON_SEND_ERROR"', "\t\t:", "failed push"),
    ("the message carries the directory's base name", "lib/dispatch.sh",
     "\t*) dir=${dir%/}; dir=${dir##*/}/ ;;", "\t*) ;;", "says where the agent is"),
    ("a needs-input message carries the wait", "lib/dispatch.sh",
     '\t\tmessage="$message${wait:+ · $wait}"', '\t\tmessage="$message"', "says where the agent is"),
    ("a done on an error says stopped", "lib/dispatch.sh",
     '\t\t\ttitle="$agent stopped: $wait"', '\t\t\ttitle="$agent is done"', "on an error"),
    # the ntfy request
    ("the token goes through a pipe, not argv", "lib/methods/ntfy.sh",
     "-H @/dev/fd/3", '-H "$auth"', "never in argv"),
    ("basic auth is base64 of user:password", "lib/methods/ntfy.sh",
     "jq -Rrs @base64", "jq -Rrs @text", "basic auth"),
    ("needs-input is high priority", "lib/methods/ntfy.sh",
     "\tneeds-input) priority=4 tag=question ;;", "\tneeds-input) priority=3 tag=question ;;",
     "says where the agent is"),
    ("an error is high priority, with a warning tag", "lib/methods/ntfy.sh",
     "\terror) priority=4 tag=warning ;;", "\terror) priority=3 tag=white_check_mark ;;", "on an error"),
    ("a non-2xx answer is a failure", "lib/methods/ntfy.sh",
     "\t2??) return 0 ;;", "\t*) return 0 ;;", "failed push|reports a failed"),
    # Pi: the extension, checked by its unit test; pigeon state --pid; install
    ("pi: calls run one at a time, in order", "integrations/pi/pigeon.ts",
     "\t\tqueue = queue.then(() =>\n\t\t\tpi.exec(PIGEON, [\"state\", \"pi\", s, \"--pid\", String(process.pid), ...extra]).catch(() => undefined),\n\t\t);",
     "\t\tqueue = pi.exec(PIGEON, [\"state\", \"pi\", s, \"--pid\", String(process.pid), ...extra]).catch(() => undefined);",
     PI_UNIT),
    ("pi: a failed call doesn't stop the chain", "integrations/pi/pigeon.ts",
     "...extra]).catch(() => undefined),", "...extra]),", PI_UNIT),
    ("pi: each call passes Pi's pid", "integrations/pi/pigeon.ts",
     '"--pid", String(process.pid), ', "", PI_UNIT),
    ("pi: a dialog waits on its kind", "integrations/pi/pigeon.ts",
     '"--wait", `${event.kind} dialog`', '"--wait", "dialog"', PI_UNIT),
    ("pi: ui_prompt_end reads whether Pi is busy", "integrations/pi/pigeon.ts",
     'void state(ctx.isIdle() ? "off" : "running");', 'void state("running");', PI_UNIT),
    ("pi: an aborted run is off, not done", "integrations/pi/pigeon.ts",
     'void state(event.aborted ? "off" : "done");', 'void state("done");', PI_UNIT),
    ("pi: session_shutdown waits for its call", "integrations/pi/pigeon.ts",
     '\t\tawait state("off");', '\t\tvoid state("off");', PI_UNIT),
    ("pi: outside tmux, nothing is registered", "integrations/pi/pigeon.ts",
     "\tif (!process.env.TMUX || !process.env.TMUX_PANE) return;", "", PI_UNIT),
    ("pi: it runs this checkout's bin/pigeon", "integrations/pi/pigeon.ts",
     '"..", "..", "bin", "pigeon"', '"..", "bin", "pigeon"', PI_UNIT),
    ("pi: pigeon state passes --pid to the check", "lib/state.sh",
     '\tpigeon_transition "$agent" "$state" "$REPLY" "" "" "$pid"', '\tpigeon_transition "$agent" "$state" "$REPLY"',
     "doesn't own the pane"),
    ("pi: --pid must be a number", "lib/state.sh",
     "\t\t\t\tcase $2 in\n\t\t\t\t\"\" | *[!0-9]*)", "\t\t\t\tcase $2 in\n\t\t\t\tnever)", "isn't a number"),
    ("pi: a second install replaces Pigeon's extension", "lib/install.sh",
     "((.extensions // []) | map(select(is_pigeon | not))) + [$ext]", "(.extensions // []) + [$ext]",
     "leaves one Pigeon extension"),
    ("pi: uninstall drops the list install made", "lib/install.sh",
     ".extensions |= map(select(is_pigeon | not)) | if .extensions == [] then del(.extensions) else . end",
     ".extensions |= map(select(is_pigeon | not))", "no extensions list"),
    ("pi: status sees another checkout's extension", "lib/install.sh",
     'stale=$(printf \'%s\\n\' "$have" | grep -vxF -- "$want")', 'stale=""', "Pi loads this checkout"),
    # OpenCode: the plugin, checked by its unit test; install
    ("opencode: each pane acts only on its own sessions", "integrations/opencode/pigeon.ts",
     "\t\treturn mine.has(root) || root === shown();", "\t\treturn true;", OC_UNIT),
    ("opencode: a run keeps its pane after you look away", "integrations/opencode/pigeon.ts",
     "\t\t\tmine.add(id);", "", OC_UNIT),
    ("opencode: a subagent's session counts as its root's", "integrations/opencode/pigeon.ts",
     "\t\t\treturn context.data.session.root(id) ?? id;", "\t\t\treturn id;", OC_UNIT),
    ("opencode: a subagent's own run ends nothing", "integrations/opencode/pigeon.ts",
     'context.data.on("session.execution.succeeded", (e) => {\n\t\t\tconst id = e.data?.sessionID;\n\t\t\tif (!isRoot(id) || !ours(id)) return;',
     'context.data.on("session.execution.succeeded", (e) => {\n\t\t\tconst id = e.data?.sessionID;\n\t\t\tif (!ours(id)) return;', OC_UNIT),
    ("opencode: a permission waits on its action", "integrations/opencode/pigeon.ts",
     '`${e.data.action ?? "tool"} permission`', '"permission"', OC_UNIT),
    ("opencode: a question waits on its title", "integrations/opencode/pigeon.ts",
     'kind === "question" ? `question${title ? `: ${title}` : ""}`', 'kind === "question" ? "question"', OC_UNIT),
    ("opencode: a cancelled question is running again", "integrations/opencode/pigeon.ts",
     'context.data.on("form.cancelled"', 'context.data.on("form.never"', OC_UNIT),
    ("opencode: a failure carries the error's type", "integrations/opencode/pigeon.ts",
     'state("done", "--error", String(e.data?.error?.type ?? "error"));', 'state("done");', OC_UNIT),
    ("opencode: an interrupted run is off", "integrations/opencode/pigeon.ts",
     'context.data.on("session.execution.interrupted"', 'context.data.on("session.never"', OC_UNIT),
    ("opencode: calls run one at a time, in order", "integrations/opencode/pigeon.ts",
     'queue = queue.then(() => deps.run(["state", "opencode", s, "--pid", pid, ...extra]));',
     'queue = deps.run(["state", "opencode", s, "--pid", pid, ...extra]);', OC_UNIT),
    ("opencode: each call passes the TUI's pid", "integrations/opencode/pigeon.ts",
     '"state", "opencode", s, "--pid", pid, ...extra', '"state", "opencode", s, ...extra', OC_UNIT),
    ("opencode: quitting clears the pane before returning", "integrations/opencode/pigeon.ts",
     '\t\tdeps.runSync(["state", "opencode", "off", "--pid", pid]);', "", OC_UNIT),
    ("opencode: outside tmux, nothing runs", "integrations/opencode/pigeon.ts",
     "\tif (!deps.env.TMUX || !deps.env.TMUX_PANE) return undefined;", "", OC_UNIT),
    ("opencode: the plugin finds bin/pigeon through its symlink", "integrations/opencode/pigeon.ts",
     "\t\tdir = realpathSync(dir);", "\t\tdir = dir;", OC_UNIT),
    ("opencode: install leaves an entry that isn't Pigeon's", "lib/install.sh",
     "\t*/integrations/opencode | */integrations/opencode/) return 0 ;;", "\t*) return 0 ;;", "isn't Pigeon's alone"),
    ("opencode: install replaces the link itself, never what it points at", "lib/install.sh",
     'ln -sfn "$target" "$link"', 'ln -sf "$target" "$link"', "dangling one"),
    ("opencode: uninstall removes only Pigeon's link", "lib/install.sh",
     "\tif ! pigeon_opencode_ours \"$link\"; then\n\t\tprintf 'opencode: %s is not Pigeon'\"'\"'s; left as it is\\n' \"$link\" >&2\n\t\treturn 1\n\tfi\n\trm -f",
     "\trm -f", "leaves an entry that isn't"),
    ("opencode: status sees another checkout's link", "lib/install.sh",
     '\tif [ "${have%/}" != "$want" ]; then', "\tif false; then", "OpenCode loads this checkout"),
    # hax: the tap (pigeon hook hax)
    ("hax: only an OSC 7501 report counts", "lib/hooks/hax.sh",
     "\t\t']7501;'*) ;;", "\t\t']'*) ;;", "only an OSC 7501 report counts"),
    ("hax: the state pair counts wherever it is in the report", "lib/hooks/hax.sh",
     "\t\tstate=${payload#*:state=}", "\t\tstate=${payload#:state=}", "pairs may come in any order"),
    ("hax: a BEL ends a report", "lib/hooks/hax.sh",
     "\t\tpayload=${payload%%$'" + BS + "a'*}", "\t\t:", "a BEL may end it"),
    ("hax: an unknown state is no report before an idle", "lib/hooks/hax.sh",
     "\t\tif pigeon_hax_report \"$state\" \"$last\" \"$pid\"; then\n\t\t\tlast=$state\n\t\tfi",
     "\t\tpigeon_hax_report \"$state\" \"$last\" \"$pid\"\n\t\tlast=$state", "no report before an idle"),
    ("hax: working is running", "lib/hooks/hax.sh",
     '\tworking) pigeon_transition hax running "" "" "" "$pid" ;;', "\tworking) ;;", "working is running"),
    ("hax: a report from a hax that doesn't own the terminal is dropped", "lib/hooks/hax.sh",
     '\tworking) pigeon_transition hax running "" "" "" "$pid" ;;', '\tworking) pigeon_transition hax running "" ;;',
     "doesn't own the pane's terminal changes nothing"),
    ("hax: done is done", "lib/hooks/hax.sh",
     '\tdone) pigeon_transition hax done "" "" "" "$pid" ;;', "\tdone) ;;", "working is running, and done is done"),
    ("hax: an error is done, stopped on it", "lib/hooks/hax.sh",
     '\terror) pigeon_transition hax done error "" "" "$pid" ;;',
     '\terror) pigeon_transition hax done "" "" "" "$pid" ;;', "error is done"),
    ("hax: blocked waits for enter to continue", "lib/hooks/hax.sh",
     'needs-input "enter to continue"', 'needs-input ""', "blocked is needs-input"),
    ("hax: idle at startup is off", "lib/hooks/hax.sh",
     '\t\t"" | working | clear) pigeon_transition hax off "" ;;',
     '\t\tworking | clear) pigeon_transition hax off "" ;;', "idle at startup is off"),
    ("hax: idle after working is off", "lib/hooks/hax.sh",
     '\t\t"" | working | clear) pigeon_transition hax off "" ;;',
     '\t\t"" | clear) pigeon_transition hax off "" ;;', "idle at startup is off"),
    ("hax: idle after done keeps done", "lib/hooks/hax.sh",
     '\t\t*) pigeon_debug "hax idle after $last: typed at the prompt; pane $TMUX_PANE keeps its state" ;;',
     '\t\t*) pigeon_transition hax off "" ;;', "idle after done"),
    ("hax: clear is off", "lib/hooks/hax.sh",
     '\tclear) pigeon_transition hax off "" ;;', "\tclear) ;;", "clear is off"),
    ("hax: off carries no pid", "lib/hooks/hax.sh",
     '\tclear) pigeon_transition hax off "" ;;', '\tclear) pigeon_transition hax off "" "" "" "$pid" ;;',
     "clear is off, even from"),
    ("hax: the tap's end sets the pane off", "lib/hooks/hax.sh",
     'goes off"\n\tpigeon_transition hax off ""', 'goes off"', "when its input ends|sends no clear"),
    ("hax: the tap's end leaves a newer tap's pane alone", "lib/hooks/hax.sh",
     '\t"" | "$pid") ;;\n\t*)\n', '\t*) ;;\n\tnever)\n', "newer hax's tap took the pane"),
    ("hax: the tap's end removes its own name", "lib/hooks/hax.sh",
     '\ttmux if-shell -F -t "$pane" "#{==:#{@pigeon-tap},$pid}" "set-option -p -u -t $pane @pigeon-tap" 2>/dev/null',
     "\t:", "the tap's name goes"),
    # hax: the launcher (pigeon run hax)
    ("hax: the launcher execs hax", "lib/hooks/hax.sh",
     '\texec "$hax" "$@"\n}', '\t"$hax" "$@"\n}', "launcher's process"),
    ("hax: the tap names its hax", "lib/hooks/hax.sh",
     ' ' + BS + '; set-option -p -t "$pane" @pigeon-tap "$$" 2>/dev/null; then', ' 2>/dev/null; then',
     "launcher's process|earlier hax left"),
    ("hax: a pane's own pipe is left alone", "lib/hooks/hax.sh",
     '\tif [ "${PIGEON_FIELDS[1]}" = 1 ] && [ -z "${PIGEON_FIELDS[2]}" ]; then', "\tif false; then",
     "keeps that pipe"),
    ("hax: no tap without a terminal", "lib/hooks/hax.sh",
     "pigeon_in_tmux && [ -t 0 ] && [ -t 1 ] && pigeon_hax_may_tap", "pigeon_in_tmux && pigeon_hax_may_tap",
     "with no terminal"),
    ("hax: the tap gets the pane's PIGEON_LOG", "lib/hooks/hax.sh",
     'PIGEON_CONFIG PIGEON_LOG PIGEON_DEBUG"', 'PIGEON_CONFIG PIGEON_DEBUG"', "pane's environment"),
    ("hax: a '#' is doubled for tmux", "lib/hooks/hax.sh",
     "\tREPLY=${REPLY//" + BS + "#/##}", "\t:", "pane's environment"),
    ("hax: a '%' is doubled for tmux's strftime", "lib/hooks/hax.sh",
     "\tREPLY=${REPLY//" + BS + "%/%%}", "\t:", "pane's environment"),
    ("hax: a quote is escaped for sh", "lib/hooks/hax.sh",
     "\t\t\tenv=\"$env $name='${value//" + BS + "'/$q}'\"", "\t\t\tenv=\"$env $name='$value'\"",
     "pane's environment"),
    ("hax: the watcher closes the tap when hax exits", "lib/hooks/hax.sh",
     '\ttmux if-shell -F -t "$1" "#{==:#{@pigeon-tap},$2}"', '\t: "#{==:#{@pigeon-tap},$2}"',
     "when hax exits, the tap closes"),
    ("hax: the watcher closes only its own hax's tap", "lib/hooks/hax.sh",
     '"#{==:#{@pigeon-tap},$2}"', '"1"', "earlier hax left"),
    ("hax: the watcher outlives Ctrl-C and Ctrl-Z", "lib/hooks/hax.sh",
     "\ttrap '' INT QUIT TSTP\n", "", "Ctrl-C in hax's process group|earlier hax left"),
    ("hax: a launcher loop stops at the depth limit", "lib/hooks/hax.sh",
     '\tif [ "$depth" -ge "$PIGEON_RUN_MAX_DEPTH" ]; then', "\tif false; then", "depth limit"),
    # hax: status and reset
    ("hax: status sees a hax that reports no state", "lib/install.sh",
     "\tif ! grep -a -q -F ']7501;state=' \"$hax\" 2>/dev/null; then", "\tif false; then", "status: no hax"),
    ("hax: status sees a hax with no tap", "lib/install.sh",
     '\t\t*"|hax|") untracked=', '\t\t*"|never|") untracked=', "runs hax with no tap"),
    ("hax: reset leaves an open tap's name", "lib/state.sh",
     'set-option -pqu -t "$p" @pigeon-hold-seq ' + BS + ';)',
     'set-option -pqu -t "$p" @pigeon-hold-seq ' + BS + '; set-option -pqu -t "$p" @pigeon-tap ' + BS + ';)',
     "reset leaves the name"),
]


def main():
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    # An argument keeps only the mutations whose name contains it.
    only = sys.argv[1] if len(sys.argv) > 1 else ""
    chosen = [m for m in MUTATIONS if only in m[0]]
    escaped = 0
    untracked = lambda: set(subprocess.run(["git", "ls-files", "--others", "--exclude-standard"], cwd=repo,
                                           capture_output=True, text=True).stdout.split())
    before = untracked()
    for name, paths, olds, news, flt in chosen:
        if isinstance(paths, str):
            paths, olds, news = (paths,), (olds,), (news,)
        originals = {}
        stale = ""
        for path, old in zip(paths, olds):
            full = os.path.join(repo, path)
            originals.setdefault(full, open(full, "rb").read())
            count = originals[full].decode().count(old)
            if count != 1:
                stale = f"the text to break occurs {count} times in {path}"
        if stale:
            print(f"STALE {name}: {stale}", flush=True)
            escaped += 1
            continue
        try:
            texts = {full: data.decode() for full, data in originals.items()}
            for path, old, new in zip(paths, olds, news):
                full = os.path.join(repo, path)
                texts[full] = texts[full].replace(old, new)
            for full, text in texts.items():
                open(full, "w").write(text)
            # A string is a bats --filter; a list is a command, red when it fails.
            argv = ["bats", "--filter", flt, "tests"] if isinstance(flt, str) else flt
            try:
                r = subprocess.run(argv, cwd=repo, capture_output=True, text=True, timeout=300)
            except subprocess.TimeoutExpired:
                r = None
        finally:
            for full, data in originals.items():
                open(full, "wb").write(data)
        # Broken code can write where working code never would. A test must
        # keep that out of the checkout, so anything left there is reported.
        left = untracked() - before
        if left:
            print(f"LEFT  {name}: its tests left {sorted(left)} in the checkout", flush=True)
            escaped += 1
            before |= left
        if r is None:
            # A test that hangs instead of failing needs fixing too.
            print(f"HUNG  {name}: the tests ran past 300 s", flush=True)
            escaped += 1
            continue
        if not isinstance(flt, str):
            if r.returncode != 0:
                fail = next((l.strip() for l in r.stdout.splitlines() if l.startswith("FAIL")), r.stdout.strip()[-120:])
                print(f"red   {name}: {' '.join(flt[-1:])} failed, e.g. '{fail}'", flush=True)
            else:
                print(f"GREEN {name}: {' '.join(flt)} still passes, so it doesn't pin this rule", flush=True)
                escaped += 1
            continue
        lines = r.stdout.splitlines()
        ran = sum(1 for l in lines if l.startswith(("ok ", "not ok ")))
        failed = [l.split(" ", 3)[-1] for l in lines if l.startswith("not ok ")]
        if ran == 0:
            print(f"STALE {name}: --filter '{flt}' selects no test", flush=True)
            escaped += 1
        elif failed:
            print(f"red   {name}: {len(failed)} of {ran} failed, e.g. '{failed[0]}'", flush=True)
        else:
            print(f"GREEN {name}: all {ran} tests still pass, so none pins this rule", flush=True)
            escaped += 1
    print(f"{len(chosen) - escaped} of {len(chosen)} mutations caught", flush=True)
    return 1 if escaped else 0


if __name__ == "__main__":
    sys.exit(main())
