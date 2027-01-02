#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tools/update-skills.sh — Updates the installed public skills
# ==============================================================================
# The public skills come with the project, in skills/. The AI reads its own copy,
# in data/skills/, which an update of the project never touches: this script
# brings that copy up to date.
#
# It notes the SHA-256 of what it installs in data/archive/skills/installed.sha256,
# to know later what was changed since. A skill is updated as a whole or not at
# all: when a file to update was changed here, the skill stays as it is, until
# --replace is given. Files that you or the AI added are never touched, and the
# old files always go to data/archive/skills/.
#
# Without --apply, it only shows what it would do.
#
# Usage: tools/update-skills.sh [--add <skill>] [--replace <skill>] [--apply]
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.0.0
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x

# Self-Discovery Paths (Dynamic Sandbox & Root Mounting)
AIDE_ROOT="${AIDE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DATA_STORE="${AIDE_DATA_DIR:-${AIDE_ROOT}/data}"
LIB_DIR="${AIDE_LIB_DIR:-${AIDE_ROOT}/lib}"

# Internals
SOURCE="${AIDE_ROOT}/skills"
SKILLS="${DATA_STORE}/skills"
ARCHIVE="${DATA_STORE}/archive/skills"
NOTES_FILE="${ARCHIVE}/installed.sha256"    # One line per installed file: "<sha256>  <skill>/<file>"
NOTES=''
APPLY=false
ADD=' ' REPLACE=' '                         # Names given to --add and --replace, between spaces
GIVEN=''

# Helpers
die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<USAGE
Usage: ${0##*/} [--add <skill>] [--replace <skill>] [--apply]

  (nothing)           Show what would be updated, change nothing
  --apply             Do it
  --add <skill>       Also install a skill that is not there yet
  --replace <skill>   Take the published version, even where it was changed here

--add and --replace can be given several times.
USAGE
}

# True when this file was installed with this SHA-256
is_noted() { [[ $NOTES == *"$1  $2"$'\n'* ]]; }

# "SKILL.md", "SKILL.md and 3 others"
name_files() {
  case $# in
    1) printf '%s' "$1" ;;
    2) printf '%s and 1 other' "$1" ;;
    *) printf '%s and %d others' "$1" "$(( $# - 1 ))" ;;
  esac
}

# Functions
published_files() {
  (CDPATH='' cd -- "${SOURCE}/$1" && find . -name __pycache__ -prune -o -type f ! -name .DS_Store -print) | sed 's|^\./||' | sort
}

# Compares each file as published, as installed here, and as noted at the last update
compare_skill() {
  local skill="$1" file path new current line
  CHANGED=() ADDED=() REMOVED=() CONFLICTS=() OWN=()
  PUBLISHED='' NOTED=true

  while IFS= read -r file; do
    path="${skill}/${file}" current=''
    new=$(_sha256sum < "${SOURCE}/${path}") || die "Cannot read ${SOURCE}/${path}"
    PUBLISHED+="${new}  ${path}"$'\n'
    if [[ -e ${SKILLS}/${path} ]]; then
      current=$(_sha256sum < "${SKILLS}/${path}") || die "Cannot read ${SKILLS}/${path}"
    fi

    if [[ $current == "$new" ]]; then
      is_noted "$new" "$path" || NOTED=false
    elif is_noted "$new" "$path"; then
      OWN+=("$file")          # Changed here only: nothing new to install
    elif [[ -n $current ]] && is_noted "$current" "$path"; then
      CHANGED+=("$file")      # Changed in the project only
    elif [[ -z $current && $NOTES != *"  ${path}"$'\n'* ]]; then
      ADDED+=("$file")
    else
      CONFLICTS+=("$file")    # Changed on both sides, or never noted
    fi
  done < <(published_files "$skill")
  [[ -n $PUBLISHED ]] || die "Cannot list ${SOURCE}/${skill}"

  # Files that the project no longer has
  while IFS= read -r line; do
    path="${line:66}"
    [[ $path == "${skill}/"* && -f ${SKILLS}/${path} && ! -e ${SOURCE}/${path} ]] || continue
    current=$(_sha256sum < "${SKILLS}/${path}") || die "Cannot read ${SKILLS}/${path}"
    [[ $line == "$current  $path" ]] && REMOVED+=("${path#"${skill}/"}")
  done <<<"$NOTES"
}

# Everything is copied first: a full disk or a cut must not leave a skill half updated
install_files() {
  local skill="$1" file n=1
  local target="${SKILLS}/${skill}" part="${ARCHIVE}/${skill}.part"
  BACKUP="${ARCHIVE}/${skill}-$(date +%Y%m%d)"
  while [[ -e $BACKUP ]]; do n=$((n + 1)) ; BACKUP="${ARCHIVE}/${skill}-$(date +%Y%m%d)-${n}"; done

  rm -rf "$part"
  for file in "${CHANGED[@]}" "${ADDED[@]}"; do
    copy_file "${SOURCE}/${skill}/${file}" "${part}/${file}" || die "Copy failed, run it again: ${skill} was not touched"
  done

  # A new skill appears complete, in one move
  if [[ ! -e $target ]]; then
    { mkdir -p "$SKILLS" && mv "$part" "$target" ; } || die "Cannot create $target"
    return
  fi

  for file in "${CHANGED[@]}" "${REMOVED[@]}"; do
    [[ -e ${target}/${file} ]] || continue
    copy_file "${target}/${file}" "${BACKUP}/${file}" || die "Copy failed, run it again: ${skill} was not touched"
  done
  for file in "${CHANGED[@]}" "${ADDED[@]}"; do
    [[ $file == */* ]] && { mkdir -p "${target}/${file%/*}" || die "Cannot create ${target}/${file%/*}" ; }
    mv -f "${part}/${file}" "${target}/${file}" || die "Cannot write ${target}/${file}, run it again"
  done
  for file in "${REMOVED[@]}"; do
    rm -f "${target}/${file}" || die "Cannot remove ${target}/${file}, run it again"
  done
  rm -rf "$part"
}

copy_file() { mkdir -p "${2%/*}" && cp -p "$1" "$2"; }

# Replaces the lines of one skill
note_skill() {
  local skill="$1" line others=''
  while IFS= read -r line; do
    [[ -n $line && ${line:66} != "${skill}/"* ]] && others+="${line}"$'\n'
  done <<<"$NOTES"
  NOTES="${others}${PUBLISHED}"
  { mkdir -p "$ARCHIVE" && printf '%s' "$NOTES" > "${NOTES_FILE}.part" && mv -f "${NOTES_FILE}.part" "$NOTES_FILE" ; } \
    || die "Cannot write $NOTES_FILE"
}

# Composition root
while (( $# )); do
  case $1 in
    --apply) APPLY=true ;;
    --add|--replace)
      [[ -n ${2:-} && $2 != */* && -f ${SOURCE}/${2}/SKILL.md ]] || die "No published skill named '${2:-}' in $SOURCE"
      if [[ $1 == --add ]]; then ADD+="$2 "; else REPLACE+="$2 "; fi
      GIVEN+=" $1 $2" ; shift
    ;;
    -h|--help) usage ; exit 0 ;;
    *) usage >&2 ; exit 1 ;;
  esac
  shift
done

[[ -d $SOURCE ]] || die "Missing folder: $SOURCE"
[[ $SKILLS -ef $SOURCE ]] && die "$SKILLS is a link to the skills of the project: nothing to update"

# shellcheck source=/dev/null
source "${LIB_DIR}/sha256.sh" || die "Cannot load ${LIB_DIR}/sha256.sh"

# The last line break matters: is_noted looks for whole lines
[[ -r $NOTES_FILE ]] && NOTES="$(<"$NOTES_FILE")"$'\n'

todo=0 to_note=0
for folder in "$SOURCE"/*/; do
  skill="${folder%/}" skill="${skill##*/}" target="${SKILLS}/${skill}"
  [[ -f ${SOURCE}/${skill}/SKILL.md ]] || continue

  # Not ours to update
  why=''
  if [[ -L $target ]]; then
    why="it is a link"
  elif [[ -f ${SKILLS}/${skill}.md ]]; then
    why="still a single file, run tools/migrate-skills.sh first"
  elif [[ ! -e $target ]]; then
    if [[ $ADD != *" $skill "* ]]; then
      printf '[NEW]  %s: not installed (--add %s)\n' "$skill" "$skill"
      continue
    fi
  elif [[ ! -f ${target}/SKILL.md ]]; then
    why="it has no SKILL.md"
  elif [[ -n $(find "$target" -type l) ]]; then
    why="it contains a link"
  fi
  if [[ -n $why ]]; then
    printf '[KEPT] %s: %s\n' "$skill" "$why"
    continue
  fi

  compare_skill "$skill"
  if [[ $REPLACE == *" $skill "* ]]; then
    CHANGED+=("${CONFLICTS[@]}" "${OWN[@]}") CONFLICTS=() OWN=()
  fi
  if (( ${#CONFLICTS[@]} )); then
    printf '[KEPT] %s: changed here, or older than this script: %s\n' "$skill" "$(name_files "${CONFLICTS[@]}")"
    printf '       Compare: diff -r "%s" "%s"\n' "$target" "${SOURCE}/${skill}"
    printf '       Take the published version: --replace %s\n' "$skill"
    continue
  fi

  summary=''
  (( ${#CHANGED[@]} )) && summary+=", ${#CHANGED[@]} to update"
  (( ${#ADDED[@]} ))   && summary+=", ${#ADDED[@]} new"
  (( ${#REMOVED[@]} )) && summary+=", ${#REMOVED[@]} to remove"
  own=''
  (( ${#OWN[@]} )) && own=" (your changes stay: $(name_files "${OWN[@]}"))"

  if [[ -z $summary ]]; then
    printf '[OK]   %s: up to date%s\n' "$skill" "$own"
    [[ $NOTED == false ]] && to_note=$((to_note + 1))
    [[ $NOTED == false && $APPLY == true ]] && note_skill "$skill"
    continue
  fi

  todo=$((todo + 1))
  if [[ $APPLY == false ]]; then
    printf '[TODO] %s: files: %s%s\n' "$skill" "${summary#, }" "$own"
    continue
  fi
  install_files "$skill"
  note_skill "$skill"
  printf '[DONE] %s: files: %s%s\n' "$skill" "${summary#, }" "$own"
  [[ -d $BACKUP ]] && printf '       Old files: %s\n' "$BACKUP"
done

if [[ $APPLY == false ]]; then
  if (( todo > 0 )); then
    printf '\nNothing was changed. To do it: %s%s --apply\n' "$0" "$GIVEN"
  elif (( to_note > 0 )); then
    printf '\nNothing to update. Run it once with --apply: it notes what is installed, to recognize it next time.\n'
  fi
fi
exit 0
