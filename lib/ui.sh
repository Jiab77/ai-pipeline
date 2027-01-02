#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2001
# ==============================================================================
# lib/ui.sh — Shared UI functions
# ==============================================================================
# Provides source-only shared functions
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.1.2
#
# Contract: LIB_DEPS
#
# Dependencies: core.sh
# Loading: source only; no output or caller shell-option changes on success.
# ==============================================================================

# Idempotent re-sourcing guard
[[ -n "${UI_SH_LOADED:-}" ]] && return 0

# Execution guard: this file is sourced, never executed
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    printf 'ui.sh: library must be SOURCED, not executed (source %s)\n' "${BASH_SOURCE[0]}" >&2
    exit 1
fi

UI_SH_LOADED=1

# -----------------------------------------------------------------------------
# UI Functions
# -----------------------------------------------------------------------------

# Get terminal width safely (portable Linux + macOS/BSD)
# `stty size < /dev/tty` reads the true tty size on BOTH Linux and macOS.
set_term_width() {
  local cols=""
  if cols=$( { stty size < /dev/tty ; } 2>/dev/null ); then   # Braces: without a terminal, bash itself prints the /dev/tty error
    cols=${cols#* }                          # "rows cols" -> cols
  elif command -v tput >/dev/null 2>&1; then
    cols=$(tput cols 2>/dev/null) || true
  fi
  [[ $cols =~ ^[0-9]+$ && $cols -gt 0 ]] || cols=${DEFAULT_TERM_WIDTH:-80}
  TERM_WIDTH=$((cols - 1))
}
get_term_width() {
  echo "$TERM_WIDTH"
}

# Define terminal window title
set_console_title() {
  echo -ne "\033]0;$1\007" >&2
}

# Tell the terminal that the model is working: it shows its own progress bar (OSC 9;4).
# Only the terminals known for it: elsewhere, OSC 9 can be a desktop notification.
set_console_busy() {
  [[ -t 2 && ( $TERM_PROGRAM == "ghostty" || -n $WT_SESSION ) ]] || return
  if [[ $1 == "on" ]]; then
    while true; do echo -ne "\033]9;4;3;0\007" >&2 ; sleep 5 ; done &    # Repeated: Ghostty hides the bar after 15 seconds without news
    BUSY_PID=$!
  elif [[ -n $BUSY_PID ]]; then
    kill "$BUSY_PID" 2>/dev/null ; wait "$BUSY_PID" 2>/dev/null
    unset BUSY_PID
    echo -ne "\033]9;4;0;0\007" >&2
  fi
}

# Show an image in the terminal with chafa, when there is a terminal to show it on.
# Written to /dev/tty only: a tool's stdout (read by the model) stays the bare path.
# Usage: preview_image <file>
preview_image() {
  [[ $IMAGE_PREVIEW == "on" && -s $1 ]] || return 0
  command -v chafa >/dev/null 2>&1 || return 0
  { : > /dev/tty; } 2>/dev/null || return 0   # No terminal: web UI, server mode
  # An unknown option makes chafa exit 2 with nothing printed: step down instead of silently
  # showing nothing. Options appeared in --link 1.18.0, --label 1.16.0, --align 1.14.0
  # (seen on Termux and macOS; Debian 12 ships 1.12.4, Debian 13 ships 1.14.5)
  local display_position="top,center"
  local rows=24 lines
  # A real image (kitty protocol: Ghostty, kitty) only scrolls with the text when it fits entirely in the
  # scroll region of the status bar, otherwise it stays stuck at the bottom: smaller in a small window,
  # and the room is made before drawing it (label and new line: 2 more rows)
  lines=$( { stty size < /dev/tty ; } 2>/dev/null ) ; lines=${lines%% *}
  [[ $lines =~ ^[0-9]+$ ]] && (( lines > 9 && rows > lines - 6 )) && rows=$(( lines - 6 ))
  printf '%*s\033[%dA' "$(( rows + 2 ))" '' "$(( rows + 2 ))" | tr ' ' '\n' > /dev/tty
  local display_size="48x$rows"
  # Under a scroll region (status bar), a picture that leaves by the top is lost: rule of the kitty protocol, seen in Ghostty.
  # Drawn with special characters instead, it follows the text into the history. tmux is NOT needed: chafa only has this
  # mode for tmux, so we ask for it, then sed removes the tmux envelope around each part
  if [[ -z $TMUX && ( $TERM == "xterm-ghostty" || $TERM == "xterm-kitty" ) ]]; then
    local e=$'\033'
    chafa --format kitty --passthrough tmux --label on --link on --align "$display_position" --size "$display_size" "$1" 2>/dev/null \
      | LC_ALL=C sed "s/${e}Ptmux;${e}//g; s/${e}${e}\\\\${e}\\\\/${e}\\\\/g" > /dev/tty
    [[ ${PIPESTATUS[0]} -eq 0 ]] && return 0
  fi
  chafa --label on --link on --align "$display_position" --size "$display_size" "$1" > /dev/tty 2>/dev/null \
    || chafa --label on --align "$display_position" --size "$display_size" "$1" > /dev/tty 2>/dev/null \
    || chafa --align "$display_position" --size "$display_size" "$1" > /dev/tty 2>/dev/null \
    || chafa --size "$display_size" "$1" > /dev/tty 2>/dev/null
  return 0
}

# Draw full width visual horizontal line
draw_line() {
  local char="${1:-─}"
  local count="${2:-$TERM_WIDTH}"
  local line
  printf -v line "%*s" "$count" ""
  echo -e "${line// /$char}"
}

# Render high-tech visual header lines
draw_header() {
  local prefix="$1"
  local char="${2:-─}"
  local line_clr="$3"
  local line_char
  local width ; width=$(get_term_width)
  [[ $prefix == *Tool* ]] && width=$((width + 1))
  local esc ; esc=$(printf '')
  local clean_prefix ; clean_prefix=$(sed "s/${esc}[[0-9;]*m//g" <<<"$prefix")
  # Measure visual length accurately, substituting emojis/wide chars with 2 chars
  local visual_prefix ; visual_prefix=$(sed 's/[👤🤖💭⚙🧠💻⚖🏛🔍ℹ✅⚠️❌]️*/xx/g' <<<"$clean_prefix")
  local prefix_len=${#visual_prefix}
  local remaining_width=$((width - prefix_len))
  printf -v line_char "%*s" "$remaining_width" ""
  echo -e "${prefix}${line_clr}${line_char// /$char}${ANSI_RESET}"
}

# Render beautiful symmetrical titles with lines on both sides
draw_symmetric_header() {
  local title="$1"
  local title_color="$2"
  local line_color="$3"
  local char="${4:-─}"
  local width ; width=$(get_term_width)
  local clean_title="[ $title ]"
  # Measure visual length accurately, substituting emojis/wide chars with 2 chars
  local visual_title ; visual_title=$(sed 's/[👤🤖💭⚙🧠💻⚖🏛🔍ℹ✅⚠️❌]️*/xx/g' <<<"$clean_title")
  local title_len=${#visual_title}
  local total_line_width=$((width - title_len))
  if [ "$total_line_width" -lt 4 ]; then
    echo -e "${line_color}──${title_color}[ ${title} ]${line_color}──${ANSI_RESET}"
    return
  fi
  local left_width=$((total_line_width / 2))
  local right_width=$((total_line_width - left_width))
  local left_line right_line
  printf -v left_line "%*s" "$left_width" ""
  printf -v right_line "%*s" "$right_width" ""
  echo -e "${line_color}${left_line// /$char}${title_color}[ ${title} ]${line_color}${right_line// /$char}${ANSI_RESET}"
}

# Link helper
create_link() {
  local url text

  if [[ $# -eq 2 ]]; then
    url="$1" ; text="$2"
  else
    url="$1" ; text="$url"
  fi

  printf '\e]8;;%s\e\\%s\e]8;;\e\\\n' "$url" "$text"
}

# Core banner
show_banner() {
  echo -e "${CLR_B_MAGENTA}"
  if [[ -n $BIN_FIGLET ]]; then
    figlet <<<"$AI_NAME"
  else
    cat << 'EOF'
    _      ___   ____   _____
   / \    |_ _| |  _ \ | ____|
  / _ \    | |  | | | ||  _|
 / ___ \ _ | | _| |_| || |___
/_/   \_(_)___(_)____(_)_____|

EOF
  fi
  echo -e "${CLR_B_CYAN}🔮 ${AI_NAME} $(create_link "https://github.com/jiab77/ai-pipeline" "AI Pipeline") | Version $(get_self_version) 🔮${ANSI_RESET}"
  echo -e "${CLR_DIM}Lead: $(create_link "https://github.com/jiab77" "Jiab77") | AI Sorcerers: $(create_link "https://github.com/aide-agent-007" "Jarvis") / $(create_link "https://github.com/claude" "Claude")${ANSI_RESET}"
  echo -e "${CLR_DIM}Link: ${ANSI_RESET}$(create_link "https://github.com/jiab77/ai-pipeline")"
  echo
}

render_markdown() {
  if command -v glow &>/dev/null; then
    glow -w "$(get_term_width)"
  else
    cat
  fi
}
