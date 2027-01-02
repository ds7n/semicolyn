#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2027 True Positive LLC
# SPDX-License-Identifier: GPL-3.0-only
# Throwaway spike: never merged. Which nudge reaches a pane that asked for focus events
# while a hidden client (B) and a desktop (D) are attached? Prints SPIKE lines.
set -uo pipefail
export LC_ALL=C.UTF-8 TERM=xterm-256color
unset TMUX
D=$(mktemp -d); S=$D/s; LOG=$D/pane.log
t() { tmux -S "$S" "$@"; }
say() { echo "SPIKE $*"; }
say "$(tmux -V)"
t -f /dev/null new-session -d -s x -x 60 -y 40 "sh -c 'stty raw -echo; printf \"\\033[?1004h\"; exec cat > $LOG'"
t set -g allow-passthrough on; t set -g focus-events on

attach() {
  mkfifo "$D/$1.in"; sleep 600 > "$D/$1.in" &
  local f=""; [ -n "$4" ] && f="-f $4"
  script -qfc "stty cols $2 rows $3; exec tmux -S $S attach $f -t x" "$D/$1.log" < "$D/$1.in" > /dev/null 2>&1 &
  sleep 1
}
clients() { t list-clients -F '#{client_width}x#{client_height} #{client_flags}' | while read -r l; do say "  client $l"; done; }
# seen LABEL: what the pane got since the last call
POS=0
seen() { sleep 0.7; say "$1: [$(tail -c +$((POS + 1)) "$LOG" | cat -v)]"; POS=$(stat -c %s "$LOG"); }

attach A 60 40 ""; clients; seen "A attached"
printf '\033[O\033[I' > "$D/A.in"; seen "A alone, out+in together"
printf '\033[O' > "$D/A.in"; sleep 0.5; printf '\033[I' > "$D/A.in"; seen "A alone, out, 0.5s, in"
attach B 1 1 "ignore-size,read-only"; clients; seen "B (hidden) attached"
printf '\033[O\033[I' > "$D/A.in"; seen "A+B, A out+in"
printf '\033[O' > "$D/B.in"; seen "A+B, B out (read-only)"; clients
printf '\033[O\033[I' > "$D/A.in"; seen "A+B after B out, A out+in"
attach D 100 50 ""; clients; seen "desktop attached"
printf '\033[O\033[I' > "$D/A.in"; seen "A+B+D, A out+in"
t send-keys -t x -H 1b 5b 4f 1b 5b 49; seen "send-keys -H out+in"
# Does the pane's program state tell whether it asked for focus events?
say "pane flags: $(t display -p -t x 'cmd=#{pane_current_command} alt=#{alternate_on} title=#{pane_title}')"
# A refresh that only the pane's program sees: resize by one row and back.
say "window=$(t display -p -t x '#{window_width}x#{window_height}')"
t kill-server
jobs -p | xargs -r kill 2>/dev/null
exit 0
