#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# plugins/avatar/avatar.sh — The AI avatar, alive on the desktop
# ==============================================================================
# Plays short transparent clips in a small mpv window that stays above the
# others: no frame, no background. One avatar = one folder of clips, where
# only 'idle.webm' is required.
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.1.0
#
# Dependencies: mpv (with the libvpx-vp9 decoder), socat, jq, xdotool ('--walk')
# Uses Bash 3.2-compatible syntax. No installation, network or autostart.
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x
set -u
umask 077

# Config
AVATAR=${AVATAR_NAME:-shell}     # Default avatar: a folder name in 'clips/'
SIZE=${AVATAR_SIZE:-420}         # Height on screen, in pixels (the clips are made at 420)
MOODS="joy think yawn"           # Emotions played on their own; any other clip waits for "play"
WALK=${AVATAR_WALK:-false}       # true: follows the mouse when it is brushed, same as "start --walk"

# Internals
case ${BASH_SOURCE[0]} in
  */*) BASE=${BASH_SOURCE[0]%/*}; [[ -n $BASE ]] || BASE=/ ;;
  *) BASE=. ;;
esac
BASE=$(CDPATH='' cd -- "$BASE" && pwd -P) || exit 1
CLIPS=$BASE/clips
AIDE_ROOT=${AIDE_ROOT:-${BASE%/*/*}}
CONFIG_DIR=${AIDE_CONF_DIR:-$AIDE_ROOT/config}
BINDINGS=$CONFIG_DIR/avatar.conf    # The user's own mouse bindings, loaded over the default ones
PACE=60                    # What the walking clips are made for: pixels per second, at 420 pixels high
DELAY=10                   # Tenths of a second between the mouse leaving and the first step
# mpv runs any command received on this socket: keep it in a folder private to the user
SOCKET=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/aide-avatar-$UID.sock

# Helpers
fail() { printf '%s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Missing dependency: $1 (no installation attempted)"; }

# Sends one JSON command to the running player, prints its answer; fails when no avatar is there
ask() { [[ -S $SOCKET ]] && printf '%s\n' "$1" | socat -t 2 - "UNIX-CONNECT:$SOCKET" 2>/dev/null; }

# Functions
usage() {
  cat <<USAGE
Usage: avatar.sh <command>

  start [name|folder] [--walk]
                        Show an avatar (default: $AVATAR); with --walk, brush it
                        with the mouse and it follows you
  play <emotion>        Play one of its clips, then go back to idle
  stop                  Say goodbye
  list                  Available avatars and their emotions

With the mouse: drag to move, double click for joy, double right click to close.
Environment: AVATAR_NAME (default avatar), AVATAR_SIZE (height in pixels, default 420),
AVATAR_WALK (true: always start with --walk).
USAGE
}

avatar_list() {
  local dir clip names
  for dir in "$CLIPS"/*/; do
    [[ -r ${dir}idle.webm ]] || continue
    names=''
    for clip in "$dir"*.webm; do
      clip=${clip##*/}
      [[ $clip == idle.webm ]] || names+=" ${clip%.webm}"
    done
    dir=${dir%/}
    printf '%s:%s\n' "${dir##*/}" "$names"
  done
}

avatar_start() {
  local avatar=$AVATAR walk=$WALK dir log mood count pick=0 round tries=0
  local -a moods playlist options

  while (( $# )); do
    case $1 in
      --walk) walk=true ;;
      -*) fail "Unknown option: $1" ;;
      *) avatar=${1:-$AVATAR} ;;
    esac
    shift
  done

  need mpv ; need socat ; need jq
  if [[ $walk == true && -n ${DISPLAY:-} ]]; then need xdotool; fi
  ask '{"command":["get_property","pid"]}' | grep -q '"success"' && fail 'An avatar is already there (avatar.sh stop)'

  # A name from 'clips/', or the path of any other folder of clips
  if [[ $avatar == */* ]]; then dir=${avatar%/}; else dir=$CLIPS/$avatar; fi
  dir=$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd -P) && [[ -r $dir/idle.webm ]] \
    || fail "No idle.webm for '$avatar'. Available: $(avatar_list | cut -d: -f1 | tr '\n' ' ')"

  if [[ $walk == true && ! -d $dir/walk ]]; then
    printf "%s\n" "This avatar cannot walk (no 'walk' folder)" >&2 ; walk=false
  fi

  # Mostly idle, with a mood drawn at random between two rests, never the same twice in a row
  moods=()
  for mood in $MOODS; do [[ -r $dir/$mood.webm ]] && moods+=("$mood"); done
  count=${#moods[@]}
  playlist=()
  for (( round = 0; round < 30; round++ )); do
    playlist+=("$dir/idle.webm" "$dir/idle.webm" "$dir/idle.webm")
    (( count )) || continue
    # A jump of 1 to count-1 places always lands on another mood
    (( count > 1 )) && pick=$(( (pick + 1 + RANDOM % (count - 1)) % count ))
    playlist+=("$dir/${moods[pick]}.webm")
  done

  # '--gpu-dumb-mode': simplest drawing. Without it, mpv 0.40 and 0.41 without a graphics card (WSL, Unkernel)
  # often show the avatar as a black silhouette
  options=(--no-config --no-audio --no-osc --osd-level=0 --msg-level=all=error
    --no-input-default-bindings "--input-conf=$BASE/avatar.conf" "--input-ipc-server=$SOCKET"
    --vd=libvpx-vp9 --vo=gpu --gpu-dumb-mode=yes --background=none --keepaspect=no
    --no-border --ontop --focus-on=never --show-in-taskbar=no --title=aide-avatar
    "--autofit=x$SIZE" --geometry=-40-0 --loop-playlist=inf --prefetch-playlist=yes)
  if [[ $OSTYPE == linux* ]]; then
    [[ -n ${DISPLAY:-}${WAYLAND_DISPLAY:-} ]] || fail 'No graphical session found (DISPLAY and WAYLAND_DISPLAY are empty)'
    # mpv takes the first one that works. X11 first, even through XWayland: a Wayland window can neither
    # place itself nor stay on top
    options+=("--gpu-context=x11egl,wayland")
  fi

  log=$SOCKET.log
  cd -- "$BASE" || fail "Unreadable folder: $BASE"
  set -m    # Own process groups: a Ctrl+C in the terminal that started them must not close them
  nohup mpv "${options[@]}" -- "${playlist[@]}" </dev/null >"$log" 2>&1 &
  until ask '{"command":["get_property","pid"]}' | grep -q '"success"'; do
    (( ++tries > 25 )) && fail "mpv did not start: $(<"$log")"
    sleep 0.2
  done
  # Same way as 'config/cli.conf': the default file first, then the user's own over it, if there is one
  if [[ -r $BINDINGS ]]; then
    ask "$(jq -nc --arg f "$BINDINGS" '{command: ["load-input-conf", $f]}')" | grep -q '"success"' \
      || printf '%s\n' "Mouse bindings not loaded: $BINDINGS" >&2
  fi
  # mpv 0.40 and 0.41 put the window back at its start position at every new clip: once shown, forget that position
  case $(ask '{"command":["get_property","mpv-version"]}') in
    *0.40.*|*0.41.*)
      until ask '{"command":["get_property","vo-configured"]}' | grep -q true || (( ++tries > 50 )); do sleep 0.1; done
      ask '{"command":["set_property","geometry",""]}' >/dev/null
    ;;
  esac
  [[ $walk == true ]] && avatar_follow "$dir" </dev/null >>"$log" 2>&1 &
  set +m
  printf '%s is here.\n' "${dir##*/}"
}

avatar_play() {
  local mood=${1:-} dir id
  [[ -n $mood ]] || fail 'Usage: avatar.sh play <emotion>'
  dir=$(ask '{"command":["get_property","path"]}' | jq -r '.data // empty') ; dir=${dir%/*}
  [[ -n $dir ]] || fail 'No avatar on screen'
  [[ $mood != */* && -r $dir/$mood.webm ]] || fail "This avatar has no '$mood' clip"

  # Insert the clip after the current one, jump to it, then take it out of the list once played
  id=$(ask "$(jq -nc --arg f "$dir/$mood.webm" '{command: ["loadfile", $f, "insert-next"]}')" | jq -r '.data.playlist_entry_id // empty')
  [[ -n $id ]] || fail "mpv refused to play '$mood'"
  ask '{"command":["playlist-next"]}' >/dev/null
  avatar_forget "$id" >/dev/null 2>&1 &
}

# Removes a played clip from the list, as soon as it is no longer the current one
avatar_forget() {
  local index
  while sleep 1; do
    index=$(ask '{"command":["get_property","playlist"]}' | jq -r --argjson id "$1" \
      'select(.data) | [.data[] | .id == $id and (.current | not)] | index(true) // "playing"')
    [[ $index == playing ]] && continue
    [[ -n $index ]] && ask "{\"command\":[\"playlist-remove\",$index]}"
    return 0
  done
}

# Walking (start --walk): brush the avatar, leave by one side, and it follows you that way.
# It never knows where the mouse is on the screen, only when it is over its own window.
avatar_follow() {
  local dir=$1 pipe=$SOCKET.pipe pace=$(( PACE * SIZE / 420 )) id screen
  local t=0 len=0 hover=no mouse=0 clip=''          # What avatar_look reads
  local X=0 Y=0 WIDTH=0 home='' was=no call='' waited=0
  local side='' last=0 pos=0 before=0 floor=0 room=0 found=0 held=0 stopping=0
  trap '' HUP    # Stays with the avatar when the terminal closes

  # One connection for the whole session: questions on 8, answers on 9
  rm -f -- "$pipe" ; mkfifo -- "$pipe" || return
  exec 8<>"$pipe" 9< <(exec 8>&- ; socat - "UNIX-CONNECT:$SOCKET" <"$pipe" 2>/dev/null)
  avatar_look ; rm -f -- "$pipe"
  # Only X11 tells where a window is: no walking on Wayland
  ask '{"command":["get_property","current-gpu-context"]}' | grep -q x11egl || return
  id=$(ask '{"command":["get_property","window-id"]}' | jq -r '.data // empty')
  read -r screen _ < <(xdotool getdisplaygeometry)

  while avatar_look; do
    if [[ -n $side ]]; then avatar_walk ; else avatar_wait ; sleep 0.1 ; fi
  done
}

# What the player shows, times in milliseconds; fails once it is gone
avatar_look() {
  local line spot
  # shellcheck disable=SC2016  # mpv expands these, not Bash; the values after ":" are for the instant between two clips
  # The mouse in one piece, {"x":1,"y":2,"hover":true}: before mpv 0.42 its fields cannot be asked one by one
  local question='{"command":["expand-text","${=time-pos:0} ${=duration:0} ${=mouse-pos} ${filename:-}"]}'
  printf '%s\n' "$question" >&8
  while read -r -t 5 line <&9; do
    [[ $line == *'"data":"'* ]] || continue    # Events and answers to other commands
    line=${line#*\"data\":\"}
    read -r t len spot clip <<<"$line"
    clip=${clip%%\"*} mouse=${spot#*:} mouse=${mouse%%,*}
    hover=no ; [[ $spot == *true* ]] && hover=yes
    [[ $clip == - ]] && { sleep 0.03 ; printf '%s\n' "$question" >&8 ; continue; }
    [[ $t == -* ]] && t=0 ; [[ $mouse == -* ]] && mouse=0
    t=$(( 10#${t/./} / 1000 )) len=$(( 10#${len/./} / 1000 ))    # "1.250000" -> 1250
    return 0
  done
  return 1
}

# Where the window really is, since the mouse can drag it; other xdotool commands may come first
avatar_place() {
  local key value
  while IFS='=' read -r key value; do
    case $key in X) X=$value ;; Y) Y=$value ;; WIDTH) WIDTH=$value ;; esac
  done < <(xdotool "$@" getwindowgeometry --shell "$id" 2>/dev/null)
}

# At rest: waits for the mouse to come, then to leave by one side
avatar_wait() {
  if [[ $hover == yes ]]; then
    [[ -n $home ]] || { avatar_place; home=$X,$Y; }
    call=''
  elif [[ $was == yes ]]; then
    waited=0
    if (( mouse < WIDTH / 3 )); then call=left; elif (( mouse > WIDTH * 2 / 3 )); then call=right; fi
  fi
  was=$hover
  [[ -n $call ]] && (( ++waited > DELAY )) && [[ $clip == idle.webm ]] || return 0

  avatar_place
  # Dragged since the last time: it has just been put there, so it stays
  if [[ $X,$Y == "$home" ]]; then avatar_leave "$call"; else home=$X,$Y; fi
  call=''
}

avatar_leave() {
  local part loop tries=0
  if [[ $1 == left ]]; then room=$X; else room=$(( screen - X - WIDTH )); fi
  (( room > pace )) || return 0    # Already at the edge
  side=$1 last=0 pos=$(( X * 1000 )) before=$(( X * 1000 )) floor=$Y room=$(( room * 1000 )) found=0 held=0 stopping=0

  # Each clip goes right after the current one: the last inserted is the first played
  for part in back step turn; do
    loop=no ; [[ $part == step ]] && loop=inf
    jq -nc --arg f "$dir/walk/$side-$part.webm" --arg o "loop-file=$loop" \
      '{command: ["loadfile", $f, "insert-next", -1, $o]}' >&8
  done
  printf '%s\n' '{"command":["playlist-next"]}' >&8
  while avatar_look && [[ $clip != "$side-turn.webm" ]] && (( ++tries < 40 )); do sleep 0.05; done
}

# Neither where it was sent nor where it was just before (a busy screen can be one move late):
# a hand is carrying it, so it lets go
avatar_carried() {
  local low=$before high=$pos
  (( low > high )) && low=$pos high=$before
  (( X < low / 1000 - 8 || X > high / 1000 + 8 || Y < floor - 8 || Y > floor + 8 )) && held=1
}

# On the way: the window moves by what the legs did since the last look
avatar_walk() {
  local moved
  case $clip in
    "$side-turn.webm") avatar_place sleep 0.03 ; avatar_carried ;;
    "$side-back.webm") sleep 0.03 ;;
    "$side-step.webm")
      (( len )) || { sleep 0.03 ; return ; }    # Between two clips mpv knows no length: not a step
      moved=$(( t - last )) last=$t
      (( moved < 0 )) && moved=$(( moved + len ))    # The step started again
      if [[ $hover == yes ]] && (( ! found )); then
        found=1    # The mouse is here: a little further, to stand under it
        (( room > WIDTH * 250 )) && room=$(( WIDTH * 250 ))
      fi
      if (( ! stopping && (held || room <= pace * (len - t)) )); then
        stopping=1    # Finish this step, then turn back
        printf '%s\n' '{"command":["set_property","loop-file","no"]}' >&8
      fi
      if (( held )); then sleep 0.03 ; return ; fi

      before=$pos room=$(( room - pace * moved ))
      if [[ $side == left ]]; then pos=$(( pos - pace * moved )); else pos=$(( pos + pace * moved )); fi
      avatar_place windowmove "$id" $(( pos / 1000 )) "$floor" sleep 0.03
      avatar_carried
    ;;
    *)
      # Arrived, or interrupted by another clip: take the walk out of the list
      ask '{"command":["get_property","playlist"]}' | jq -c --arg d "$dir/walk/" \
        '[.data[] | (.filename | startswith($d)) and (.current | not)] | indices(true) | reverse[]
        | {command: ["playlist-remove", .]}' >&8
      side='' was=$hover ; avatar_place ; home=$X,$Y
      (( found && ! held )) && ( avatar_play joy )
    ;;
  esac
}

avatar_stop() {
  ask '{"command":["quit"]}' >/dev/null || fail 'No avatar on screen'
  rm -f -- "$SOCKET" "$SOCKET.log"
}

# Composition root
avatar_main() {
  local cmd=${1:-}
  [[ $# -gt 0 ]] && shift
  case $cmd in
    start) avatar_start "$@" ;;
    play)  avatar_play "$@" ;;
    stop)  avatar_stop ;;
    list)  avatar_list ;;
    ""|-h|--help|help) usage ;;
    *) usage >&2; return 2 ;;
  esac
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && avatar_main "$@"
