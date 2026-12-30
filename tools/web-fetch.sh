#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# tools/web-fetch.sh — Web content retrieval and static parsing tool
# ==============================================================================
# Retrieves public web content through API-aware handlers and HTML parsing,
# with an optional JavaScript browser fallback.
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.4.10
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x
set -o pipefail

# Config
USER_AGENT="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/153.0.0.0 Safari/537.36"
# TOR_HOST="127.0.0.1"
# TOR_PORT=9350
# TOR_PROXY="socks5h://${TOR_HOST}:${TOR_PORT}"

# Elements that carry no readable text, or only page chrome, in a fetched page
HTML_NOISE="script, style, noscript, template, svg, canvas, iframe, object, select, nav"

# Global state variables
USE_JS=false
NO_TOR=false
PROXY=""
URL=""

# Self-Discovery Paths (Dynamic Sandbox & Root Mounting)
AIDE_ROOT="${AIDE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DATA_STORE="${AIDE_DATA_DIR:-${AIDE_ROOT}/data}"
CONFIG_DIR="${AIDE_CONF_DIR:-${AIDE_ROOT}/config}"
LIB_DIR="${AIDE_LIB_DIR:-${AIDE_ROOT}/lib}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Internals
BIN_CURL=$(command -v curl 2>/dev/null)
BIN_CURL_IMP=$(command -v curl-impersonate 2>/dev/null)
BIN_HTMLQ=$(command -v htmlq 2>/dev/null)
SCRIPT_FILE="${0##*/}"
SCRIPT_NAME="${SCRIPT_FILE%.*}"
LOG_DIR="${DATA_STORE}/logs"
LOG_FILE="${LOG_DIR}/${SCRIPT_NAME}.log"
# shellcheck disable=SC2034  # read by load_tor_config (lib/clients.sh)
TOR_CONFIG="${CONFIG_DIR}/torrc"
WEB_BROWSE_TOOL="${SCRIPT_DIR}/web-browse.sh"

# Exit helper
die() {
  echo -e "[ERROR] $*" >&2
  exit 255
}

# Helper: Detect Termux
# is_termux() {
#   [[ -n "${TERMUX_VERSION:-}" ]] && return 0
#   [[ -d "/data/data/com.termux" ]] && return 0
#   return 1
# }

# Strings helpers
to_lower() { tr '[:upper:]' '[:lower:]' <<< "$1"; }
to_upper() { tr '[:lower:]' '[:upper:]' <<< "$1"; }

# Tor proxy endpoints for each client, from config/torrc
# shellcheck source=/dev/null
source "${LIB_DIR}/clients.sh" || die "Failed to load 'clients' library."

# Curl Wrapper: single owner of the client identity, same rule as lib/helpers.sh
# (curl-impersonate sends its own User-Agent, plain curl gets USER_AGENT).
# Both ask for a compressed answer: about 5x less to carry through Tor.
curl_wrapper() {
  if [[ -n $BIN_CURL_IMP ]]; then
    "$BIN_CURL_IMP" --compressed --impersonate "chrome150" "$@"
  elif [[ -n ${USER_AGENT:-} ]]; then
    "$BIN_CURL" --compressed -A "$USER_AGENT" "$@"
  else
    "$BIN_CURL" --compressed "$@"
  fi
}

# -----------------------------------------------------------------------------
# SHARED RENDERING HELPERS (DRY)
# -----------------------------------------------------------------------------

# Strip trailing .git and slash from a URL
clean_url() {
  local u="$1"
  u="${u%.git}"
  u="${u%/}"
  echo "$u"
}

# Collapse whitespace runs (newlines included) to one space and trim both ends.
# Pure Bash: `xargs` did this before, but it parses quotes, so an apostrophe
# made it fail ("L'été à Genève" came out empty).
squeeze() {
  local -a words
  read -r -d '' -a words <<< "$1"
  printf '%s\n' "${words[*]}"
}

# Host part of a URL, lowercase, without user info or port
url_host() {
  local host="${1#*://}"
  host="${host%%[/?#]*}"
  host="${host##*@}"
  host="${host%:*}"
  to_lower "$host"
}

# Human-readable byte size (requires `bc`)
# human_size() {
#   local size="$1"
#   local size_str="${size} B"
#   if [[ $size -gt 1048576 ]]; then
#     size_str="$(echo "scale=2; $size / 1048576" | bc) MB"
#   elif [[ $size -gt 1024 ]]; then
#     size_str="$(echo "scale=2; $size / 1024" | bc) KB"
#   fi
#   echo "$size_str"
# }

# Human-readable byte size (pure Bash)
human_size() {
  local size="$1" divisor unit

  if [[ $size -gt 1048576 ]]; then
    divisor=1048576 unit=MB
  elif [[ $size -gt 1024 ]]; then
    divisor=1024 unit=KB
  else
    printf '%s B\n' "$size"
    return
  fi

  printf '%d.%02d %s\n' \
    "$((size / divisor))" \
    "$(((size % divisor) * 100 / divisor))" \
    "$unit"
}

# Render a raw file block (used by all providers)
#   $1 = file_path
#   $2 = title_suffix (e.g. "" or " (GitLab)" or " (Codeberg Raw)")
#   $3 = meta_line (the full "> **Repository:** ..." markdown line)
#   $4 = raw_content
render_raw_file() {
  local file_path="$1"
  local title_suffix="$2"
  local meta_line="$3"
  local raw_content="$4"
  local ext="${file_path##*.}"
  [[ $ext == "$file_path" ]] && ext="text" # no extension
  echo "# 📄 File: $file_path$title_suffix"
  echo "$meta_line"
  echo ""
  echo "\`\`\`$ext"
  echo "$raw_content"
  echo "\`\`\`"
}

# Render a directory listing table
#   $1 = header_title   (e.g. "Directory" / "Directory (Codeberg)" / "Directory (GitLab)")
#   $2 = meta_line
#   $3 = json_data
#   $4 = mode          ("size" -> GitHub/Codeberg | "link" -> GitLab)
#   $5 = dir_view_base (size mode: if set, dirs show [View]($5/$name); else "-")
#   $6 = raw_project_path (link mode only)
#   $7 = branch            (link mode only)
render_dir_table() {
  local header_title="$1"
  local meta_line="$2"
  local json_data="$3"
  local mode="$4"
  local dir_view_base="${5:-}"
  local raw_project_path="${6:-}"
  local branch="${7:-}"
  echo "# 📂 $header_title"
  echo "$meta_line"
  echo ""
  if [[ $mode == "size" ]]; then
    echo "| Name | Type | Size | Download Link |"
    echo "| --- | --- | --- | --- |"
    while read -r row; do
      [[ -z $row ]] && continue
      local name type size download_url size_str
      name=$(jq -rc '.name' <<< "$row")
      type=$(jq -rc '.type' <<< "$row")
      size=$(jq -rc '.size' <<< "$row")
      download_url=$(jq -rc '.download_url // empty' <<< "$row")
      size_str=$(human_size "$size")
      if [[ $type == dir ]]; then
        if [[ -n $dir_view_base ]]; then
          echo "| 📁 $name | \`$type\` | - | [View](${dir_view_base}/${name}) |"
        else
          echo "| 📁 $name | \`$type\` | - | - |"
        fi
      else
        echo "| 📄 $name | \`$type\` | $size_str | [Raw Link]($download_url) |"
      fi
    done < <(jq -rc '.[]' <<< "$json_data" 2>/dev/null)
  else
    echo "| Name | Type | Link |"
    echo "| --- | --- | --- |"
    while read -r row; do
      [[ -z $row ]] && continue
      local name type path_item
      name=$(jq -rc '.name' <<< "$row")
      type=$(jq -rc '.type' <<< "$row")
      path_item=$(jq -rc '.path' <<< "$row")
      if [[ $type == tree ]]; then
        echo "| 📁 $name | \`directory\` | [View](${raw_project_path}/-/tree/$branch/$path_item) |"
      else
        echo "| 📄 $name | \`file\` | [Raw](${raw_project_path}/-/raw/$branch/$path_item) |"
      fi
    done < <(jq -rc '.[]' <<< "$json_data" 2>/dev/null)
  fi
}

# Render a single issue / PR / MR card
#   $1 = json_data
#   $2 = provider_label (e.g. "GitHub" / "Codeberg")
#   $3 = emoji          (e.g. "🐛" / "🏔️")
#   $4 = type_label     (e.g. "ISSUES" / "PULL" / "Issue" / "Pull Request")
#   $5 = number
#   $6 = owner
#   $7 = repo
#   $8 = author_field   (e.g. ".user.login" / ".user.username")
#   $9 = base_url       (e.g. "https://github.com/$owner/$repo")
render_issue_card() {
  local json_data="$1"
  local provider_label="$2"
  local emoji="$3"
  local type_label="$4"
  local number="$5"
  local owner="$6"
  local repo="$7"
  local author_field="$8"
  local base_url="$9"
  local title state author body comments created_at html_url
  title=$(jq -rc '.title' <<< "$json_data")
  state=$(jq -rc '.state' <<< "$json_data")
  author=$(jq -rc "$author_field" <<< "$json_data")
  comments=$(jq -rc '.comments // .user_notes_count // 0' <<< "$json_data")
  created_at=$(jq -rc '.created_at' <<< "$json_data")
  html_url=$(jq -rc '.html_url // .web_url' <<< "$json_data")
  body=$(jq -rc '.body // ""' <<< "$json_data")
  echo "# $emoji $provider_label $type_label #$number: $title"
  echo "> **Repository:** [$owner/$repo]($base_url) | **Author:** @$author | **State:** \`$state\`"
  echo "> **Created at:** $created_at | **Comments:** $comments | **Web URL:** [$html_url]($html_url)"
  echo ""
  echo "---"
  echo ""
  if [[ -n $body && $body != "null" ]]; then
    echo "$body"
  else
    echo "*No description provided.*"
  fi
}

# Render a list table (open issues / PRs / MRs)
#   $1 = title
#   $2 = meta_line
#   $3 = json_data
#   $4 = mode       ("comments" | "simple" | "branches")
#   $5 = id_field   (e.g. ".number" / ".iid")
#   $6 = author_field
#   $7 = url_field  (e.g. ".html_url" / ".web_url")
render_list_table() {
  local title="$1"
  local meta_line="$2"
  local json_data="$3"
  local mode="$4"
  local id_field="$5"
  local author_field="$6"
  local url_field="$7"
  echo "# 📋 $title"
  echo "$meta_line"
  echo ""
  case "$mode" in
    comments)
      echo "| # | Title | Author | Comments | Created At |"
      echo "| --- | --- | --- | --- | --- |"
      ;;
    simple)
      echo "| # | Title | Author | Created At |"
      echo "| --- | --- | --- | --- |"
      ;;
    branches)
      echo "| # | Title | Author | Branches | Created At |"
      echo "| --- | --- | --- | --- | --- |"
      ;;
  esac
  while read -r row; do
    [[ -z $row ]] && continue
    local id title author created_at url
    id=$(jq -rc "$id_field" <<< "$row")
    title=$(jq -rc '.title' <<< "$row")
    author=$(jq -rc "$author_field" <<< "$row")
    created_at=$(jq -rc '.created_at' <<< "$row")
    url=$(jq -rc "$url_field" <<< "$row")
    title="${title//|/\\|}"
    case "$mode" in
      comments)
        local comments
        comments=$(jq -rc '.comments // 0' <<< "$row")
        echo "| [#$id]($url) | $title | @$author | $comments | $created_at |"
        ;;
      simple)
        echo "| [#$id]($url) | $title | @$author | $created_at |"
        ;;
      branches)
        local source_branch target_branch
        source_branch=$(jq -rc '.source_branch' <<< "$row")
        target_branch=$(jq -rc '.target_branch' <<< "$row")
        echo "| [#$id]($url) | $title | @$author | \`$source_branch\` ➔ \`$target_branch\` | $created_at |"
        ;;
    esac
  done < <(jq -rc '.[]' <<< "$json_data" 2>/dev/null)
}

# Render a SourceHut hub project page from its HTML
#   $1 = html_data
#   $2 = label   (e.g. "SourceHut Project" / "SourceHut Project (Fallback from blob 404)")
#   $3 = hub_url
render_sourcehut_hub() {
  local html_data="$1"
  local label="$2"
  local hub_url="$3"
  local title desc main_text
  title=$(squeeze "$(htmlq "title" --text <<< "$html_data")")
  desc=$(squeeze "$(htmlq ".header-extension" --text <<< "$html_data")")
  main_text=$(htmlq ".markdown" --text <<< "$html_data" 2>/dev/null)
  echo "# 🌌 $label: $title"
  if [[ -n $desc ]]; then
    echo "> **Description:** $desc"
  fi
  echo "> **Source Page:** [$hub_url]($hub_url)"
  echo "---"
  echo ""
  if [[ -n $main_text ]]; then
    echo "### 📖 Project README"
    echo ""
    echo "$main_text"
  else
    echo "*No README found on project page.*"
  fi
}

# Render a discussion thread
#   $1 = JSON array of {author, date, body} (empty or missing: nothing printed)
#   $2 = total count, when the site gave only its first page (optional)
render_comments() {
  local json_data="$1" count total
  count=$(jq 'length' <<< "$json_data" 2>/dev/null)
  [[ ${count:-0} -gt 0 ]] || return 0
  total="${2:-$count}"
  echo ""
  echo "---"
  echo "### 💬 Discussion Thread ($total comments)"
  [[ $total -gt $count ]] && echo "> Showing the first $count."
  echo ""
  jq -r '.[] | "#### 👤 @\(.author) (\(.date))\n\(.body | tostring | sub("\n+$"; ""))\n\n---"' <<< "$json_data"
}

# Render one release
#   $1 = JSON {tag, name, date, author, url, body, assets: [{name, url}]}
#   $2 = provider_label (e.g. "GitLab")
#   $3 = project_link   (markdown link to the project)
render_release() {
  local json_data="$1" provider_label="$2" project_link="$3"
  local tag name date author url body
  tag=$(jq -rc '.tag' <<< "$json_data")
  name=$(jq -rc '.name' <<< "$json_data")
  date=$(jq -rc '.date' <<< "$json_data")
  author=$(jq -rc '.author' <<< "$json_data")
  url=$(jq -rc '.url' <<< "$json_data")
  body=$(jq -rc '.body' <<< "$json_data")
  echo "# 🏷️ $provider_label Release: $name"
  echo "> **Project:** $project_link | **Tag:** \`$tag\` | **Released:** $date${author:+ | **Author:** @$author}"
  echo "> **Web URL:** [$url]($url)"
  echo ""
  echo "---"
  echo ""
  if [[ $body == *[![:space:]]* ]]; then
    echo "$body"
  else
    echo "*No release notes.*"
  fi
  if [[ $(jq '.assets | length' <<< "$json_data") -gt 0 ]]; then
    echo ""
    echo "### 📦 Assets"
    echo ""
    jq -r '.assets[] | "- [\(.name)](\(.url))"' <<< "$json_data"
  fi
}

# Render a release list table
#   $1 = title, $2 = meta_line
#   $3 = JSON array of {tag, name, date, url}
render_release_table() {
  echo "# 🏷️ $1"
  echo "$2"
  echo ""
  echo "| Tag | Name | Released |"
  echo "| --- | --- | --- |"
  jq -r '.[] | "| [\(.tag)](\(.url)) | \(.name | gsub("\\|"; "\\|")) | \(.date) |"' <<< "$3"
}

# Render one commit and its diff
#   $1 = JSON {sha, message, author, date, url}
#   $2 = provider_label, $3 = project_link
#   $4 = unified diff text
render_commit() {
  local json_data="$1" provider_label="$2" project_link="$3" diff_text="$4"
  local sha message author date url
  sha=$(jq -rc '.sha' <<< "$json_data")
  message=$(jq -rc '.message' <<< "$json_data")
  author=$(jq -rc '.author' <<< "$json_data")
  date=$(jq -rc '.date' <<< "$json_data")
  url=$(jq -rc '.url' <<< "$json_data")
  echo "# 🔨 $provider_label Commit ${sha:0:12}: ${message%%$'\n'*}"
  echo "> **Project:** $project_link | **Author:** $author | **Date:** $date"
  echo "> **Web URL:** [$url]($url)"
  echo ""
  echo "---"
  echo ""
  echo "$message"
  echo ""
  echo "### 📝 Diff"
  echo ""
  echo "\`\`\`diff"
  echo "$diff_text"
  echo "\`\`\`"
}

# Render the changes of a pull or merge request
#   $1 = title, $2 = meta_line, $3 = unified diff text
render_diff() {
  echo "# 📝 $1"
  echo "$2"
  echo ""
  if [[ $3 == *[![:space:]]* ]]; then
    echo "\`\`\`diff"
    echo "$3"
    echo "\`\`\`"
  else
    echo "*No file changes.*"
  fi
}

# Render a project list table (a user's or a group's projects)
#   $1 = JSON array of {name, desc, stars, url}
render_project_table() {
  echo "| Project | Description | ⭐ |"
  echo "| --- | --- | --- |"
  jq -r '.[] | "| [\(.name)](\(.url)) | \(.desc // "" | gsub("[\r\n]+"; " ") | gsub("\\|"; "\\|")) | \(.stars) |"' <<< "$1"
}

# Convert HTML to Markdown text: headings, paragraphs, lists, code blocks,
# inline code, definition lists and tables. Reads HTML serialized by htmlq,
# whose output is regular: every element closed, attribute values in double
# quotes, and in text only &amp; &lt; &gt; &nbsp; (plus &quot; in attributes).
# Links and images are reduced to their text.
html_to_markdown() {
  # Hey CB, this part is for you mate! -- Enjoy :D
  awk '
    function decode(s) {
      gsub(/&lt;/, "<", s) ; gsub(/&gt;/, ">", s) ; gsub(/&quot;/, "\"", s)
      gsub(/&nbsp;/, " ", s) ; gsub(/&amp;/, "\\&", s)
      return s
    }
    function indent(n,   s) { s = "" ; while (n-- > 0) s = s "  " ; return s }
    function reset_prefix() { prefix = indent(depth) ; cont = prefix }
    # Print the text gathered so far as one line
    function flush(   line) {
      if (in_cell) { cur = cur " " ; return }
      line = cur ; cur = ""
      gsub(/^ +| +$/, "", line)
      if (line == "") return
      print prefix line ; printed = 1 ; blank = 0 ; prefix = cont
    }
    # End a block: flush it, then one empty line (not inside a list item or a definition)
    function para() {
      flush()
      if (in_cell) return
      if (printed && !blank && depth == 0 && !in_dd) { print "" ; blank = 1 }
    }
    function text(t) {
      if (t == "") return
      t = decode(t)
      if (in_pre) { pre = pre t ; return }
      gsub(/[ \t\r\n]+/, " ", t)
      cur = cur t
    }
    # Position of the ">" that ends the tag, skipping quoted attribute values
    function tag_end(r,   i, n, c, q) {
      n = length(r) ; q = 0
      for (i = 1; i <= n; i++) {
        c = substr(r, i, 1)
        if (c == "\"") q = !q
        else if (c == ">" && !q) return i
      }
      return 0
    }
    function handle(tag,   closing, name, marker, k, sep) {
      closing = (substr(tag, 1, 1) == "/")
      if (closing) tag = substr(tag, 2)
      if (!match(tag, /^[A-Za-z][A-Za-z0-9]*/)) return
      name = tolower(substr(tag, RSTART, RLENGTH))
      if (in_pre && name != "pre") { if (name == "br") pre = pre "\n" ; return }

      if (name ~ /^h[1-6]$/) {
        para()
        if (closing) reset_prefix()
        else { prefix = substr("######", 1, substr(name, 2) + 0) " " ; cont = "" }
      } else if (name ~ /^(p|div|section|article|main|header|footer|aside|blockquote|figure|figcaption|address|details|summary|fieldset|legend|form|center|hgroup|caption|dl)$/) {
        para()
      } else if (name == "dt") {
        if (closing) flush() ; else para()
      } else if (name == "dd") {
        if (closing) { in_dd = 0 ; para() ; reset_prefix() }
        else { flush() ; in_dd = 1 ; prefix = ": " ; cont = "  " }
      } else if (name == "br") {
        flush()
      } else if (name == "hr") {
        para() ; print "---" ; printed = 1 ; blank = 0 ; para()
      } else if (name == "ul" || name == "ol") {
        if (!closing) { if (depth == 0) para() ; else flush() ; depth++ ; ltype[depth] = name ; lcount[depth] = 0 ; reset_prefix() }
        else if (depth > 0) { flush() ; depth-- ; reset_prefix() ; if (depth == 0) para() }
      } else if (name == "li") {
        flush()
        if (closing) { reset_prefix() ; return }
        if (depth == 0) { depth = 1 ; ltype[1] = "ul" ; lcount[1] = 0 }
        lcount[depth]++
        marker = (ltype[depth] == "ol") ? lcount[depth] ". " : "- "
        prefix = indent(depth - 1) marker
        cont = indent(depth - 1) substr("          ", 1, length(marker))
      } else if (name == "pre") {
        if (!closing) { para() ; in_pre = 1 ; pre = "" ; return }
        in_pre = 0
        sub(/^\n/, "", pre) ; sub(/\n+$/, "", pre)
        print "```" ; print pre ; print "```" ; printed = 1 ; blank = 0
        para()
      } else if (name == "code") {
        cur = cur "`"
      } else if (name == "table") {
        para() ; trow = 0
      } else if (name == "tr") {
        if (!closing) { row = "" ; ncell = 0 ; return }
        if (!ncell) return
        print "| " row " |" ; printed = 1 ; blank = 0
        if (trow++ == 0) { sep = "|" ; for (k = 0; k < ncell; k++) sep = sep " --- |" ; print sep }
      } else if (name == "td" || name == "th") {
        if (!closing) { flush() ; in_cell = 1 ; cur = "" ; return }
        gsub(/^ +| +$/, "", cur) ; gsub(/\|/, "\\|", cur)
        row = (ncell++ ? row " | " : "") cur
        cur = "" ; in_cell = 0
      }
    }
    BEGIN { RS = "<" }
    NR == 1 { text($0) ; next }
    {
      rec = pending $0 ; pending = ""
      if (substr(rec, 1, 3) == "!--") {
        i = index(rec, "-->")
        if (!i) { pending = rec "<" ; next }
        text(substr(rec, i + 3)) ; next
      }
      i = tag_end(rec)
      if (!i) { pending = rec "<" ; next }
      handle(substr(rec, 1, i - 1))
      text(substr(rec, i + 1))
    }
    END {
      if (in_pre && pre != "") { print "```" ; print pre ; print "```" }
      flush()
    }
  '
  # End of CB shout-out
}

# --- SPECIALIZED API ROUTERS ---

# 1. GITHUB ROUTER

# Comments of an issue, a pull request or a gist as [{author, date, body}]
#   $1 = comments API URL (paginated, 30 per page by default: asks for the
#        maximum, 100)
github_comments() {
  curl_wrapper "${CURL_OPTS[@]}" "$1?per_page=100" 2>/dev/null \
    | jq -c '[.[]? | {author: .user.login, date: .created_at, body}]' 2>/dev/null
}

# Unified diff text from GitHub's changed files (a commit's "files", a pull
# request's files): each file carries only its hunks ("patch")
#   $1 = JSON array of files
#   $2 = page size (a full page means more files exist)
github_files_diff() {
  jq -r --argjson max "$2" '(map(
      (.previous_filename // .filename) as $old
      | "diff --git a/\($old) b/\(.filename)\n"
      + "--- \(if .status == "added" then "/dev/null" else "a/" + $old end)\n"
      + "+++ \(if .status == "removed" then "/dev/null" else "b/" + .filename end)\n"
      + (if .patch then (.patch | rtrimstr("\n"))
         elif .changes == 0 then "(no content change)"
         else "(no diff shown: binary or too large)" end)
    ) | join("\n")) + (if length >= $max then "\n(first \($max) files only)" else "" end)' <<< "$1" 2>/dev/null
}

handle_github() {
  local url="$1"

  url=$(clean_url "$url")

  if [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/blob/([^/]+)/(.+)$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local branch="${BASH_REMATCH[4]}"
    local file_path="${BASH_REMATCH[5]}"

    local raw_url="https://raw.githubusercontent.com/$owner/$repo/$branch/$file_path"
    local raw_content

    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$raw_url"); then
      render_raw_file "$file_path" "" "> **Repository:** [$owner/$repo]($url) | **Branch:** \`$branch\`" "$raw_content"
    else
      api_fallback "Could not retrieve raw file from $raw_url"
    fi

  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/tree/([^/]+)(/(.+))?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local branch="${BASH_REMATCH[4]}"
    local dir_path="${BASH_REMATCH[6]}"

    local api_url="https://api.github.com/repos/$owner/$repo/contents/$dir_path?ref=$branch"
    local json_data

    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_dir_table "Directory: \`/$dir_path\`" "> **Repository:** [$owner/$repo]($url) | **Ref:** \`$branch\`" "$json_data" "size" ""
    else
      api_fallback "Could not retrieve directory listing from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"

    local meta_url="https://api.github.com/repos/$owner/$repo"
    local readme_url="https://api.github.com/repos/$owner/$repo/readme"

    local meta_json
    if ! meta_json=$(curl_wrapper "${CURL_OPTS[@]}" "$meta_url"); then
      api_fallback "Could not retrieve repository metadata from $meta_url"
    fi

    local name desc stars forks issues lang license def_branch
    name=$(jq -rc '.name' <<< "$meta_json")
    desc=$(jq -rc '.description' <<< "$meta_json")
    stars=$(jq -rc '.stargazers_count' <<< "$meta_json")
    forks=$(jq -rc '.forks_count' <<< "$meta_json")
    issues=$(jq -rc '.open_issues_count' <<< "$meta_json")
    lang=$(jq -rc '.language' <<< "$meta_json")
    license=$(jq -rc '.license.name // "None"' <<< "$meta_json")
    def_branch=$(jq -rc '.default_branch' <<< "$meta_json")

    local readme_content
    readme_content=$(curl_wrapper "${CURL_OPTS[@]}" -H "Accept: application/vnd.github.raw" "$readme_url" 2>/dev/null)

    echo "# 📦 $owner / $name"
    echo "> **Description:** $desc"
    echo ""
    echo "### 📊 Repository Statistics"
    echo "- ⭐ **Stars:** $stars | 🍴 **Forks:** $forks | 🐛 **Issues:** $issues"
    echo "- 💻 **Language:** $lang | 📄 **License:** $license | 🌿 **Default Branch:** $def_branch"
    echo ""
    echo "---"
    echo ""
    if [[ -n $readme_content ]]; then
      echo "### 📖 README.md"
      echo ""
      echo "$readme_content"
    else
      echo "*No README found or error fetching README.*"
    fi

  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/(issues|pull)/([0-9]+)/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local type="${BASH_REMATCH[4]}"
    local number="${BASH_REMATCH[5]}"

    local api_url="https://api.github.com/repos/$owner/$repo/issues/$number"
    local json_data

    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_issue_card "$json_data" "GitHub" "🐛" "$(to_upper "$type")" "$number" "$owner" "$repo" ".user.login" "https://github.com/$owner/$repo"

      local comments
      comments=$(jq -rc '.comments' <<< "$json_data")
      if [[ $comments -gt 0 ]]; then
        # Paginated, 30 per page by default: one page of the maximum, 100
        render_comments "$(github_comments "https://api.github.com/repos/$owner/$repo/issues/$number/comments")" "$comments"
      fi
    else
      api_fallback "Could not retrieve issue/PR from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/(issues|pulls)/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local type="${BASH_REMATCH[4]}"

    local endpoint="issues"
    [[ $type == "pulls" ]] && endpoint="pulls"

    local api_url="https://api.github.com/repos/$owner/$repo/$endpoint?state=open"
    local json_data

    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local list_title="Open Issues"
      [[ $type == "pulls" ]] && list_title="Open Pull Requests"
      render_list_table "GitHub $list_title: $owner/$repo" "> **Repository:** [github.com/$owner/$repo](https://github.com/$owner/$repo)" "$json_data" "comments" ".number" ".user.login" ".html_url"
    else
      api_fallback "Could not retrieve $type list from API ($api_url)"
    fi

  # The "Files changed" tab ("/changes" redirects to it)
  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/pull/([0-9]+)/(files|changes) ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local number="${BASH_REMATCH[4]}"

    # Paginated, 30 files per page by default: one page of the maximum, 100
    local api_url="https://api.github.com/repos/$owner/$repo/pulls/$number/files?per_page=100"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local pr_url="https://github.com/$owner/$repo/pull/$number"
      render_diff "GitHub Pull Request #$number: Files Changed" \
        "> **Repository:** [github.com/$owner/$repo](https://github.com/$owner/$repo) | **Pull Request:** [$pr_url]($pr_url)" \
        "$(github_files_diff "$json_data" 100)"
    else
      api_fallback "Could not retrieve GitHub pull request files from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/releases/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"

    local api_url="https://api.github.com/repos/$owner/$repo/releases?per_page=20"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_release_table "GitHub Releases: $owner/$repo" "> **Repository:** [github.com/$owner/$repo](https://github.com/$owner/$repo)" \
        "$(jq -c '[.[] | {tag: .tag_name, name: (if (.name // "") == "" then .tag_name else .name end), date: .published_at, url: .html_url}]' <<< "$json_data")"
    else
      api_fallback "Could not retrieve GitHub releases from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/releases/(tag/([^/?#]+)|latest)/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local tag="${BASH_REMATCH[5]}"

    local api_url="https://api.github.com/repos/$owner/$repo/releases/latest"
    [[ -n $tag ]] && api_url="https://api.github.com/repos/$owner/$repo/releases/tags/$tag"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_release "$(jq -c '{
        tag: .tag_name, name: (if (.name // "") == "" then .tag_name else .name end), date: .published_at,
        author: (.author.login // ""), url: .html_url, body: (.body // ""),
        assets: ([.assets[]? | {name, url: .browser_download_url}]
          + [{name: "Source code (zip)", url: .zipball_url}, {name: "Source code (tar.gz)", url: .tarball_url}])
      }' <<< "$json_data")" "GitHub" "[$owner/$repo](https://github.com/$owner/$repo)"
    else
      api_fallback "Could not retrieve GitHub release from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/]+)/([^/]+)/commit/([0-9a-fA-F]{7,40}) ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local sha="${BASH_REMATCH[4]}"

    # One call: the commit with the patch of each file (300 files per page)
    local api_url="https://api.github.com/repos/$owner/$repo/commits/$sha"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_commit "$(jq -c '{sha, message: .commit.message, author: .commit.author.name, date: .commit.author.date, url: .html_url}' <<< "$json_data")" \
        "GitHub" "[$owner/$repo](https://github.com/$owner/$repo)" \
        "$(github_files_diff "$(jq -c '.files // []' <<< "$json_data")" 300)"
    else
      api_fallback "Could not retrieve GitHub commit from API ($api_url)"
    fi

  # A single path segment: a user or an organization (the users API serves both)
  elif [[ $url =~ ^https?://(www\.)?github\.com/([^/?#]+)$ ]]; then
    local name="${BASH_REMATCH[2]}"

    local api_url="https://api.github.com/users/$name"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local login display_name web_url bio blog icon="👤" repos_json
      login=$(jq -rc '.login' <<< "$json_data")
      display_name=$(jq -rc '.name // ""' <<< "$json_data")
      web_url=$(jq -rc '.html_url' <<< "$json_data")
      bio=$(jq -rc '.bio // ""' <<< "$json_data")
      blog=$(jq -rc '.blog // ""' <<< "$json_data")
      [[ $(jq -rc '.type' <<< "$json_data") == "Organization" ]] && icon="👥"
      repos_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url/repos?sort=updated&per_page=20" 2>/dev/null)

      echo "# $icon GitHub $(jq -rc '.type' <<< "$json_data"): ${display_name:-$login} (@$login)"
      echo "> **Profile:** [$web_url]($web_url)${blog:+ | **Website:** $blog} | **Public repos:** $(jq -rc '.public_repos' <<< "$json_data") | **Followers:** $(jq -rc '.followers' <<< "$json_data")"
      if [[ -n $bio ]]; then
        echo ""
        echo "$bio"
      fi
      echo ""
      echo "### 📦 Recently Updated Repositories"
      echo ""
      if [[ $(jq 'length' <<< "$repos_json" 2>/dev/null) -gt 0 ]]; then
        render_project_table "$(jq -c '[.[] | {name: .full_name, desc: .description, stars: .stargazers_count, url: .html_url}]' <<< "$repos_json")"
      else
        echo "*No public repositories.*"
      fi
    else
      api_fallback "Could not retrieve GitHub user from API ($api_url)"
    fi

  else
    handle_generic "$URL"
  fi
}

# 1b. RAW GITHUB ROUTER
handle_raw_github() {
  local url="$1"

  local path="${url#*://*/}"

  local owner="${path%%/*}"
  local temp="${path#*/}"
  local repo="${temp%%/*}"
  local remaining="${temp#*/}"

  local branch file_path
  if [[ $remaining =~ ^(refs/(heads|tags|pull)/[^/]+)/(.*) ]]; then
    branch="${BASH_REMATCH[1]}"
    file_path="${BASH_REMATCH[3]}"
  else
    branch="${remaining%%/*}"
    file_path="${remaining#*/}"
  fi

  local raw_content
  if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$url"); then
    render_raw_file "$file_path" "" "> **Repository:** [$owner/$repo]($url) | **Branch/Reference:** \`$branch\`" "$raw_content"
  else
    api_fallback "Could not retrieve raw file from $url"
  fi
}

# 1c. GITHUB GIST ROUTER
handle_gist() {
  local url="$1"

  url=$(clean_url "$url")

  # A raw file URL ("/raw" alone serves the first file; gist.github.com
  # redirects to gist.githubusercontent.com): the file itself, no API call
  if [[ $url =~ ^https?://gist\.github(usercontent)?\.com/([^/]+)/([^/]+)/raw(/[^?#]*)?$ ]]; then
    local raw_owner="${BASH_REMATCH[2]}" raw_id="${BASH_REMATCH[3]}" raw_file="${BASH_REMATCH[4]##*/}"
    local raw_content
    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$url"); then
      render_raw_file "${raw_file:-$raw_id}" " (Gist Raw)" "> **Gist:** [$raw_owner/$raw_id](https://gist.github.com/$raw_owner/$raw_id)" "$raw_content"
    else
      api_fallback "Could not retrieve raw gist file from $url"
    fi
    return
  fi

  local owner gist_id
  if [[ $url =~ ^https?://(www\.)?gist\.github\.com/([^/]+)/([^/]+) ]]; then
    owner="${BASH_REMATCH[2]}"
    gist_id="${BASH_REMATCH[3]}"
  elif [[ $url =~ ^https?://gist\.githubusercontent\.com/([^/]+)/([^/]+) ]]; then
    owner="${BASH_REMATCH[1]}"
    gist_id="${BASH_REMATCH[2]}"
  else
    handle_generic "$URL"
    return
  fi

  local api_url="https://api.github.com/gists/$gist_id"
  local json_data

  if ! json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
    api_fallback "Could not retrieve gist metadata from $api_url"
  fi

  local g_description g_owner g_created g_updated g_comments
  g_description=$(jq -rc '.description // ""' <<< "$json_data")
  g_owner=$(jq -rc '.owner.login // "anonymous"' <<< "$json_data")
  g_created=$(jq -rc '.created_at // ""' <<< "$json_data")
  g_updated=$(jq -rc '.updated_at // ""' <<< "$json_data")
  g_comments=$(jq -rc '.comments // 0' <<< "$json_data")

  echo "# 📝 GitHub Gist: $gist_id"
  echo "> **Author:** @$g_owner | **Created:** $g_created | **Updated:** $g_updated | **Comments:** $g_comments"
  if [[ -n $g_description ]]; then
    echo "> **Description:** $g_description"
  fi
  echo "> **Source:** [$url]($url)"
  # Above 300 files, the API lists only the first 300 (GitHub docs: Truncation)
  if [[ $(jq -rc '.truncated // false' <<< "$json_data") == true ]]; then
    echo "> **Note:** only the first 300 files of this gist are listed."
  fi
  echo ""
  echo "---"
  echo ""

  local fc=0
  while read -r f_obj; do
    [[ -z $f_obj ]] && continue
    local f_name f_lang f_size f_content f_raw_url ext
    f_name=$(jq -rc '.filename' <<< "$f_obj")
    f_lang=$(jq -rc '.language // ""' <<< "$f_obj")
    f_size=$(jq -rc '.size // 0' <<< "$f_obj")
    f_content=$(jq -rc '.content // ""' <<< "$f_obj")
    f_raw_url=$(jq -rc '.raw_url // ""' <<< "$f_obj")

    # The API gives at most 1 MB of each file ("truncated"): the whole file
    # from its raw URL, else a note that only the start is shown
    local f_note=""
    if [[ $(jq -rc '.truncated // false' <<< "$f_obj") == true ]]; then
      local f_full
      if f_full=$(curl_wrapper "${CURL_OPTS[@]}" "$f_raw_url" 2>/dev/null); then
        f_content="$f_full"
      else
        f_note="> **Note:** truncated by the API (first 1 MB only), the whole file is at the raw link."
      fi
    fi

    fc=$((fc + 1))
    ext="${f_name##*.}"
    [[ $ext == "$f_name" ]] && ext="text"
    echo "## 📄 File $fc: $f_name"
    [[ -n $f_lang ]] && echo "> **Language:** $f_lang | **Size:** $(human_size "$f_size") | **Raw:** [$f_raw_url]($f_raw_url)"
    [[ -n $f_note ]] && echo "$f_note"
    echo ""
    echo "\`\`\`$ext"
    echo "$f_content"
    echo "\`\`\`"
    echo ""
  done < <(jq -rc '.files[]' <<< "$json_data" 2>/dev/null)

  if [[ $g_comments -gt 0 ]]; then
    render_comments "$(github_comments "https://api.github.com/gists/$gist_id/comments")" "$g_comments"
  fi
}

# 2. GITLAB ROUTER

# Comments of an issue or a merge request as [{author, date, body}]
#   $1 = project_path, $2 = "issue" or "mergeRequest", $3 = iid
# The REST notes API answers 401 without an account, GraphQL does not. User
# notes only: system notes record state changes ("set status to New").
gitlab_notes() {
  local query
  query=$(jq -nc --arg p "$1" --arg k "$2" --arg i "$3" '{
    query: ("query($p: ID!, $i: String!) { project(fullPath: $p) { " + $k
      + "(iid: $i) { notes(first: 100) { nodes { body system createdAt author { username } } } } } }"),
    variables: {p: $p, i: $i}
  }')
  curl_wrapper "${CURL_OPTS[@]}" -X POST -H "Content-Type: application/json" --data "$query" "https://gitlab.com/api/graphql" 2>/dev/null \
    | jq -c --arg k "$2" '[.data.project[$k].notes.nodes[]? | select(.system | not) | {author: .author.username, date: .createdAt, body}]' 2>/dev/null
}

# Unified diff text from GitLab's changed files (a commit's diff, a merge
# request's diffs): each file carries only its hunks ("diff")
#   $1 = JSON array of files
#   $2 = page size (a full page means more files exist)
gitlab_files_diff() {
  jq -r --argjson max "$2" '(map(
      "diff --git a/\(.old_path) b/\(.new_path)\n"
      + "--- \(if .new_file then "/dev/null" else "a/" + .old_path end)\n"
      + "+++ \(if .deleted_file then "/dev/null" else "b/" + .new_path end)\n"
      + (if .too_large or .collapsed then "(diff too large to show)" else (.diff | rtrimstr("\n")) end)
    ) | join("\n")) + (if length >= $max then "\n(first \($max) files only)" else "" end)' <<< "$1" 2>/dev/null
}

handle_gitlab() {
  local url="$1"

  url=$(clean_url "$url")

  if [[ $url =~ (.*)/-/raw/([^/]+)/(.*) ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local branch="${BASH_REMATCH[2]}"
    local file_path="${BASH_REMATCH[3]}"

    local project_path="${raw_project_path#*://*/}"
    local owner="${project_path%/*}"
    local repo="${project_path##*/}"

    local raw_content
    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$url"); then
      render_raw_file "$file_path" " (GitLab Raw)" "> **Repository:** [$owner/$repo]($raw_project_path) | **Branch:** \`$branch\`" "$raw_content"
    else
      api_fallback "Could not retrieve raw file from $url"
    fi

  elif [[ $url =~ (.*)/-/blob/([^/]+)/(.*) ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local branch="${BASH_REMATCH[2]}"
    local file_path="${BASH_REMATCH[3]}"

    local project_path="${raw_project_path#*://*/}"
    local owner="${project_path%/*}"
    local repo="${project_path##*/}"

    local raw_url="${raw_project_path}/-/raw/${branch}/${file_path}"
    local raw_content

    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$raw_url"); then
      render_raw_file "$file_path" " (GitLab)" "> **Repository:** [$owner/$repo]($raw_project_path) | **Branch:** \`$branch\`" "$raw_content"
    else
      api_fallback "Could not retrieve raw file from $raw_url"
    fi

  elif [[ $url =~ (.*)/-/tree/([^/]+)(/(.*))? ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local branch="${BASH_REMATCH[2]}"
    local dir_path="${BASH_REMATCH[4]}"

    local project_path="${raw_project_path#*://*/}"
    local owner="${project_path%/*}"
    local repo="${project_path##*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/repository/tree?ref=$branch&path=$dir_path"
    local json_data

    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_dir_table "Directory (GitLab): \`/$dir_path\`" "> **Repository:** [$owner/$repo]($raw_project_path) | **Ref:** \`$branch\`" "$json_data" "link" "" "$raw_project_path" "$branch"
    else
      api_fallback "Could not retrieve directory listing from GitLab API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/issues/([0-9]+)/? ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local issue_iid="${BASH_REMATCH[2]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/issues/$issue_iid"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_issue_card "$json_data" "GitLab" "🦊" "Issue" "$issue_iid" "${project_path%/*}" "${project_path##*/}" ".author.username" "$raw_project_path"
      render_comments "$(gitlab_notes "$project_path" "issue" "$issue_iid")"
    else
      api_fallback "Could not retrieve GitLab issue from API ($api_url)"
    fi

  # Before the merge request card, which also matches this URL
  elif [[ $url =~ (.*)/-/merge_requests/([0-9]+)/diffs ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local mr_iid="${BASH_REMATCH[2]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    # Paginated, 20 files per page by default: one page of 100
    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/merge_requests/$mr_iid/diffs?per_page=100"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local mr_url="${raw_project_path}/-/merge_requests/$mr_iid"
      render_diff "GitLab Merge Request #$mr_iid: Changes" \
        "> **Project:** [$project_path]($raw_project_path) | **Merge Request:** [$mr_url]($mr_url)" \
        "$(gitlab_files_diff "$json_data" 100)"
    else
      api_fallback "Could not retrieve GitLab merge request changes from API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/merge_requests/([0-9]+)/? ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local mr_iid="${BASH_REMATCH[2]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/merge_requests/$mr_iid"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local title state author body created_at web_url source_branch target_branch
      title=$(jq -rc '.title' <<< "$json_data")
      state=$(jq -rc '.state' <<< "$json_data")
      author=$(jq -rc '.author.username' <<< "$json_data")
      created_at=$(jq -rc '.created_at' <<< "$json_data")
      web_url=$(jq -rc '.web_url' <<< "$json_data")
      body=$(jq -rc '.description // ""' <<< "$json_data")
      source_branch=$(jq -rc '.source_branch' <<< "$json_data")
      target_branch=$(jq -rc '.target_branch' <<< "$json_data")

      echo "# 🦊 GitLab Merge Request #$mr_iid: $title"
      echo "> **Project:** [$project_path]($raw_project_path) | **Author:** @$author | **State:** \`$state\`"
      echo "> **Branches:** \`$source_branch\` ➔ \`$target_branch\`"
      echo "> **Created at:** $created_at | **Web URL:** [$web_url]($web_url)"
      echo ""
      echo "---"
      echo ""
      if [[ -n $body && $body != "null" ]]; then
        echo "$body"
      else
        echo "*No description provided.*"
      fi
      render_comments "$(gitlab_notes "$project_path" "mergeRequest" "$mr_iid")"
    else
      api_fallback "Could not retrieve GitLab merge request from API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/issues/?$ ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/issues?state=opened"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_list_table "GitLab Open Issues: $project_path" "> **Project:** [$project_path]($raw_project_path)" "$json_data" "simple" ".iid" ".author.username" ".web_url"
    else
      api_fallback "Could not retrieve GitLab issues list from API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/merge_requests/?$ ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/merge_requests?state=opened"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_list_table "GitLab Open Merge Requests: $project_path" "> **Project:** [$project_path]($raw_project_path)" "$json_data" "branches" ".iid" ".author.username" ".web_url"
    else
      api_fallback "Could not retrieve GitLab MRs list from API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/releases/?$ ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/releases?per_page=20"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_release_table "GitLab Releases: $project_path" "> **Project:** [$project_path]($raw_project_path)" \
        "$(jq -c '[.[] | {tag: .tag_name, name: (.name // .tag_name), date: .released_at, url: ._links.self}]' <<< "$json_data")"
    else
      api_fallback "Could not retrieve GitLab releases from API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/releases/([^/?#]+)$ ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local tag="${BASH_REMATCH[2]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/releases/$tag"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_release "$(jq -c '{
        tag: .tag_name, name: (.name // .tag_name), date: .released_at, author: (.author.username // ""),
        url: (._links.self // ""), body: (.description // ""),
        assets: ([.assets.links[]? | {name, url}] + [.assets.sources[]? | {name: ("Source code (" + .format + ")"), url}])
      }' <<< "$json_data")" "GitLab" "[$project_path]($raw_project_path)"
    else
      api_fallback "Could not retrieve GitLab release from API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/commit/([0-9a-fA-F]{7,40}) ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local sha="${BASH_REMATCH[2]}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/repository/commits/$sha"
    local json_data diff_json
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      # The diff comes paginated (20 files by default): one page of 100
      diff_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url/diff?per_page=100" 2>/dev/null)
      render_commit "$(jq -c '{sha: .id, message, author: .author_name, date: .authored_date, url: .web_url}' <<< "$json_data")" \
        "GitLab" "[$project_path]($raw_project_path)" \
        "$(gitlab_files_diff "$diff_json" 100)"
    else
      api_fallback "Could not retrieve GitLab commit from API ($api_url)"
    fi

  elif [[ $url =~ (.*)/-/wikis(/([^?#]+))? ]]; then
    local raw_project_path="${BASH_REMATCH[1]}"
    local slug="${BASH_REMATCH[3]:-home}"
    local project_path="${raw_project_path#*://*/}"
    local encoded_project="${project_path////%2F}"

    # A nested page keeps its "/" in the web URL; the API wants it as %2F
    local api_url="https://gitlab.com/api/v4/projects/$encoded_project/wikis/${slug////%2F}"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local title format content web_url="${raw_project_path}/-/wikis/$slug"
      title=$(jq -rc '.title' <<< "$json_data")
      format=$(jq -rc '.format' <<< "$json_data")
      content=$(jq -rc '.content // ""' <<< "$json_data")

      echo "# 📖 GitLab Wiki: $title"
      echo "> **Project:** [$project_path]($raw_project_path) | **Format:** \`$format\` | **Web URL:** [$web_url]($web_url)"
      echo ""
      echo "---"
      echo ""
      if [[ $content == *[![:space:]]* ]]; then
        echo "$content"
      else
        echo "*The page is empty.*"
      fi
    else
      api_fallback "Could not retrieve GitLab wiki page from API ($api_url)"
    fi

  # A single path segment: a user, else a group
  elif [[ $url =~ ^https?://(www\.)?gitlab\.com/([^/?#]+)$ ]]; then
    local name="${BASH_REMATCH[2]}"
    local api="https://gitlab.com/api/v4"
    local user_json group_json projects_json uid
    user_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api/users?username=$name" 2>/dev/null)
    uid=$(jq -r '.[0].id // empty' <<< "$user_json" 2>/dev/null)

    if [[ -n $uid ]]; then
      local web_url ; web_url=$(jq -rc '.[0].web_url' <<< "$user_json")
      projects_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api/users/$uid/projects?per_page=20&order_by=last_activity_at" 2>/dev/null)
      echo "# 👤 GitLab User: $(jq -rc '.[0].name' <<< "$user_json") (@$name)"
      echo "> **Profile:** [$web_url]($web_url)"
    elif group_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api/groups/$name?with_projects=false" 2>/dev/null); then
      local web_url desc
      web_url=$(jq -rc '.web_url' <<< "$group_json")
      desc=$(jq -rc '.description // ""' <<< "$group_json")
      projects_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api/groups/$name/projects?per_page=20&order_by=last_activity_at" 2>/dev/null)
      echo "# 👥 GitLab Group: $(jq -rc '.name' <<< "$group_json") ($name)"
      [[ -n $desc ]] && echo "> **Description:** $desc"
      echo "> **Web URL:** [$web_url]($web_url)"
    else
      api_fallback "No GitLab user or group named $name"
    fi

    echo ""
    echo "### 📦 Recent Projects"
    echo ""
    if [[ $(jq 'length' <<< "$projects_json" 2>/dev/null) -gt 0 ]]; then
      render_project_table "$(jq -c '[.[] | {name: .path_with_namespace, desc: .description, stars: .star_count, url: .web_url}]' <<< "$projects_json")"
    else
      echo "*No public projects.*"
    fi

  # Any other project route ("/-/" separates the project from it): no API call
  # spent on a project path that cannot exist
  elif [[ $url == */-/* ]]; then
    handle_generic "$URL"

  else
    local project_path="${url#*://*/}"
    local owner="${project_path%/*}"
    local repo="${project_path##*/}"
    local encoded_project="${project_path////%2F}"

    local api_url="https://gitlab.com/api/v4/projects/$encoded_project"

    local meta_json
    if ! meta_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      api_fallback "Could not retrieve GitLab project metadata from $api_url"
    fi

    local name desc stars forks def_branch web_url readme_url_web
    name=$(jq -rc '.name' <<< "$meta_json")
    desc=$(jq -rc '.description' <<< "$meta_json")
    stars=$(jq -rc '.star_count' <<< "$meta_json")
    forks=$(jq -rc '.forks_count' <<< "$meta_json")
    def_branch=$(jq -rc '.default_branch' <<< "$meta_json")
    web_url=$(jq -rc '.web_url' <<< "$meta_json")
    readme_url_web=$(jq -rc '.readme_url // empty' <<< "$meta_json")

    echo "# 🦊 $owner / $name (GitLab)"
    echo "> **Description:** $desc"
    echo ""
    echo "### 📊 Project Statistics"
    echo "- ⭐ **Stars:** $stars | 🍴 **Forks:** $forks"
    echo "- 🌿 **Default Branch:** $def_branch | 🌐 **Web:** [$web_url]($web_url)"
    echo ""
    echo "---"
    echo ""

    if [[ -n $readme_url_web ]]; then
      local readme_raw_url="${readme_url_web//\/-\/blob\//\/-\/raw\/}"
      local readme_content
      readme_content=$(curl_wrapper "${CURL_OPTS[@]}" "$readme_raw_url" 2>/dev/null)
      if [[ -n $readme_content ]]; then
        echo "### 📖 README"
        echo ""
        echo "$readme_content"
      else
        echo "*No README content could be retrieved.*"
      fi
    else
      echo "*No README found on GitLab project.*"
    fi
  fi
}

# 4. CODEBERG ROUTER (Forgejo/Gitea compatible)

# Comments of an issue or a pull request (both use the issues path) as
# [{author, date, body}]
#   $1 = owner, $2 = repo, $3 = number
codeberg_comments() {
  curl_wrapper "${CURL_OPTS[@]}" "https://codeberg.org/api/v1/repos/$1/$2/issues/$3/comments" 2>/dev/null \
    | jq -c '[.[]? | {author: .user.login, date: .created_at, body}]' 2>/dev/null
}

handle_codeberg() {
  local url="$1"

  url=$(clean_url "$url")

  if [[ $url =~ ^https?://(www.)?codeberg.org/([^/]+)/([^/]+)/raw/(branch|commit|tag)/([^/]+)/(.+)$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local ref_type="${BASH_REMATCH[4]}"
    local ref="${BASH_REMATCH[5]}"
    local file_path="${BASH_REMATCH[6]}"

    local raw_content
    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$url"); then
      render_raw_file "$file_path" " (Codeberg Raw)" "> **Repository:** [$owner/$repo]($url) | **Ref:** \`$ref\`" "$raw_content"
    else
      api_fallback "Could not retrieve raw file from $url"
    fi

  elif [[ $url =~ ^https?://(www.)?codeberg.org/([^/]+)/([^/]+)/src/(branch|commit|tag)/([^/]+)/(.+)$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local ref_type="${BASH_REMATCH[4]}"
    local ref="${BASH_REMATCH[5]}"
    local file_path="${BASH_REMATCH[6]}"

    local raw_url="https://codeberg.org/$owner/$repo/raw/$ref_type/$ref/$file_path"
    local raw_content

    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$raw_url"); then
      render_raw_file "$file_path" " (Codeberg)" "> **Repository:** [$owner/$repo](${url%%/src/*}) | **Ref:** \`$ref\`" "$raw_content"
    else
      local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/contents/$file_path?ref=$ref"
      local json_data
      if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url" 2>/dev/null); then
        if jq -e 'type == "array"' <<< "$json_data" >/dev/null 2>&1; then
          render_dir_table "Directory (Codeberg): \`/$file_path\`" "> **Repository:** [$owner/$repo](${url%%/src/*}) | **Ref:** \`$ref\`" "$json_data" "size" "$url"
        else
          api_fallback "Could not retrieve raw file or directory listing from Codeberg."
        fi
      else
        api_fallback "Could not retrieve raw file from $raw_url"
      fi
    fi

  elif [[ $url =~ ^https?://(www.)?codeberg.org/([^/]+)/([^/]+)/src/([^/]+)/(.+)$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local ref="${BASH_REMATCH[4]}"
    local file_path="${BASH_REMATCH[5]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/contents/$file_path?ref=$ref"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url" 2>/dev/null); then
      if jq -e 'type == "array"' <<< "$json_data" >/dev/null 2>&1; then
        render_dir_table "Directory (Codeberg): \`/$file_path\`" "> **Repository:** [$owner/$repo](${url%%/src/*}) | **Ref:** \`$ref\`" "$json_data" "size" "$url"
      else
        local raw_url="https://codeberg.org/$owner/$repo/raw/branch/$ref/$file_path"
        local raw_content
        if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$raw_url"); then
          render_raw_file "$file_path" " (Codeberg)" "> **Repository:** [$owner/$repo](${url%%/src/*}) | **Ref:** \`$ref\`" "$raw_content"
        else
          api_fallback "Could not retrieve raw file from $raw_url"
        fi
      fi
    else
      api_fallback "Could not retrieve info for $file_path"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/issues/([0-9]+)/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local number="${BASH_REMATCH[4]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/issues/$number"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_issue_card "$json_data" "Codeberg" "🏔️" "Issue" "$number" "$owner" "$repo" ".user.username" "https://codeberg.org/$owner/$repo"
      render_comments "$(codeberg_comments "$owner" "$repo" "$number")"
    else
      api_fallback "Could not retrieve Codeberg issue from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/pulls/([0-9]+)/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local number="${BASH_REMATCH[4]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/pulls/$number"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_issue_card "$json_data" "Codeberg" "🏔️" "Pull Request" "$number" "$owner" "$repo" ".user.username" "https://codeberg.org/$owner/$repo"
      render_comments "$(codeberg_comments "$owner" "$repo" "$number")"
    else
      api_fallback "Could not retrieve Codeberg pull request from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/issues/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/issues?state=open&type=issues"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_list_table "Codeberg Open Issues: $owner/$repo" "> **Repository:** [codeberg.org/$owner/$repo](https://codeberg.org/$owner/$repo)" "$json_data" "comments" ".number" ".user.username" ".html_url"
    else
      api_fallback "Could not retrieve Codeberg issues list from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/pulls/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/pulls?state=open"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_list_table "Codeberg Open Pull Requests: $owner/$repo" "> **Repository:** [codeberg.org/$owner/$repo](https://codeberg.org/$owner/$repo)" "$json_data" "simple" ".number" ".user.username" ".html_url"
    else
      api_fallback "Could not retrieve Codeberg pulls list from API ($api_url)"
    fi

  # The "Files changed" tab
  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/pulls/([0-9]+)/files ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local number="${BASH_REMATCH[4]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/pulls/$number.diff"
    local diff_text
    if diff_text=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local pr_url="https://codeberg.org/$owner/$repo/pulls/$number"
      render_diff "Codeberg Pull Request #$number: Files Changed" \
        "> **Repository:** [codeberg.org/$owner/$repo](https://codeberg.org/$owner/$repo) | **Pull Request:** [$pr_url]($pr_url)" \
        "${diff_text%$'\n'}"
    else
      api_fallback "Could not retrieve Codeberg pull request diff from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/releases/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/releases?limit=20"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_release_table "Codeberg Releases: $owner/$repo" "> **Repository:** [codeberg.org/$owner/$repo](https://codeberg.org/$owner/$repo)" \
        "$(jq -c '[.[] | {tag: .tag_name, name: (if (.name // "") == "" then .tag_name else .name end), date: .published_at, url: .html_url}]' <<< "$json_data")"
    else
      api_fallback "Could not retrieve Codeberg releases from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/releases/(tag/([^/?#]+)|latest)/?$ ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local tag="${BASH_REMATCH[5]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/releases/latest"
    [[ -n $tag ]] && api_url="https://codeberg.org/api/v1/repos/$owner/$repo/releases/tags/$tag"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      render_release "$(jq -c '{
        tag: .tag_name, name: (if (.name // "") == "" then .tag_name else .name end), date: .published_at,
        author: (.author.login // ""), url: .html_url, body: (.body // ""),
        assets: ([.assets[]? | {name, url: .browser_download_url}]
          + (if .hide_archive_links then [] else
              [{name: "Source code (zip)", url: .zipball_url}, {name: "Source code (tar.gz)", url: .tarball_url}] end))
      }' <<< "$json_data")" "Codeberg" "[$owner/$repo](https://codeberg.org/$owner/$repo)"
    else
      api_fallback "Could not retrieve Codeberg release from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/commit/([0-9a-fA-F]{7,40}) ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local sha="${BASH_REMATCH[4]}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/git/commits/$sha"
    local json_data diff_text
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url?stat=false&files=false"); then
      diff_text=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url.diff" 2>/dev/null)
      render_commit "$(jq -c '{sha, message: .commit.message, author: .commit.author.name, date: .commit.author.date, url: .html_url}' <<< "$json_data")" \
        "Codeberg" "[$owner/$repo](https://codeberg.org/$owner/$repo)" "${diff_text%$'\n'}"
    else
      api_fallback "Could not retrieve Codeberg commit from API ($api_url)"
    fi

  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/]+)/([^/]+)/wiki(/([^?#]+))? ]]; then
    local owner="${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"
    local page="${BASH_REMATCH[5]:-Home}"

    local api_url="https://codeberg.org/api/v1/repos/$owner/$repo/wiki/page/$page"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local title web_url content
      title=$(jq -rc '.title' <<< "$json_data")
      web_url=$(jq -rc '.html_url' <<< "$json_data")
      content=$(jq -rc '.content_base64 // "" | @base64d' <<< "$json_data")

      echo "# 📖 Codeberg Wiki: $title"
      echo "> **Repository:** [$owner/$repo](https://codeberg.org/$owner/$repo) | **Web URL:** [$web_url]($web_url)"
      echo ""
      echo "---"
      echo ""
      if [[ $content == *[![:space:]]* ]]; then
        echo "$content"
      else
        echo "*The page is empty.*"
      fi
    else
      api_fallback "Could not retrieve Codeberg wiki page from API ($api_url)"
    fi

  # A single path segment: a user or an organization (the users API serves both)
  elif [[ $url =~ ^https?://(www\.)?codeberg\.org/([^/?#]+)$ ]]; then
    local name="${BASH_REMATCH[2]}"

    local api_url="https://codeberg.org/api/v1/users/$name"
    local json_data
    if json_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
      local full_name web_url desc website repos_json
      full_name=$(jq -rc '.full_name // ""' <<< "$json_data")
      web_url=$(jq -rc '.html_url' <<< "$json_data")
      desc=$(jq -rc '.description // ""' <<< "$json_data")
      website=$(jq -rc '.website // ""' <<< "$json_data")
      repos_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url/repos?limit=20" 2>/dev/null)

      echo "# 👤 Codeberg: ${full_name:-$name} (@$name)"
      echo "> **Profile:** [$web_url]($web_url)${website:+ | **Website:** $website}"
      if [[ -n $desc ]]; then
        echo ""
        echo "$desc"
      fi
      echo ""
      echo "### 📦 Repositories"
      echo ""
      if [[ $(jq 'length' <<< "$repos_json" 2>/dev/null) -gt 0 ]]; then
        render_project_table "$(jq -c '[.[] | {name: .full_name, desc: .description, stars: .stars_count, url: .html_url}]' <<< "$repos_json")"
      else
        echo "*No public repositories.*"
      fi
    else
      api_fallback "Could not retrieve Codeberg user from API ($api_url)"
    fi

  else
    if [[ $url =~ ^https?://(www.)?codeberg.org/([^/]+)/([^/]+)/?$ ]]; then
      local owner="${BASH_REMATCH[2]}"
      local repo="${BASH_REMATCH[3]}"

      local api_url="https://codeberg.org/api/v1/repos/$owner/$repo"
      local meta_json
      if ! meta_json=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
        api_fallback "Could not retrieve repository metadata from $api_url"
      fi

      local name desc stars forks issues lang license def_branch web_url
      name=$(jq -rc '.name' <<< "$meta_json")
      desc=$(jq -rc '.description' <<< "$meta_json")
      stars=$(jq -rc '.stars_count' <<< "$meta_json")
      forks=$(jq -rc '.forks_count' <<< "$meta_json")
      issues=$(jq -rc '.open_issues_count' <<< "$meta_json")
      lang=$(jq -rc '.language' <<< "$meta_json")
      license=$(jq -rc '.license // "None"' <<< "$meta_json")
      def_branch=$(jq -rc '.default_branch' <<< "$meta_json")
      web_url=$(jq -rc '.html_url' <<< "$meta_json")

      echo "# 🏔️ Codeberg: $owner / $name"
      echo "> **Description:** $desc"
      echo ""
      echo "### 📊 Repository Statistics"
      echo "- ⭐ **Stars:** $stars | 🍴 **Forks:** $forks | 🐛 **Issues:** $issues"
      echo "- 💻 **Language:** $lang | 📄 **License:** $license | 🌿 **Default Branch:** $def_branch"
      echo "- 🌐 **Web:** [$web_url]($web_url)"
      echo ""
      echo "---"
      echo ""

      local readme_url="https://codeberg.org/$owner/$repo/raw/branch/$def_branch/README.md"
      local readme_content
      if readme_content=$(curl_wrapper "${CURL_OPTS[@]}" "$readme_url" 2>/dev/null); then
        echo "### 📖 README.md"
        echo ""
        echo "$readme_content"
      else
        readme_url="https://codeberg.org/$owner/$repo/raw/branch/$def_branch/readme.md"
        if readme_content=$(curl_wrapper "${CURL_OPTS[@]}" "$readme_url" 2>/dev/null); then
          echo "### 📖 readme.md"
          echo ""
          echo "$readme_content"
        else
          echo "*No README found or error fetching README.*"
        fi
      fi
    else
      handle_generic "$URL"
    fi
  fi
}

# 5. SOURCEHUT ROUTER
handle_sourcehut() {
  local url="$1"

  # SourceHut gets a curl User-Agent: placed after the shared options, this -A
  # replaces the one curl_wrapper or curl-impersonate sets (the last -A wins).
  # Added to the shared options for the whole call, so the fallbacks get it too.
  CURL_OPTS+=("-A" "curl/7.81.0")

  url=$(clean_url "$url")

  if [[ $url =~ ^https?://(www.)?sr.ht/~([^/]+)/([^/]+)/?$ ]]; then
    local owner="~${BASH_REMATCH[2]}"
    local repo="${BASH_REMATCH[3]}"

    local hub_url="https://sr.ht/$owner/$repo/"
    local html_data
    if html_data=$(curl_wrapper "${CURL_OPTS[@]}" "$hub_url") && [[ -n $html_data ]]; then
      render_sourcehut_hub "$html_data" "SourceHut Project" "$hub_url"
      return 0
    else
      api_fallback "Could not retrieve SourceHut Hub project from $hub_url"
    fi

  elif [[ $url =~ ^https?://git.sr.ht/~([^/]+)/([^/]+)/blob/([^/]+)/(.+)$ ]]; then
    local owner="~${BASH_REMATCH[1]}"
    local repo="${BASH_REMATCH[2]}"
    local branch="${BASH_REMATCH[3]}"
    local file_path="${BASH_REMATCH[4]}"

    local raw_content
    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$url" 2>/dev/null); then
      render_raw_file "$file_path" " (SourceHut)" "> **Repository:** [$owner/$repo](${url%%/blob/*}) | **Branch:** \`$branch\`" "$raw_content"
    else
      local hub_url="https://sr.ht/$owner/$repo/"
      local html_data
      if html_data=$(curl_wrapper "${CURL_OPTS[@]}" "$hub_url" 2>/dev/null) && [[ -n $html_data ]]; then
        render_sourcehut_hub "$html_data" "SourceHut Project (Fallback from blob 404)" "$hub_url"
        return 0
      else
        api_fallback "Could not retrieve raw file from $url or Hub fallback from $hub_url"
      fi
    fi

  elif [[ $url =~ ^https?://git.sr.ht/~([^/]+)/([^/]+)/tree/([^/]+)/item/(.+)$ ]]; then
    local owner="~${BASH_REMATCH[1]}"
    local repo="${BASH_REMATCH[2]}"
    local branch="${BASH_REMATCH[3]}"
    local file_path="${BASH_REMATCH[4]}"

    local raw_url="https://git.sr.ht/$owner/$repo/blob/$branch/$file_path"
    local raw_content
    if raw_content=$(curl_wrapper "${CURL_OPTS[@]}" "$raw_url" 2>/dev/null); then
      render_raw_file "$file_path" " (SourceHut)" "> **Repository:** [$owner/$repo](${url%%/tree/*}) | **Branch:** \`$branch\`" "$raw_content"
    else
      api_fallback "Could not retrieve raw file from $raw_url"
    fi

  elif [[ $url =~ ^https?://git.sr.ht/~([^/]+)/([^/]+)/?$ ]]; then
    local owner="~${BASH_REMATCH[1]}"
    local repo="${BASH_REMATCH[2]}"

    local html_data
    if html_data=$(curl_wrapper "${CURL_OPTS[@]}" "$url" 2>/dev/null); then
      local title def_branch clone_url
      title=$(squeeze "$(htmlq "title" --text <<< "$html_data")")
      def_branch=$(htmlq 'meta[name="vcs:default-branch"]' --attribute content <<< "$html_data" 2>/dev/null | head -n 1)
      [[ -z $def_branch ]] && def_branch="master"

      clone_url=$(htmlq 'meta[name="vcs:clone"]' --attribute content <<< "$html_data" 2>/dev/null | head -n 1)

      echo "# 🌌 SourceHut: $title"
      if [[ -n $clone_url ]]; then
        echo "> **Clone:** \`git clone $clone_url\`"
      fi
      echo "> **Default Branch:** \`$def_branch\`"
      echo "---"
      echo ""

      local readme_url="https://git.sr.ht/$owner/$repo/blob/$def_branch/README.md"
      local readme_content
      if readme_content=$(curl_wrapper "${CURL_OPTS[@]}" "$readme_url" 2>/dev/null); then
        echo "### 📖 README.md"
        echo ""
        echo "$readme_content"
      else
        readme_url="https://git.sr.ht/$owner/$repo/blob/$def_branch/readme.md"
        if readme_content=$(curl_wrapper "${CURL_OPTS[@]}" "$readme_url" 2>/dev/null); then
          echo "### 📖 readme.md"
          echo ""
          echo "$readme_content"
        else
          local main_text
          main_text=$(htmlq "p, h1, h2, h3, h4, pre" --text <<< "$html_data" 2>/dev/null)
          if [[ -n $main_text ]]; then
            echo "$main_text"
          else
            echo "*No README found and page could not be parsed.*"
          fi
        fi
      fi
    else
      local hub_url="https://sr.ht/$owner/$repo/"
      if html_data=$(curl_wrapper "${CURL_OPTS[@]}" "$hub_url" 2>/dev/null) && [[ -n $html_data ]]; then
        render_sourcehut_hub "$html_data" "SourceHut Project (Fallback from Git 404)" "$hub_url"
        return 0
      else
        api_fallback "Could not retrieve repository home from $url or Hub fallback from $hub_url"
      fi
    fi
  else
    handle_generic "$URL"
  fi
}

# 6. WIKIPEDIA ROUTER
# The whole article from the REST API (/w/rest.php/v1/page/{title}/html):
# headings, lists, tables and code blocks survive the Markdown conversion, which
# the plain-text extracts (TextExtracts, no longer actively maintained) flattened.
handle_wikipedia() {
  local url="$1"

  # Plain curl: through Tor, Wikimedia answers 429 to curl-impersonate (its
  # Chrome TLS fingerprint) whatever the User-Agent, and 200 to plain curl
  # (seen on two exits). Set for the whole call, so the fallbacks get it too.
  BIN_CURL_IMP=""

  # The article is converted from HTML: without htmlq, the generic page reader
  if [[ -z $BIN_HTMLQ ]]; then
    handle_generic "$URL"
    return
  fi

  local lang title
  if [[ $url =~ ^https?://([a-z0-9-]+)(\.m)?\.wikipedia\.org/wiki/([^?#]+) ]]; then
    lang="${BASH_REMATCH[1]}"
    title="${BASH_REMATCH[3]}"
  elif [[ $url =~ ^https?://([a-z0-9-]+)(\.m)?\.wikipedia\.org/w/index\.php\?(.*&)?title=([^&#]+) ]]; then
    lang="${BASH_REMATCH[1]}"
    # A query value: "+" stands for a space
    title="${BASH_REMATCH[4]//+/_}"
  else
    handle_generic "$URL"
    return
  fi

  # The URL holds the title percent-encoded or raw: decode it (only when every
  # "%" starts a %XX code, so "100%_(album)" stays as is), then encode it whole.
  # A "/" must become %2F: "AC/DC" otherwise names a subpage (404).
  if [[ ! $title =~ %([^0-9A-Fa-f]|[0-9A-Fa-f][^0-9A-Fa-f]|[0-9A-Fa-f]?$) ]]; then
    title="${title//\\/\\\\}"
    printf -v title '%b' "${title//%/\\x}"
  fi
  local api_url
  api_url="https://${lang}.wikipedia.org/w/rest.php/v1/page/$(jq -rn --arg t "$title" '$t | @uri')/html"

  local html_data
  if html_data=$(curl_wrapper "${CURL_OPTS[@]}" "$api_url"); then
    local page_title content
    page_title=$(squeeze "$(htmlq "title" --text <<< "$html_data")")
    # Citation markers, the reference list and the navigation boxes only add size
    content=$(htmlq "body" --remove-nodes "$HTML_NOISE, sup.mw-ref, .mw-references-wrap, .navbox" <<< "$html_data" | html_to_markdown)

    echo "# 🌐 Wikipedia: ${page_title:-${title//_/ }} ($lang)"
    echo "> **Source Page:** [$url]($url)"
    echo ""
    echo "---"
    echo ""
    if [[ $content == *[![:space:]]* ]]; then
      echo "$content"
    else
      echo "*The article is empty.*"
    fi
  else
    api_fallback "Could not retrieve Wikipedia article from $api_url"
  fi
}

# 7. MARKDOWN PROBE FALLBACK ROUTER
handle_markdown_fallback() {
  local url="$1"

  local q="?"
  local base_url="${url%%#*}"
  base_url="${base_url%%"$q"*}"
  local clean_url="${base_url%/}"
  local target_url="$url"
  local is_direct_md=false

  # Only a page path can be probed: on a site root, "https://example.com" plus
  # ".md" names another host (.md is a country TLD), which would receive the
  # request and could answer in place of the site
  local host_path="${clean_url#*://}"
  if [[ $host_path != */* ]]; then
    return 1
  fi

  if [[ $clean_url == *.md ]]; then
    target_url="$url"
    is_direct_md=true
  else
    target_url="${clean_url}.md"
  fi

  local response_body
  if response_body=$(curl_wrapper "${CURL_OPTS[@]}" "$target_url" 2>/dev/null) && [[ -n $response_body ]]; then
    local body_chunk="${response_body:0:1000}"
    local body_chunk_lc
    body_chunk_lc=$(echo "$body_chunk" | tr '[:upper:]' '[:lower:]')

    if [[ $body_chunk_lc == *"<!doctype"* ]] || \
       [[ $body_chunk_lc == *"<html"* ]] || \
       [[ $body_chunk_lc == *"<body"* ]] || \
       [[ $body_chunk_lc == *"<head"* ]]; then
        return 1
    fi

    local page_title="${clean_url##*/}"
    page_title="${page_title//-/ }"
    page_title="${page_title//_/ }"
    page_title="$(echo "$page_title" | awk '{for(i=1;i<=NF;i++){sub(substr($i,1,1),toupper(substr($i,1,1)),$i);}}1')"

    echo "# 📄 Document: $page_title"
    echo "> **Source URL:** [$url]($url)"
    if [[ $is_direct_md == false ]]; then
      echo "> **Markdown Source:** [$target_url]($target_url)"
    fi
    echo ""
    echo "---"
    echo ""
    echo "$response_body"
    return 0
  else
    return 1
  fi
}

# 8. GENERAL FALLBACK ROUTER (Using htmlq)
handle_fallback() {
  local url="$1"

  local html_data
  if ! html_data=$(curl_wrapper "${CURL_OPTS[@]}" "$url") || [[ -z $html_data ]]; then
    die "Failed to retrieve HTML from $url"
  fi

  render_html_page "$url" "$html_data"
}

# Render a page from its HTML: title, description and main text as Markdown
#   $1 = url, $2 = html_data (fetched, or built by the browser with --js)
render_html_page() {
  local url="$1" html_data="$2"

  if [[ -n $BIN_HTMLQ ]]; then
    local title desc main_text
    title=$(squeeze "$(htmlq "title" --text <<< "$html_data")")
    [[ -z $title ]] && title="Webpage"

    desc=$(squeeze "$(htmlq "meta[name=description]" --attribute content <<< "$html_data" 2>/dev/null)")
    if [[ -z $desc ]]; then
      desc=$(squeeze "$(htmlq "meta[property=\"og:description\"]" --attribute content <<< "$html_data" 2>/dev/null)")
    fi

    # The page's own content area when it marks one, else the whole body
    for root in main article body; do
      main_text=$(htmlq "$root" --remove-nodes "$HTML_NOISE" <<< "$html_data" 2>/dev/null | html_to_markdown)
      [[ $main_text == *[![:space:]]* ]] && break
    done

    echo "# 🌐 $title"
    echo "> **URL:** [$url]($url)"
    if [[ -n $desc ]]; then
      echo "> **Description:** $desc"
    fi
    echo ""
    echo "---"
    echo ""
    if [[ $main_text == *[![:space:]]* ]]; then
      echo "$main_text"
    else
      echo "*No text content could be extracted. The page might rely heavily on JavaScript.*"
    fi
  else
    echo "# 🌐 Raw Webpage Content (htmlq not available)"
    echo "> **URL:** [$url]($url)"
    echo ""
    echo "---"
    echo ""
    echo "$html_data" | sed -e 's/<[^>]*>//g' | sed -e '/^[[:space:]]*$/d' | head -n 100
    echo -e "\n[Output truncated: please install 'htmlq' for high fidelity rendering]"
  fi
}

# 9. GENERIC HANDLING (any page, and the routers' fallback)
# A page without a dedicated handler: its Markdown version, else its HTML
handle_generic() {
  handle_markdown_fallback "$1" || handle_fallback "$1"
}

# The site's API or raw endpoint gave nothing (quota, outage, missing item):
# tell the model, then read the page itself
api_fallback() {
  echo "[FALLBACK] $*: reading the page itself" >&2
  handle_generic "$URL"
  exit $?
}

# 10. JAVASCRIPT RENDERING (--js)
# The page as the session browser built it (web-browse.sh, which replaces the
# page open in that session), then the same extraction as a fetched page.
# When the browser gives nothing, tells the model why and fails: the caller
# then reads the page without JavaScript.
handle_js() {
  local url="$1"
  local browser_proxy payload result html_data
  # The proxy of the static path; the browser spells remote resolution
  # socks5:// (it refuses socks5h), and no proxy means no Tor
  browser_proxy="$PROXY"
  [[ $browser_proxy == socks5h://* ]] && browser_proxy="socks5://${browser_proxy#socks5h://}"
  payload=$(jq -nc --arg u "$url" --arg p "$browser_proxy" \
    '{url: $u, actions: [{type: "evaluate", expression: "document.documentElement.outerHTML"}]}
     + (if $p == "" then {noTor: true} else {proxy: $p} end)')
  result=$(bash "$WEB_BROWSE_TOOL" "$payload")
  html_data=$(jq -r '.evaluateResults[0].result // empty' <<< "$result" 2>/dev/null)

  if [[ -z $html_data ]]; then
    local err ; err=$(jq -r '.error // empty' <<< "$result" 2>/dev/null)
    echo "[FALLBACK] JavaScript rendering failed (${err:-no page from the browser}): reading the page without it" >&2
    return 1
  fi

  local page_url ; page_url=$(jq -r '.url // empty' <<< "$result" 2>/dev/null)
  render_html_page "${page_url:-$url}" "$html_data"
}

# --- MAIN ---

# Parse given arguments
parse_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      -h|--help)
        echo "Usage: $SCRIPT_NAME [options] <URL>"
        echo "Options:"
        echo "  -h, --help    Print this message and exit"
        echo "  -j, --js      Render the page in the web-browse session browser, then extract its text"
        echo "  -p, --proxy <url>  Proxy URL (default: Tor, from config/torrc; false: none)"
        echo "  --no-tor      Bypass Tor SOCKS5 proxy even if available"
        exit 0
      ;;
      -p|--proxy)
        # Missing, or the next option instead (e.g. "-p --js"): no value
        [[ $# -ge 2 && $2 != -* ]] || die "Missing proxy URL"
        PROXY="$2" ; shift 2
      ;;
      --no-tor) NO_TOR=true ; shift ;;
      -j|--js) USE_JS=true ; shift ;;
      -*) die "Unknown option $1" ;;
      *)
        [[ -n $URL ]] && die "Multiple URLs specified."
        URL="$1" ; shift
      ;;
    esac
  done
}

main() {
  # Parse given arguments
  parse_args "$@"
  [[ -z $URL ]] && die "Missing target URL"

  # Proxy resolution, one point (same rule as web-browse.sh): the given proxy,
  # else Tor, whose config gives only that default and is read only then;
  # "false" or "null" mean none. A missing config while Tor is needed is an
  # error, never a direct connection in its place.
  if [[ $NO_TOR == "false" && -z $PROXY ]]; then
    load_tor_config || die "Missing Tor config file."
    PROXY="$TOR_PROXY"
  fi
  [[ $PROXY == "null" || $PROXY == "false" ]] && PROXY=""
  # curl's socks5 and socks4 resolve the hostname locally: a DNS leak outside
  # the proxy, without any error (man curl). socks5 is taken in its remote
  # resolution spelling (socks5h, what socks5 means to the browser); socks4 is
  # refused, as web-browse.sh does.
  case $PROXY in
    socks5://*) PROXY="socks5h://${PROXY#socks5://}" ;;
    socks4://*) die "socks4 resolves hostnames locally (DNS leak): use socks5h://" ;;
  esac

  # The page built by JavaScript; when that fails, the path below without it
  if [[ $USE_JS == true ]] && handle_js "$URL"; then
    exit 0
  fi

  # Determine curl options
  # --max-time: a server that accepts the connection and then stays silent would
  # block the tool forever (--connect-timeout only covers the connection)
  # No -A here: the client identity belongs to curl_wrapper. An extra -A replaced
  # the User-Agent of the browser curl-impersonate presents (Chrome 153 on Windows
  # against Chrome 150 on macOS in sec-ch-ua), and Codeberg answered with a bot
  # challenge page.
  CURL_OPTS=("-sfSL" "--connect-timeout" "10" "--max-time" "60")
  [[ -n $PROXY ]] && CURL_OPTS+=("-x" "$PROXY")

  # Define required curl headers, for plain curl only: curl-impersonate already
  # sends the full set of the browser it presents, and these would replace them.
  # The language is the common one, as Tor Browser does: a regional one through
  # Tor sets the user apart from other Tor users.
  if [[ -z $BIN_CURL_IMP ]]; then
    CURL_OPTS+=(
      "-H" "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
      "-H" "Accept-Language: en-US,en;q=0.9"
      "-H" "Sec-Fetch-Mode: navigate"
      "-H" "Upgrade-Insecure-Requests: 1"
    )
  fi

  # Handle URLs: route on the host only, so that a path or a query that mentions
  # another site (e.g. "?via=github.com") cannot pick its router
  case $(url_host "$URL") in
    gist.github.com|gist.githubusercontent.com) handle_gist "$URL" ;;
    github.com|www.github.com) handle_github "$URL" ;;
    raw.githubusercontent.com) handle_raw_github "$URL" ;;
    gitlab.com|www.gitlab.com) handle_gitlab "$URL" ;;
    codeberg.org|www.codeberg.org) handle_codeberg "$URL" ;;
    sr.ht|*.sr.ht) handle_sourcehut "$URL" ;;
    *.wikipedia.org) handle_wikipedia "$URL" ;;
    *) handle_generic "$URL" ;;
  esac
}

# Logging
[[ -d $LOG_DIR ]] || mkdir -p "$LOG_DIR"
echo -e "\n---\n\nDate: $(date '+%Y-%m-%d %H:%M:%S')\nArguments: $*" >> "$LOG_FILE"

# Main
main "$@"
