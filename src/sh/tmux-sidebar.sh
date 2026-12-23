#!/bin/sh
# tmux-sidebar: a mouse-driven vertical sidebar listing the sessions, windows
# and panes of a tmux server, and steering that server on click.
#
# Plain POSIX sh + awk (+ stty, dd, cmp, mktemp). Written to run unchanged under
# busybox ash, dash, bash and the BSD/macOS /bin/sh. awk does the parsing and
# drawing. Same options and behaviour as the Rust implementation (../rust).
#
# Limits: awk length/substr are byte-based in some awks (mawk, busybox without
# Unicode), so a long non-ASCII name may be cut mid-character.

TMUXSB_VERSION=0.2.0     # keep equal to version in ../rust/Cargo.toml
SEP='<|>'                # printable on purpose: newer tmux escapes control characters

usage() {
    cat >&2 <<'EOF'
usage:
  tmux-sidebar version
  tmux-sidebar resize-pane [--outer SOCKET] [--width N]
  tmux-sidebar [sidebar] [--inner SOCKET] [--outer SOCKET] [--width N] [--no-auto-size] [--no-sessions] [--no-windows] [--no-panes]
  tmux-sidebar start [-n|--new] [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size]
                     [--no-sessions] [--no-windows] [--no-panes]
  tmux-sidebar restart [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size]
                     [--no-sessions] [--no-windows] [--no-panes]

SOCKET is a tmux socket name (-L), or a socket path (-S) if it contains a slash.
Defaults: --inner default, --outer mgmt, --width 12.
--width is the sidebar's fixed width: unless --no-auto-size is given, the sidebar
keeps its pane at exactly that width as the terminal is resized (on very narrow terminals
it is capped at a quarter of the window). resize-pane does that once, for the sidebar
pane(s) of --outer.
The socket, config, and sidebar options have environment variables (e.g. TMUXSB_INNER,
TMUXSB_MGMT_CONFIG, TMUXSB_WIDTH, TMUXSB_NO_PANES). Precedence: flag > env > default.

sidebar (default) controls the --inner server; click a session/window/pane to
switch there; q or Ctrl-C quits.
restart kills the --outer server (the inner one is untouched), then does start.
start launches the management tmux (--outer): sidebar left, "tmux attach" to the
--inner server right. Without --mgmt-config the built-in outer config is used.
Use -n or --new to generate an outer socket name in place of --outer.
EOF
}

MODE=sidebar
die() { printf 'tmux-sidebar %s: %s\n' "$MODE" "$*" >&2; exit 1; }
fail() { printf '%s\n' "$*" >&2; usage; exit 2; }

# tm SOCKET args...: run tmux against a socket name (-L) or path (-S).
tm() {
    _tm_s=$1; shift
    case $_tm_s in */*) set -- -S "$_tm_s" "$@";; *) set -- -L "$_tm_s" "$@";; esac
    tmux "$@"
}

# ---------------------------------------------------------------- options ----

parse_bool() {   # prints 1 or 0; returns 1 if not a boolean
    case $1 in
        1|t|T|TRUE|true|True) echo 1;;
        0|f|F|FALSE|false|False) echo 0;;
        *) return 1;;
    esac
}

env_bool() {     # env_bool NAME DEFAULT   (reads $TMUXSB_NAME)
    eval "_eb=\${TMUXSB_$1:-}"
    parse_bool "$_eb" || echo "$2"
}

# parse_opts args...: flag > TMUXSB_* env > default. Sets INNER OUTER MGMT_CONFIG
# WIDTH NO_AUTO_SIZE NO_SESSIONS NO_WINDOWS NO_PANES and REST (first non-flag arg).
parse_opts() {
    INNER=${TMUXSB_INNER:-default}
    OUTER=${TMUXSB_OUTER:-mgmt}
    NEW_OUTER=0
    MGMT_CONFIG=${TMUXSB_MGMT_CONFIG:-}
    WIDTH=${TMUXSB_WIDTH:-12}
    case $WIDTH in ''|*[!0-9]*) WIDTH=12;; esac     # bad env value: ignore
    NO_AUTO_SIZE=$(env_bool NO_AUTO_SIZE 0)
    NO_SESSIONS=$(env_bool NO_SESSIONS 0)
    NO_WINDOWS=$(env_bool NO_WINDOWS 0)
    NO_PANES=$(env_bool NO_PANES 0)
    REST=
    while [ $# -gt 0 ]; do
        _a=$1
        case $_a in
            --) shift; REST=${1:-}; break;;
            -?*) ;;
            *) REST=$_a; break;;
        esac
        _n=${_a#-}; _n=${_n#-}
        case $_n in
            *=*) _v=${_n#*=}; _n=${_n%%=*}; _hv=1;;
            *) _v=; _hv=0;;
        esac
        case $_n in
            h|help) usage; exit 0;;
            n|new|no-auto-size|no-sessions|no-windows|no-panes)
                case $_n in
                    n|new) [ "$MODE" = start ] || fail "flag provided but not defined: -$_n";;
                esac
                if [ $_hv = 1 ]; then
                    _b=$(parse_bool "$_v") || fail "invalid boolean value \"$_v\" for -$_n"
                else
                    _b=1
                fi
                case $_n in
                    n|new) NEW_OUTER=$_b;;
                    no-auto-size) NO_AUTO_SIZE=$_b;;
                    no-sessions) NO_SESSIONS=$_b;;
                    no-windows) NO_WINDOWS=$_b;;
                    no-panes) NO_PANES=$_b;;
                esac;;
            inner|outer|width|mgmt-config)
                if [ "$_n" = mgmt-config ] && [ "$MODE" != start ] && [ "$MODE" != restart ]; then
                    fail "flag provided but not defined: -$_n"
                fi
                if [ $_hv = 0 ]; then
                    shift
                    [ $# -gt 0 ] || fail "flag needs an argument: -$_n"
                    _v=$1
                fi
                case $_n in
                    inner) INNER=$_v;;
                    outer) OUTER=$_v;;
                    mgmt-config) MGMT_CONFIG=$_v;;
                    width)
                        case $_v in ''|*[!0-9]*) fail "invalid value \"$_v\" for flag -width";; esac
                        WIDTH=$_v;;
                esac;;
            *) fail "flag provided but not defined: -$_n";;
        esac
        shift
    done
}

check_width() { [ "$WIDTH" -ge 1 ] 2>/dev/null || { printf 'tmux-sidebar %s: --width must be positive\n' "$MODE" >&2; exit 2; }; }

all_hidden() { [ "$NO_SESSIONS" = 1 ] && [ "$NO_WINDOWS" = 1 ] && [ "$NO_PANES" = 1 ]; }

# ------------------------------------------------------------------ sizes ----

term_size() {    # sets ROWS COLS
    set -- $(stty size 2>/dev/null)
    ROWS=${1:-24}; COLS=${2:-80}
    case $ROWS in ''|*[!0-9]*) ROWS=24;; esac
    case $COLS in ''|*[!0-9]*) COLS=80;; esac
}

# Width the sidebar should have in a window of $1 columns: the fixed width,
# capped at a quarter of the window on very narrow terminals.
sidebar_width() {
    _w=$(( $1 / 4 ))
    [ "$_w" -gt "$WIDTH" ] && _w=$WIDTH
    [ "$_w" -lt 1 ] && _w=1
    echo "$_w"
}

autosize() {     # resize our own outer pane to the sidebar width
    [ -n "${TMUX_PANE:-}" ] || return 0
    _o=$(tm "$OUTER" display-message -p -t "$TMUX_PANE" "#{window_width}$SEP#{pane_width}" 2>/dev/null) || return 0
    _ww=${_o%%"$SEP"*}; _pw=${_o##*"$SEP"}
    case $_ww in ''|*[!0-9]*) return 0;; esac
    case $_pw in ''|*[!0-9]*) return 0;; esac
    _want=$(sidebar_width "$_ww")
    [ "$_want" -eq "$_pw" ] || tm "$OUTER" resize-pane -t "$TMUX_PANE" -x "$_want" >/dev/null 2>&1
    return 0
}

focus_work() {   # a click focused this pane in the outer tmux; hand focus back
    [ -n "${TMUX_PANE:-}" ] && tm "$OUTER" select-pane -R -t "$TMUX_PANE" >/dev/null 2>&1
    return 0
}

# ---------------------------------------------------------------- sidebar ----

# awk program: parses the tmux output and draws the screen. Reads sections
# (@@O outer, @@I inner, @@X inner unreachable) on stdin; writes the screen to
# stdout and the click table ("<row> <shell command>") to ROWS_FILE.
write_awk() {
    cat > "$1" <<'EOF'
function shq(s,   out, n, parts, i) {
    n = split(s, parts, "\047")
    out = parts[1]
    for (i = 2; i <= n; i++) out = out "\047\\\047\047" parts[i]
    return "\047" out "\047"
}
function fit(s, w,   n) {
    s = substr(s, 1, w)
    n = length(s)
    if (n < w) s = s substr(BLANK, 1, w - n)
    return s
}
function addrow(text, head, active, act) {
    nr++; rtext[nr] = text; rhead[nr] = head; ractive[nr] = active; ract[nr] = act
}
BEGIN {
    FS = "[<][|][>]"
    best = -1
    for (i = 0; i < W; i++) BLANK = BLANK " "
}
$0 == "@@O" { sec = "O"; next }
$0 == "@@I" { sec = "I"; ok = 1; next }
$0 == "@@X" { sec = "X"; next }
sec == "O" {
    if ($0 == "") next
    if ($1 == "T") { tty[$2] = 1; nt++ }
    else if (!seenprefix) { prefix = $0; seenprefix = 1 }
    next
}
sec == "I" {
    if ($1 == "S") { ns++; sn[ns] = $2 }
    else if ($1 == "W") { nw++; ws[nw] = $2; wi[nw] = $3; wn[nw] = $4; wa[nw] = $5 }
    else if ($1 == "P") { np++; pid[np] = $2; ps[np] = $3; pw[np] = $4; pix[np] = $5; pc[np] = $6; pa[np] = $7 }
    else if ($1 == "C") {
        # steer only a client on one of our sibling ttys, when we know them
        if (nt > 0 && !($3 in tty)) next
        a = $2 + 0
        if (a > best) { best = a; client = $3; cursess = $4 }
    }
    next
}
END {
    if (prefix != "") { addrow("Prefix: " prefix, 1, 0, ""); addrow("", 0, 0, "") }
    if (!ok) {
        addrow("tmux server unreachable", 0, 0, "")
    } else {
        if (client == "" && ns > 0) cursess = sn[1]
        curwin = -1
        for (i = 1; i <= nw; i++) if (ws[i] == cursess && wa[i] == "1") curwin = wi[i]
        sw = (client != "") ? " ; tm \"$INNER\" switch-client -c " shq(client) " -t " shq("=" cursess) : ""
        if (!HS) {
            addrow("SESSIONS", 1, 0, "")
            for (i = 1; i <= ns; i++)
                addrow(" " sn[i], 0, (sn[i] == cursess),
                    (client != "") ? "tm \"$INNER\" switch-client -c " shq(client) " -t " shq("=" sn[i]) : "")
        }
        if (!HW) {
            if (nr > 0) addrow("", 0, 0, "")
            addrow("WINDOWS " cursess, 1, 0, "")
            for (i = 1; i <= nw; i++) if (ws[i] == cursess)
                addrow(" " wi[i] " " wn[i], 0, (wi[i] == curwin),
                    "tm \"$INNER\" select-window -t " shq("=" ws[i] ":" wi[i]) \
                    ((client != "") ? " ; tm \"$INNER\" switch-client -c " shq(client) " -t " shq("=" ws[i]) : ""))
        }
        if (!HP) {
            if (nr > 0) addrow("", 0, 0, "")
            addrow("PANES", 1, 0, "")
            for (i = 1; i <= np; i++) if (ps[i] == cursess && pw[i] == curwin)
                addrow(" " pix[i] " " pc[i], 0, (pa[i] == "1"),
                    "tm \"$INNER\" select-window -t " shq("=" ps[i] ":" pw[i]) \
                    " ; tm \"$INNER\" select-pane -t " shq(pid[i]) \
                    ((client != "") ? " ; tm \"$INNER\" switch-client -c " shq(client) " -t " shq("=" ps[i]) : ""))
        }
    }
    printf "" > ROWS_FILE
    for (i = 1; i <= nr; i++) if (ract[i] != "") print i " " ract[i] > ROWS_FILE
    close(ROWS_FILE)
    buf = "\033[H"
    for (i = 1; i <= H; i++) {
        buf = buf sprintf("\033[%d;1H", i)
        if (i <= nr) {
            t = rtext[i]
            if (ractive[i]) t = "*" substr(t, 2)
            if (rhead[i]) buf = buf "\033[1m" fit(t, W) "\033[0m"
            else buf = buf fit(t, W)
        } else buf = buf BLANK
    }
    printf "%s", buf
}
EOF
}

snapshot() {     # query tmux, render into $TMPD/screen.new and $TMPD/rows
    _ok=1
    _inner=$(tm "$INNER" \
        list-sessions -F "S$SEP#{session_name}$SEP#{session_attached}" \; \
        list-windows -a -F "W$SEP#{session_name}$SEP#{window_index}$SEP#{window_name}$SEP#{window_active}" \; \
        list-panes -a -F "P$SEP#{pane_id}$SEP#{session_name}$SEP#{window_index}$SEP#{pane_index}$SEP#{pane_current_command}$SEP#{pane_active}" \; \
        list-clients -F "C$SEP#{client_activity}$SEP#{client_tty}$SEP#{client_session}" 2>/dev/null) || _ok=0
    if [ -n "${TMUX_PANE:-}" ]; then
        _outer=$(tm "$OUTER" show-options -gv prefix \; list-panes -t "$TMUX_PANE" -F "T$SEP#{pane_tty}" 2>/dev/null)
    else
        _outer=$(tm "$OUTER" show-options -gv prefix 2>/dev/null)
    fi
    {
        printf '@@O\n%s\n' "$_outer"
        if [ $_ok = 1 ]; then printf '@@I\n%s\n' "$_inner"; else printf '@@X\n'; fi
    } | awk -v W="$COLS" -v H="$ROWS" -v HS="$NO_SESSIONS" -v HW="$NO_WINDOWS" -v HP="$NO_PANES" \
            -v ROWS_FILE="$TMPD/rows" -f "$TMPD/render.awk" > "$TMPD/screen.new"
}

cleanup() {
    printf '\033[?1006l\033[?1000l\033[?25h\033[?1049l'
    [ -n "${OLD_STTY:-}" ] && stty "$OLD_STTY" 2>/dev/null
    [ -n "${TMPD:-}" ] && rm -rf "$TMPD"
}

run_sidebar() {
    MODE=sidebar
    parse_opts "$@"
    [ -n "$REST" ] && INNER=$REST            # legacy positional socket
    check_width
    all_hidden && { echo "tmux-sidebar: all sections disabled" >&2; exit 2; }
    [ -t 0 ] || { echo "stdin is not a terminal" >&2; exit 1; }
    unset TMUX                                # never target our own server by accident
    TMPD=$(mktemp -d "${TMPDIR:-/tmp}/tmuxsb.XXXXXX") || die "cannot create a temp directory"
    write_awk "$TMPD/render.awk"
    ESC=$(printf '\033'); CTRLC=$(printf '\003')

    OLD_STTY=$(stty -g)
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    WINCH=
    trap 'WINCH=1' WINCH
    # raw; a read returns after 0.4 s with no data (VTIME is in tenths of a second)
    stty raw -echo 2>/dev/null && stty min 0 time 4
    # alt screen, hide cursor, mouse (press/release + SGR coordinates)
    printf '\033[?1049h\033[?25l\033[?1000h\033[?1006h'

    # tag our outer pane (so resize-pane finds it) and size it
    if [ -n "${TMUX_PANE:-}" ]; then
        tm "$OUTER" set-option -p -t "$TMUX_PANE" @tmux_sidebar 1 >/dev/null 2>&1
        [ "$NO_AUTO_SIZE" = 1 ] || autosize
    fi

    term_size
    FORCE=1
    while :; do
        if [ -n "$WINCH" ]; then
            WINCH=
            [ "$NO_AUTO_SIZE" = 1 ] || autosize
            term_size
            FORCE=1
        fi
        snapshot
        if [ -n "$FORCE" ]; then printf '\033[2J'; cat "$TMPD/screen.new"; FORCE=
        elif ! cmp -s "$TMPD/screen.new" "$TMPD/screen" 2>/dev/null; then cat "$TMPD/screen.new"
        fi
        mv -f "$TMPD/screen.new" "$TMPD/screen"

        chunk=$(dd bs=64 count=1 2>/dev/null)
        [ -n "$chunk" ] || continue
        # a mouse report may arrive in pieces: ESC [ < b ; x ; y M|m
        case $chunk in
            *"$ESC"'[<'*)
                _t=0
                while :; do
                    case $chunk in *[Mm]) break;; esac
                    _t=$((_t + 1)); [ $_t -le 3 ] || break
                    _more=$(dd bs=64 count=1 2>/dev/null)
                    [ -n "$_more" ] || break
                    chunk=$chunk$_more
                done;;
        esac
        case $chunk in *q*|*"$CTRLC"*) exit 0;; esac
        # rows of left-button presses
        _ys=$(printf '%s' "$chunk" | awk 'BEGIN { RS = "\033" } /^\[<0;[0-9]+;[0-9]+M/ { n = split($0, a, ";"); y = a[3]; sub(/M.*/, "", y); print y }')
        for _y in $_ys; do
            _act=$(awk -v y="$_y" '{ i = index($0, " "); if (substr($0, 1, i - 1) == y) { print substr($0, i + 1); exit } }' "$TMPD/rows")
            [ -n "$_act" ] || continue
            eval "$_act" >/dev/null 2>&1
            focus_work
        done
    done
}

# ------------------------------------------------------------ resize-pane ----

run_resize_pane() {
    MODE=resize-pane
    parse_opts "$@"
    check_width
    _out=$(tm "$OUTER" list-panes -a -F "#{pane_id}$SEP#{window_width}$SEP#{pane_width}$SEP#{@tmux_sidebar}" 2>/dev/null) ||
        die "no tmux server reachable on the outer socket"
    _list=$(printf '%s\n' "$_out" | awk -F '[<][|][>]' -v W="$WIDTH" '$4 == "1" {
        want = int(($2 + 0) / 4); if (want > W) want = W; if (want < 1) want = 1
        print $1, $3 + 0, want }')
    _n=0
    while read -r _id _pw _want; do
        [ -n "$_id" ] || continue
        _n=$((_n + 1))
        [ "$_want" -eq "$_pw" ] || tm "$OUTER" resize-pane -t "$_id" -x "$_want" >/dev/null 2>&1
        echo "$_id: $_pw -> $_want columns"
    done <<EOF
$_list
EOF
    [ "$_n" -gt 0 ] || die "no sidebar pane found in the outer server (a running sidebar tags its pane)"
}

# ------------------------------------------------------------ start/restart --

write_outer_conf() {
    cat > "$1" <<'EOF'
# Minimal config for the OUTER ("management") tmux server.
# Its only job: hold the sidebar pane (left) and the inner tmux (right).
# Prefix is Ctrl+A so Ctrl+B passes straight through to the inner tmux.

set -g prefix C-a
unbind C-b
bind C-a send-prefix        # Ctrl+A Ctrl+A sends a literal Ctrl+A to the pane

set -g status off           # the inner tmux shows the only status bar
set -g escape-time 0
set -g mouse on             # mouse reaches the sidebar; inner tmux gets it in the right pane
set -g history-limit 1000
set -g focus-events on
set -g default-terminal "tmux-256color"
set -g detach-on-destroy on
set -g remain-on-exit off
set -gq allow-passthrough all # forward wrapped sequences from visible and hidden panes

# Preserve modified keys for the inner tmux using CSI-u (tmux 3.5+).
set -sq extended-keys always
set -sq extended-keys-format csi-u
set -as terminal-features ',xterm*:RGB:extkeys:usstyle:hyperlinks:clipboard:sync,ghostty:extkeys'

# Outer shortcuts (prefix = Ctrl+A)
bind Left  select-pane -L
bind Right select-pane -R
bind d detach-client
bind q kill-session         # tear the whole management session down
EOF
}

sock_flag() { case $1 in */*) echo -S;; *) echo -L;; esac; }

# Make the outer server forward the clipboard to the terminal. Set at run time,
# before attaching, so it also covers --mgmt-config and a running server.
# Failures are ignored: older tmux lacks some of these.
pass_clipboard() {
    # accept OSC 52 from the panes and forward it
    tm "$OUTER" set-option -s -g set-clipboard on >/dev/null 2>&1
    # assume the terminal takes OSC 52; a fixed index never piles up
    tm "$OUTER" set-option -s -g 'terminal-features[100]' '*:clipboard' >/dev/null 2>&1
    # DCS-wrapped sequences; "all" (tmux 3.4+) includes hidden panes
    tm "$OUTER" set-option -s -g allow-passthrough on >/dev/null 2>&1
    tm "$OUTER" set-option -s -g allow-passthrough all >/dev/null 2>&1
}

run_start() {    # run_start restart?
    _restart=$1; shift
    if [ "$_restart" = 1 ]; then MODE=restart; else MODE=start; fi
    parse_opts "$@"
    if [ -n "${TMUX:-}" ] || [ -n "${TMUX_PANE:-}" ]; then
        die "run from outside tmux (detach first)"
    fi
    check_width
    all_hidden && die "all sections disabled"
    command -v tmux >/dev/null 2>&1 || die "tmux not found in PATH"
    case $0 in
        /*) _exe=$0;;
        */*) _exe=$(cd "$(dirname "$0")" && pwd)/$(basename "$0");;
        *) _exe=$(command -v "$0");;
    esac
    _target='=mgmt'

    if [ "$_restart" = 1 ]; then
        tm "$OUTER" kill-server >/dev/null 2>&1
    fi

    _of=$(sock_flag "$OUTER"); _if=$(sock_flag "$INNER")
    if [ "$NEW_OUTER" = 0 ] && tm "$OUTER" has-session -t "$_target" >/dev/null 2>&1; then
        pass_clipboard
        exec tmux "$_of" "$OUTER" attach -t "$_target"
    fi
    # make sure the inner server has a session for the sidebar to show
    if ! tm "$INNER" has-session >/dev/null 2>&1; then
        # Another launcher may have created the session after our first probe.
        if ! _err=$(tm "$INNER" new-session -d -s main 2>&1) &&
            ! tm "$INNER" has-session >/dev/null 2>&1; then
            die "cannot start inner tmux: $_err"
        fi
    fi

    if [ "$NEW_OUTER" = 1 ]; then
        # The launcher's PID separates concurrent starts; probe in case a PID was reused.
        _i=1
        while :; do
            OUTER=mgmt-$$-$_i
            tm "$OUTER" display-message -p '#{socket_path}' >/dev/null 2>&1 || break
            _i=$((_i + 1))
        done
        _of=-L
    fi

    # outer config: the user's file, or the built-in one in a temp file
    _temp=
    if [ -z "$MGMT_CONFIG" ]; then
        _cfg=$(mktemp "${TMPDIR:-/tmp}/tmuxsb-outer.XXXXXX") || die "cannot create a temp file"
        write_outer_conf "$_cfg"
        _temp=$_cfg
    else
        _cfg=$MGMT_CONFIG
        [ -r "$_cfg" ] || die "cannot read $_cfg"
    fi
    term_size    # create at the real terminal size so the width is not rescaled on attach

    # right pane: the inner tmux (argv form, no shell; TMUX unset so it is not "nested")
    if ! tmux -f "$_cfg" "$_of" "$OUTER" new-session -d -x "$COLS" -y "$ROWS" -s mgmt \
            env -u TMUX tmux "$_if" "$INNER" attach; then
        [ -n "$_temp" ] && rm -f "$_temp"
        die "cannot create outer session"
    fi
    # left pane: the sidebar
    if [ -x "$_exe" ]; then set -- "$_exe"; else set -- /bin/sh "$_exe"; fi
    set -- "$@" sidebar --inner "$INNER" --outer "$OUTER" --width "$WIDTH"
    [ "$NO_AUTO_SIZE" = 1 ] && set -- "$@" --no-auto-size
    [ "$NO_SESSIONS" = 1 ] && set -- "$@" --no-sessions
    [ "$NO_WINDOWS" = 1 ] && set -- "$@" --no-windows
    [ "$NO_PANES" = 1 ] && set -- "$@" --no-panes
    if ! tm "$OUTER" split-window -hb -l "$WIDTH" -t "$_target:" "$@"; then
        [ "$NEW_OUTER" = 1 ] && tm "$OUTER" kill-session -t "$_target" >/dev/null 2>&1
        [ -n "$_temp" ] && rm -f "$_temp"
        die "cannot create sidebar pane"
    fi
    tm "$OUTER" select-pane -R -t "$_target:" >/dev/null 2>&1
    # Send CSI-u Shift+Enter even to existing panes in legacy keyboard mode.
    tm "$INNER" bind-key -n S-Enter send-keys -l "$(printf '\033[13;2u')" >/dev/null 2>&1
    [ -n "$_temp" ] && rm -f "$_temp"          # the server has read the config by now
    [ "$NEW_OUTER" = 1 ] && printf 'tmux-sidebar: outer socket %s\n' "$OUTER" >&2
    pass_clipboard
    exec tmux "$_of" "$OUTER" attach -t "$_target"
}

# ------------------------------------------------------------------- main ----

case ${1:-} in
    version|--version|-version) echo "tmux-sidebar $TMUXSB_VERSION";;
    start) MODE=start; shift; run_start 0 "$@";;
    restart) MODE=restart; shift; run_start 1 "$@";;
    resize-pane) shift; run_resize_pane "$@";;
    sidebar) shift; run_sidebar "$@";;
    *) run_sidebar "$@";;
esac
