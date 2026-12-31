#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tools/migrate-skills.sh — Moves the installed public skills to the new format
# ==============================================================================
# The public skills were single files (gimp.md). They are now folders with a
# SKILL.md (gimp/SKILL.md), the format of Agent Skills. The pipeline reads both,
# so nothing breaks without this script. But with both in data/skills/, the same
# skill is in the prompt twice.
#
# Only the files published in this repository and never changed since are
# replaced: they are recognized by their SHA-256. A skill that you wrote or
# changed stays as it is. Nothing is deleted: the old files go to
# data/archive/skills/, and not to a folder inside data/skills/, because the
# pipeline reads its subfolders too.
#
# Without --apply, it only shows what it would do.
#
# Usage: tools/migrate-skills.sh [--apply]
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.1.0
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
APPLY=false

# Old file name:new folder name
MOVED="avatar-animation:avatar-animation browser-automation:browser-automation claude-memory:persistent-memory
desktop:desktop discussion-analysis:discussion-analysis gimp:gimp goaccess:goaccess jarnet:jarnet pet:avatar-animation"

# SHA-256 of every version published as a single file
PUBLISHED="
e752dece94bd78b99beddd1954f70859cc326c51a1e421736cff74f509e44672 avatar-animation
cc1c5dd34e13fb4d8b984accc7a5e5ed8497b82b100c5e6b87f0769ea641da37 avatar-animation
84d58e703b7b9a00580bb48ec0eb95a62ce73d7cb86ab49377c06653c4aeeebb browser-automation
2296951437616a18317e5867fc4b3d61ee1284f3c3b4024e382a6ddb79eb1c97 browser-automation
f9dc9b63ecdec87db6aadf8b92253d74f94283e1d22c88fc71a1a760e811f283 claude-memory
d5669a1ad28d72c225f106b4462dbe22345b594929d9c3fe64f05f555a9ac93e desktop
6ec60c34bea279a9e74c56a329bb90d09250eec35839eb70dc390d9fe2ea0e54 discussion-analysis
f2255efd90d3d0e74291eb08c048d2e8a5455fc210a0dcec8015160af895ff2e gimp
501fd71fedffc3abef1c41ea9cd9e6241f8f8300ceafe2a9e3867d78c21d776f goaccess
184a3693cc3b23153cb242cc21d02ad451edd06dd8d2764387b748a617bb95d0 jarnet
d52c16d21a231028fcd8674613a468d4373a217005c5d404f00b52433d44dd5d jarnet
846222274c049006cb10a031aa71c5c9549dc24c99590e6d598264eea405e2c2 jarnet
3a79a0181533e4b6f1a45600dfcba062b8b74426dc52881927d483c010415729 jarnet
1e5d5c699ba0e3282890a49f7377467e929cd8bbdb1a0624417c66317d798d50 jarnet
c18e6f74312f207b890b226df75635583820f988321da7ebca53daa8e83360a7 pet
"

# Exit helper
die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

case "${1:-}" in
  '') ;;
  --apply) APPLY=true ;;
  *) die "Usage: ${0##*/} [--apply]" ;;
esac

[[ -d $SKILLS ]] || die "No installed skills: $SKILLS does not exist"
[[ $SKILLS -ef $SOURCE ]] && die "$SKILLS is a link to the skills of the project: nothing to migrate"

# shellcheck source=/dev/null
source "${LIB_DIR}/sha256.sh" || die "Cannot load ${LIB_DIR}/sha256.sh"

todo=0 kept=0
for pair in $MOVED; do
  old="${pair%%:*}" new="${pair#*:}"
  file="${SKILLS}/${old}.md"
  [[ -e $file || -L $file ]] || continue
  [[ -f ${SOURCE}/${new}/SKILL.md ]] || die "Missing: ${SOURCE}/${new}/SKILL.md"

  # Not ours to replace
  why=''
  if [[ -L $file ]]; then
    why="it is a link"
  else
    sum=$(_sha256sum < "$file") || die "Cannot read $file"
    [[ $PUBLISHED == *"$sum $old"$'\n'* ]] || why="it was changed"
  fi
  [[ -z $why && -e ${SKILLS}/${new} && ! -f ${SKILLS}/${new}/SKILL.md ]] && why="${new}/ exists and is not a skill"
  if [[ -n $why ]]; then
    printf '[KEPT] %s.md: %s. The new version is in %s\n' "$old" "$why" "${SOURCE}/${new}/"
    kept=$((kept + 1))
    continue
  fi

  # Never over another file
  target="${ARCHIVE}/${old}.md" n=1
  while [[ -e $target ]]; do n=$((n + 1)) ; target="${ARCHIVE}/${old}-${n}.md"; done

  todo=$((todo + 1))
  if [[ $APPLY == false ]]; then
    printf '[TODO] %s.md -> %s/, old file kept in %s\n' "$old" "$new" "$target"
    continue
  fi

  mkdir -p "$ARCHIVE" || die "Cannot create $ARCHIVE"
  if [[ ! -e ${SKILLS}/${new} ]]; then
    # Under another name until it is complete: a copy cut in the middle must never pass for a skill
    part="${ARCHIVE}/${new}.part"
    rm -rf "$part"
    { cp -R "${SOURCE}/${new}" "$part" && mv "$part" "${SKILLS}/${new}" ; } || die "Copy failed, run it again: ${old}.md was not touched"
  fi
  mv "$file" "$target" || die "Cannot move $file to $target"
  printf '[DONE] %s.md -> %s/, old file kept in %s\n' "$old" "$new" "$target"
done

(( todo + kept > 0 )) || printf 'Nothing to migrate in %s\n' "$SKILLS"
(( todo > 0 )) && [[ $APPLY == false ]] && printf '\nNothing was changed. To do it: %s --apply\n' "$0"
exit 0
