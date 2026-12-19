#!/bin/bash
# Records a scripted asciinema demo of tmux-sidebar (cast + gif).
# Needs: tmux, asciinema, tmux-sidebar on PATH; agg optional (for the gif).
#   OUT=dir  output directory (default ./out)
set -eu
OUT=${OUT:-./out}; COLS=100; ROWS=30
INNER_CONF=${INNER_CONF:-$(cd "$(dirname "$0")" && pwd)/inner.tmux.conf}
mkdir -p "$OUT"
D=/tmp/tmuxsb-demo; rm -rf "$D"; mkdir -p "$D"/web "$D"/db "$D"/notes
IN="tmux -L default"; OUTER="tmux -L mgmt"; REC="tmux -L demo-rec"
unset TMUX
export TERM=xterm-256color

cleanup() { $REC kill-server 2>/dev/null || true; $OUTER kill-server 2>/dev/null || true; $IN kill-server 2>/dev/null || true; }
trap cleanup EXIT
cleanup

# ---- the "work" tmux the audience will navigate (set up off-camera) ----------
banner() { printf '\n\n   %s\n\n   %s\n' "$1" "$2" > "$D/$1.txt"; }
banner "web/editor"  "(pretend this is an editor)"
banner "db/psql"     "(pretend this is a database shell)"
banner "notes/todo"  "(pretend these are notes)"
: > "$D/app.log"; ( while sleep 1; do echo "$(date +%T) GET /index 200" >> "$D/app.log"; done ) &
LOGGER=$!; trap 'kill $LOGGER 2>/dev/null; cleanup' EXIT

# Every window has two panes: web:logs is split vertically (side by side),
# all the others horizontally (stacked).
$IN -f "$INNER_CONF" new-session -d -x 98 -y 28 -s web -n editor "less $D/web/editor.txt"
$IN split-window -t web:editor -v "bash --norc"
$IN new-window  -t web -n logs   "tail -f $D/app.log"
$IN split-window -t web:logs -h  "watch -t -n1 'echo web: worker status; echo; date'"
$IN new-window  -t web -n shell  "bash --norc"
$IN split-window -t web:shell -v "watch -t -n1 'echo web: load; echo; uptime'"
$IN new-session -d -x 98 -y 28 -s db -n psql "less $D/db/psql.txt"
$IN split-window -t db:psql -v   "bash --norc"
$IN new-window  -t db -n backup  "watch -t -n1 'echo db: nightly backup; echo; date'"
$IN split-window -t db:backup -v "top"
$IN new-session -d -x 98 -y 28 -s notes -n todo "less $D/notes/todo.txt"
$IN split-window -t notes:todo -v "bash --norc"
$IN select-pane -t web:editor.0
$IN select-window -t web:editor

# ---- the recording terminal: a tmux whose status line carries captions -------
$REC -f /dev/null new-session -d -x $COLS -y $ROWS -s rec "env -u TMUX PS1='\$ ' bash --norc"
$REC set -g status-style 'bg=colour24,fg=white,bold' \; set -g status-left-length 200 \; \
     set -g status-right '' \; set -g window-status-format '' \; set -g window-status-current-format ''
cap()  { $REC set -g status-left " $1"; }
type_() { local s=$1 i; for ((i=0;i<${#s};i++)); do $REC send-keys -t rec -l "${s:i:1}"; sleep 0.06; done; sleep 0.4; $REC send-keys -t rec Enter; }
keys() { $REC send-keys -t rec "$@"; }
# click on the sidebar row under heading $1 whose text matches regex $2
click() {
    local y
    y=$($OUTER capture-pane -p -t =mgmt:.0 | awk -v s="$1" -v p="$2" 'index($0,s)==1{f=1;next} f&&NF==0{f=0} f&&$0~p{print NR; exit}')
    [ -n "$y" ] || { echo "demo: no sidebar row $1 / $2" >&2; exit 1; }
    $REC send-keys -t rec -l "$(printf '\033[<0;4;%dM\033[<0;4;%dm' "$y" "$y")"
}

START="tmux-sidebar start"

driver() {
    while [ -z "$($REC list-clients 2>/dev/null)" ]; do sleep 0.2; done
    sleep 1
    cap "tmux-sidebar: a management tmux (left sidebar) wrapping a work tmux (right)"
    sleep 2; type_ "$START"; sleep 3

    cap "Click a SESSION: the work pane switches to it"
    sleep 2; click SESSIONS '^[ *]db *$'; sleep 2.5
    cap "Click a WINDOW: windows list follows the session"
    click WINDOWS '^[ *][0-9]+ backup'; sleep 2.5
    cap "Click a PANE: the selected pane is the darker one"
    click PANES '^[ *]0 '; sleep 2
    click PANES '^[ *]1 '; sleep 2.5

    cap "Back to the web session, logs window"
    click SESSIONS '^[ *]web *$'; sleep 2
    click WINDOWS '^[ *][0-9]+ logs'; sleep 2.5
    click PANES '^[ *]0 '; sleep 2
    cap "Leave it on db / backup / pane 1"
    click SESSIONS '^[ *]db *$'; sleep 1.5
    click WINDOWS '^[ *][0-9]+ backup'; sleep 1.5
    click PANES '^[ *]1 '; sleep 3

    cap "Detach from the management tmux: its prefix is Ctrl+A (shown at the top of the sidebar)"
    sleep 2.5; keys C-a; sleep 0.6; keys d; sleep 2
    cap "Detached. The work tmux keeps running:"
    sleep 1; type_ "tmux ls"; sleep 3

    cap "Reattach with the same command: same screen as before"
    type_ "$START"; sleep 5
    cap "Done."
    sleep 2
    $REC kill-server
}
( trap '$REC kill-server 2>/dev/null' EXIT; driver ) &

( stty cols $COLS rows $ROWS 2>/dev/null || true )
asciinema rec --overwrite -q -c "tmux -L demo-rec attach -t rec" "$OUT/demo.cast"
if command -v agg >/dev/null; then
    agg --font-size 16 --theme monokai "$OUT/demo.cast" "$OUT/demo.gif"
fi
echo "wrote $OUT/demo.cast${OUT:+ }$( [ -f "$OUT/demo.gif" ] && echo "and $OUT/demo.gif")"
