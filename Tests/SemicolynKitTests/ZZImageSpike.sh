#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2027 True Positive LLC
# SPDX-License-Identifier: GPL-3.0-only
# Throwaway readiness spike: never merged. Prints SPIKE lines.
set -uo pipefail
export LC_ALL=C.UTF-8 TERM=xterm-256color
unset TMUX
D=$(mktemp -d); S=$D/s
t() { tmux -S "$S" "$@"; }
say() { echo "SPIKE $*"; }
say "$(tmux -V) python=$(command -v python3 || echo none)"
t -f /dev/null new-session -d -s x -x 60 -y 40 'cat'
t set -g allow-passthrough on; t set -g focus-events on
TTY=$(t display -p -t x '#{pane_tty}')

# attach NAME COLS ROWS FLAGS: a client on a pty; its output goes to $D/NAME.log, its stdin is $D/NAME.in
attach() {
  mkfifo "$D/$1.in"; sleep 600 > "$D/$1.in" &
  local f=""; [ -n "$4" ] && f="-f $4"
  script -qfc "stty cols $2 rows $3; exec tmux -S $S attach $f -t x" "$D/$1.log" < "$D/$1.in" > /dev/null 2>&1 &
  sleep 0.7
}
clients() { t list-clients -F '#{client_width}x#{client_height} type=[#{client_termtype}] act=#{client_activity} ctl=#{client_control_mode} #{client_flags}' | while read -r l; do say "  client $l"; done; }
size() { t display -p -t x '#{window_width}x#{window_height}'; }
best() { TMUX="$S,1,0" TMUX_PANE=$(t display -p -t x '#{pane_id}') tmux -S "$S" display -p '[#{client_termtype}] ctl=#{client_control_mode}'; }

attach A 60 40 ""
say "A only: window=$(size) best=$(best)"
printf '\033P>|kitty(0.40.0)\033\\' > "$D/A.in"; sleep 0.5
say "A after typed identity: best=$(best)"; clients
say "typed reply leaked into pane: $(t capture-pane -p -t x | grep -c kitty)"

attach B 10 2 "ignore-size,read-only"
attach C 1 1 "ignore-size,read-only"
say "with hidden clients: window=$(size) best=$(best)"; clients

# graphics through passthrough: 300 chunks of 4096
P=$(head -c 3072 /dev/zero | tr '\0' 'P' | base64 -w0)
for i in $(seq 1 300); do printf '\033Ptmux;\033\033_Gm=1,i=77;%s\033\033\\\033\\' "$P"; done > "$TTY"
sleep 1.5
for c in A B C; do say "$c chunks received intact: $(grep -aoF "_Gm=1,i=77;$P" "$D/$c.log" | wc -l)/300"; done

# bandwidth of ordinary output
for c in A B C; do eval "s$c=$(stat -c %s "$D/$c.log")"; done
seq 1 20000 > "$TTY"; sleep 2
for c in A B C; do b="s$c"; say "$c bytes for 20000 lines of output: $(( $(stat -c %s "$D/$c.log") - ${!b} ))"; done

# tmux -C control client as the app uses it: is it ever 'best'?
mkfifo "$D/ctl.in"; sleep 600 > "$D/ctl.in" &
tmux -S "$S" -C attach -f no-output,ignore-size -t x < "$D/ctl.in" > "$D/ctl.log" 2>&1 &
sleep 1.2; echo 'display-message -p hi' > "$D/ctl.in"; sleep 0.5
say "after control client command: best=$(best)"
sleep 1.1; printf 'z' > "$D/A.in"; sleep 0.5
say "after typing on A: best=$(best)"
sleep 1.1; printf '\033[I' > "$D/A.in"; sleep 0.5; say "after focus-in on A: best=$(best)"; clients

# does a late hidden attach make programs redraw (focus / SIGWINCH)?
t respawn-pane -k -t x "trap 'echo WINCH' WINCH; printf '\033[?1004h'; stty -echo -icanon; cat -v & wait; wait"
sleep 0.5; attach E 10 2 "ignore-size,read-only"; sleep 0.5
say "pane after a late hidden attach: $(t capture-pane -p -t x | tr '\n' ' ')"

# pane in a window that is not current
t new-window -t x 'sleep 99'; t set -g allow-passthrough on
b=$(stat -c %s "$D/B.log"); printf '\033Ptmux;\033\033_GHIDDENWINDOW\033\033\\\033\\' > "$(t display -p -t x:0 '#{pane_tty}')"; sleep 0.5
say "B receives passthrough from a background window: $(grep -ac HIDDENWINDOW "$D/B.log")"
t kill-server
jobs -p | xargs -r kill 2>/dev/null
exit 0
