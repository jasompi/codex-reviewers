#!/usr/bin/env bash
# codex-review.sh — multi-round, read-only reviews with the Codex CLI, built to spend few tokens.
# Install it on PATH as `codex-review` (a symlink) so the Claude Code sandbox and permission
# rules can match it by name; see the README.
#
# Usage:
#   codex-review plan   --doc FILE [--ref FILE ...] [options]          round 1 of a plan review
#   codex-review design --doc FILE [--since REV] [--ref FILE ...] [options]
#                                                                      round 1 of a design-doc review
#   codex-review code   [scope] [options]                              round 1 of a code review
#   codex-review again  ID --response FILE [--extra-rounds N]          the next round
#   codex-review status [ID]                                           rounds, tokens, open blockers
#   codex-review decide ID FINDING --reason TEXT                       record the user's decision to accept
#                                                                      a disputed finding as a trade-off
#                                                                      (no ID: list recent reviews)
#
#   code scopes: --uncommitted (default)   staged, unstaged and untracked changes
#                --staged                  staged changes only
#                --branch [BASE]           BASE...HEAD plus uncommitted changes (auto: origin/HEAD, main)
#                --files P [P ...]         these files or directories (ends at the next --flag)
#                --last-commit             HEAD (single round)
#                --range A..B              a commit range (single round)
#
#   options:     --focus TEXT              what the requester is worried about
#                --preset P                security | architecture | api | test
#                --level TEXT              how strict to be, e.g. "dev tool: normal use only"
#                --rules FILE              project review rules (exactly this file; the default lookup
#                                          is ~/.config/codex-reviewers/<repo>.md, never the checkout)
#                --max-rounds N            default 5
#                --passes N                1 or 2: round 1 as one pass, or as two independent passes run at
#                                          once, "contracts" (the refs, the repo's rules, the existing code)
#                                          and "logic" (the work's own state, order, failure paths)
#                                          (default 1; 2 costs about twice round 1's tokens)
#                --full-rounds LIST        rounds that re-review everything, e.g. 1,3 (default 1 with two
#                                          passes, 1,3 with one; round 1 always does; the others check fixes
#                                          and the delta)
#                --budget N                shell commands Codex may run in a full round (default 6); with two
#                                          passes it is the contracts pass's, and logic gets a third of it
#
#   plan and design docs outside a git repository are reviewed against the repository you run this
#   from, so run it from the project's root.
#                --model M                 a Codex model id (default: Codex's configured one)
#                --effort E                minimal|low|medium|high|xhigh (default: Codex's configured one)
#
#   again --response FILE: one line per ledger item,
#                "R1-2: fixed: <what changed>" | "R1-3: declined: <why>" | "R1-4: deferred: <why>"
#   again --extra-rounds N: raise the round cap by N, only when the user asks for more rounds.
#                A round past the original cap is an extra round: it verifies the fixes and what they
#                changed (never a full review), and a new blocker that none of its fixes caused is
#                recorded as non-blocking. The new cap is saved only if the round succeeds.
#
#   decide: only on the user's decision. The finding is closed as an accepted trade-off, stops
#                blocking, and every later round is told never to raise it again in any wording.
#
# Environment:
#   CODEX_REVIEW_DIR            state directory (default: $TMPDIR/codex-reviews)
#   CODEX_REVIEW_TIMEOUT        per round, e.g. 900, 900s or 15m (default 15m)
#   CODEX_REVIEW_FOLLOWUP_BUDGET  shell commands in the other follow-up rounds (default 3)
#   CODEX_REVIEW_INLINE_LIMIT   bytes inlined into the prompt before pointing at a file (default 150000)
#   CODEX_REVIEW_RULES_DIR      user-level rules, <dir>/<repo name>.md (default ~/.config/codex-reviewers)
#   CODEX_BIN                   the codex binary (default: codex)
#
# Exit codes: 0 ok, 2 usage, 3 nothing to review / nothing changed, 5 round cap reached with
#             blockers open, 6 out of credits or usage limit, 124 timeout, 127 codex or jq missing,
#             1 any other Codex failure. A failed round never changes the saved state.

set -uo pipefail
umask 077   # review state holds source snapshots: keep it private

SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
PLUGIN_ROOT="$(cd "$(dirname "$SELF")/.." && pwd)"
PROMPTS="$PLUGIN_ROOT/prompts"
SCHEMA="$PLUGIN_ROOT/schemas/review.schema.json"

CODEX_BIN="${CODEX_BIN:-codex}"
STATE_ROOT="${CODEX_REVIEW_DIR:-${TMPDIR:-/tmp}/codex-reviews}"
STATE_ROOT="${STATE_ROOT%/}"
INLINE_LIMIT="${CODEX_REVIEW_INLINE_LIMIT:-150000}"
FOLLOWUP_BUDGET="${CODEX_REVIEW_FOLLOWUP_BUDGET:-3}"
RULES_DIR="${CODEX_REVIEW_RULES_DIR:-$HOME/.config/codex-reviewers}"
FILE_CAP=65536          # an untracked or listed file above this is shown by path, size and hash
MAX_NONBLOCKING=3

die()  { echo "codex-review: $*" >&2; exit 2; }
warn() { echo "codex-review: $*" >&2; }
usage() { awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$SELF"; exit 2; }
abspath() { echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'; else sha256sum "$1" | awk '{print $1}'; fi
}
is_text() { [[ ! -s "$1" ]] || LC_ALL=C grep -Iq . "$1" 2>/dev/null; }
G() { git -c core.quotepath=off -c diff.autoRefreshIndex=false "$@"; }

need_tools() {
  command -v jq >/dev/null 2>&1 || { echo "codex-review: jq is required (brew install jq / apt install jq)." >&2; exit 127; }
}
need_codex() {
  command -v "$CODEX_BIN" >/dev/null 2>&1 || {
    cat >&2 <<'EOF'
codex-review: the Codex CLI (codex) is not installed or not on PATH.
Install it (npm install -g @openai/codex, or brew install codex), then run `codex login` once.
EOF
    exit 127
  }
}

# Seconds from "900", "900s" or "15m".
to_seconds() {
  case "$1" in
    *m) echo $(( ${1%m} * 60 )) ;;
    *s) echo "${1%s}" ;;
    *)  echo "$1" ;;
  esac
}

# check_timeout — sets TIMEOUT_SECS from CODEX_REVIEW_TIMEOUT, or exits 2. Called before any Codex run.
TIMEOUT_SECS=""
check_timeout() {
  TIMEOUT_SECS="$(to_seconds "${CODEX_REVIEW_TIMEOUT:-15m}" 2>/dev/null)"
  [[ "$TIMEOUT_SECS" =~ ^[0-9]+$ && $TIMEOUT_SECS -gt 0 ]] || die "bad CODEX_REVIEW_TIMEOUT '${CODEX_REVIEW_TIMEOUT:-}'"
}

# default_passes TYPE — round 1's passes when --passes is not given. One for every type: in an A/B
# replay two passes found more (5 of 9 known misses vs 3) but cost 1.6-2.3x round 1's uncached tokens.
default_passes() { echo 1; }

# logic_budget BUDGET — the logic pass's command budget: a third of the contracts pass's, rounded up.
logic_budget() { echo $(( ($1 + 2) / 3 )); }

# --- capture: writes the review target, as text, to $1 ----------------------------------

# show_file PATH LABEL — a file's text, or its path, size and hash when binary or large.
show_file() {
  local f="$1" label="$2" size
  if [[ -L "$f" ]]; then echo "### $label (symlink -> $(readlink "$f"))"; echo; return; fi
  size=$(wc -c < "$f" | tr -d ' ')
  if ! is_text "$f"; then
    echo "### $label (binary, $size bytes, sha256 $(sha256 "$f"))"
  elif [[ $size -gt $FILE_CAP ]]; then
    echo "### $label (large text file, $size bytes, sha256 $(sha256 "$f"); read only the lines you need)"
  else
    echo "### $label"
    echo '```'
    cat "$f"
    echo '```'
  fi
  echo
}

untracked_section() {
  local f any=0
  while IFS= read -r -d '' f; do
    [[ -f "$f" ]] || continue
    [[ $any -eq 1 ]] || { echo; echo "## New untracked files"; echo; any=1; }
    show_file "$f" "new file: $f"
  done < <(G ls-files --others --exclude-standard -z)
}

# Staged and unstaged changes separately, so neither can hide the other (works on an unborn HEAD).
uncommitted_section() {
  local staged unstaged
  staged="$(G diff --cached --no-color --no-ext-diff)"
  unstaged="$(G diff --no-color --no-ext-diff)"
  if [[ -n "$staged" ]]; then echo "## Staged changes"; echo; echo "$staged"; echo; fi
  if [[ -n "$unstaged" ]]; then echo "## Unstaged changes (on top of the staged ones)"; echo; echo "$unstaged"; echo; fi
  untracked_section
}

# Strips a "Plan reviews" / "Reviews" / "Review log" section (and its subsections) from a document.
strip_reviews() {
  awk '
    /^#+[ \t]/ {
      level = length($0) - length(substr($0, match($0, /[^#]/)))
      title = tolower(substr($0, level + 1)); gsub(/^[ \t]+|[ \t]+$/, "", title)
      if (skip && level <= skip) skip = 0
      if (!skip && level >= 2 && (title == "plan reviews" || title == "reviews" || title == "review log" || title == "design reviews")) { skip = level; next }
    }
    !skip { if ($0 ~ /^[ \t]*$/) { blanks = blanks $0 "\n" } else { printf "%s", blanks; blanks = ""; print } }
  ' "$1"
}

capture() {
  local out="$1" f base
  case "$SCOPE" in
    doc)         strip_reviews "$DOC" > "$out" ;;
    uncommitted) uncommitted_section > "$out" ;;
    staged)      G diff --cached --no-color --no-ext-diff > "$out" ;;
    branch)
      { G log --format='%h %s' "$BASE..HEAD" && echo && G diff "$BASE...HEAD" --no-color --no-ext-diff; } > "$out" \
        || die "cannot diff against '$BASE'"
      local extra; extra="$(uncommitted_section)"
      if [[ -n "${extra//[[:space:]]/}" ]]; then
        { echo; echo "## Uncommitted changes on top of the branch"; echo "$extra"; } >> "$out"
      fi ;;
    last-commit) G show HEAD --no-color --no-ext-diff --stat --patch > "$out" ;;
    range)
      { G log --format='%h %s' "$RANGE" && echo && G diff "$RANGE" --no-color --no-ext-diff; } > "$out" \
        || die "invalid range '$RANGE'" ;;
    files)
      : > "$out"
      local list="$WORK/files.list"
      : > "$list"
      for base in "${FILES[@]}"; do
        if [[ -d "$base" ]]; then
          if [[ $IN_GIT -eq 1 ]]; then
            G ls-files --cached --others --exclude-standard --full-name -- "$base" | sed "s|^|$WORKDIR/|" >> "$list"
          else
            find "$base" -type f -not -path '*/.*' >> "$list"
          fi
        else
          echo "$base" >> "$list"
        fi
      done
      if [[ $(wc -l < "$list") -gt 200 ]]; then
        die "the --files scope has $(wc -l < "$list" | tr -d ' ') files (over 200); name fewer paths"
      fi
      while IFS= read -r f; do show_file "$f" "${f#"$WORKDIR"/}" >> "$out"; done < "$list" ;;
  esac
}

# Files the review target names, for the prompt's "worth reading" list (at most 25).
referenced_files() {
  local cand
  if [[ "$SCOPE" == doc ]]; then
    grep -oE '`[A-Za-z0-9_./@-]+[./][A-Za-z0-9_.@-]+`' "$1" 2>/dev/null | tr -d '`' | sed 's/:[0-9].*$//' | sort -u \
      | while IFS= read -r cand; do [[ -f "$WORKDIR/$cand" ]] && echo "$cand"; done | head -25
  else
    grep -E '^\+\+\+ b/|^### (new file: )?[^ ]' "$1" 2>/dev/null \
      | sed -E 's#^\+\+\+ b/##; s#^\#\#\# (new file: )?##; s# \(.*$##' | sort -u | head -25
  fi
}

# --- prompt pieces ------------------------------------------------------------------------

INLINE_LEFT=0
# emit_block TAG FILE — inline FILE, or point at it when it would pass the inline budget.
emit_block() {
  local tag="$1" file="$2" size
  size=$(wc -c < "$file" | tr -d ' ')
  echo "<$tag>"
  if [[ $size -le $INLINE_LEFT ]]; then
    INLINE_LEFT=$((INLINE_LEFT - size)); cat "$file"
  else
    echo "Too large to inline ($size bytes). Read only the parts you need from: $file"
  fi
  echo "</$tag>"
}

# common_prompt — the stable instructions, byte-identical in every round of a review (cache-friendly).
common_prompt() {
  cat "$PROMPTS/_common.md"
  echo; cat "$PROMPTS/$TYPE.md"
  if [[ -n "$PRESET" ]]; then echo; cat "$PROMPTS/presets/$PRESET.md"; fi
  if [[ -n "$RULES_FILE" ]]; then echo; echo "# Project review rules"; echo; cat "$RULES_FILE"; fi
  if [[ -n "$LEVEL" ]]; then echo; echo "# Level"; echo; echo "$LEVEL"; fi
  if [[ -n "$FOCUS" ]]; then echo; echo "# The requester's focus"; echo; echo "$FOCUS"; fi
}

# round1_prompt PASS SNAPSHOT SINCE_DIFF DESC — round 1's prompt for one pass (main, contracts or logic).
# Stable instructions first, then the pass, then the target; the logic pass gets no refs or file list.
round1_prompt() {
  local pass="$1" snap="$2" since_diff="$3" desc="$4" budget="$BUDGET" maxnb="$MAX_NONBLOCKING" refs i
  INLINE_LEFT=$INLINE_LIMIT
  common_prompt
  if [[ "$pass" != main ]]; then echo; cat "$PROMPTS/passes/$pass.md"; maxnb=2; fi
  [[ "$pass" != logic ]] || budget="$(logic_budget "$BUDGET")"
  echo
  echo "# What to review"
  echo
  echo "Target: $desc"
  echo "Repository root (your working directory): $WORKDIR"
  if [[ "$pass" != logic ]]; then
    refs="$(referenced_files "$snap")"
    if [[ -n "$refs" ]]; then
      echo; echo "Files the target names (read only what you need to check a claim):"; echo "$refs" | sed 's/^/- /'
    fi
  fi
  if [[ -n "$SINCE" ]]; then
    echo; echo "Review the change below (since $SINCE) in the context of the whole document that follows it."
    echo; emit_block change_under_review "$since_diff"
  fi
  echo
  emit_block review_target "$snap"
  if [[ "$pass" != logic ]]; then
    for i in ${REFS[@]+"${!REFS[@]}"}; do
      echo; echo "Reference (context only, not under review): ${REFS[$i]}"
      emit_block reference "${REFS[$i]}"
    done
  fi
  limits_prompt "$budget" "$maxnb"
}

# limits_prompt BUDGET MAX_NONBLOCKING — the round-specific limits, always last in a prompt.
limits_prompt() {
  echo; sed -e "s/{{BUDGET}}/$1/g" -e "s/{{MAX_NONBLOCKING}}/$2/g" "$PROMPTS/_limits.md"
}

# --- running codex ------------------------------------------------------------------------

# run_codex PROMPT_FILE OUT_JSON EVENTS ERR — runs one Codex turn under a watchdog.
# Sets RUN_SECONDS. Returns 0, 6 (credits), 124 (timeout) or 1.
run_codex() {
  local prompt="$1" out="$2" events="$3" err="$4" secs="$TIMEOUT_SECS" cpid wpid status start
  local flag; flag="$(dirname "$out")/timed-out"  # per run, so parallel passes can't share it
  local args=(exec --json --sandbox read-only -C "$WORKDIR"
              -c 'web_search="disabled"' --output-schema "$SCHEMA" -o "$out")
  [[ -n "$EFFORT" ]] && args+=(-c "model_reasoning_effort=$EFFORT")
  [[ $IN_GIT -eq 1 ]] || args+=(--skip-git-repo-check)
  [[ -n "$MODEL" ]] && args+=(-m "$MODEL")
  args+=(-)
  rm -f "$flag"
  start=$(date +%s)
  "$CODEX_BIN" "${args[@]}" < "$prompt" > "$events" 2> "$err" &
  cpid=$!
  # The watchdog decides "timed out" (the flag) before it signals Codex, so the parent never
  # sees a killed Codex without the flag.
  (
    trap 'kill "$sp" 2>/dev/null; exit 0' TERM
    sleep "$secs" & sp=$!
    wait "$sp"
    : > "$flag"
    pkill -TERM -P "$cpid" 2>/dev/null; kill -TERM "$cpid" 2>/dev/null
    sleep 5
    pkill -KILL -P "$cpid" 2>/dev/null; kill -KILL "$cpid" 2>/dev/null
  ) &
  wpid=$!
  wait "$cpid"; status=$?
  kill -TERM "$wpid" 2>/dev/null; wait "$wpid" 2>/dev/null
  RUN_SECONDS=$(( $(date +%s) - start ))
  if [[ -f "$flag" ]]; then
    echo "codex-review: Codex timed out after ${secs}s. Narrow the scope, lower --effort or --budget, or raise CODEX_REVIEW_TIMEOUT." >&2
    return 124
  fi
  local all; all="$(cat "$err"; grep -E '"type":"(error|turn\.failed)"' "$events" 2>/dev/null)"
  if grep -qiE 'out of credits|usage limit|rate limit|quota|insufficient_quota' <<<"$all"; then
    echo "$all" | tail -5 >&2
    echo "codex-review: Codex is out of credits or hit a usage limit. Nothing was saved; rerun the same command later." >&2
    return 6
  fi
  if [[ $status -ne 0 ]] || [[ ! -s "$out" ]]; then
    echo "$all" | tail -20 >&2
    if grep -qiE 'not logged in|unauthori[sz]ed|401|403|login' <<<"$all"; then
      echo "codex-review: Codex isn't signed in; run \`codex login\` once, then retry." >&2
    elif grep -qiE 'operation not permitted|network|dns|connect|proxy' <<<"$all"; then
      cat >&2 <<'EOF'
codex-review: Codex could not reach the network; the Claude Code sandbox may be blocking it.
Run this script as `codex-review` (a symlink on PATH) and add it to the sandbox's excluded
commands in ~/.claude/settings.json, then restart the session:
  { "sandbox": { "excludedCommands": ["codex-review *"] } }
EOF
    fi
    return 1
  fi
  if ! jq -e '(.summary|type=="string") and (.prior|type=="array") and (.findings|type=="array")' "$out" >/dev/null 2>&1; then
    echo "codex-review: Codex's answer is not the expected JSON; nothing was saved. Raw answer:" >&2
    head -c 2000 "$out" >&2; echo >&2
    return 1
  fi
  return 0
}

# usage_json EVENTS THREAD_ID SECONDS — the round's usage as JSON.
usage_json() {
  local events="$1" tid="$2" secs="$3" calls="null" rollout home="${CODEX_HOME:-$HOME/.codex}"
  if [[ -n "$tid" && -d "$home/sessions" ]]; then
    rollout="$(find "$home/sessions" -name "rollout-*-$tid.jsonl" 2>/dev/null | head -1)"
    if [[ -n "$rollout" ]]; then
      calls="$(grep -c '"type":"token_count"' "$rollout" 2>/dev/null)"
      [[ "$calls" =~ ^[0-9]+$ ]] || calls=null
    fi
  fi
  jq -s --argjson secs "$secs" --argjson calls "$calls" --arg tid "$tid" '
    [ .[] | select(.type == "turn.completed") | .usage ] as $u
    | { input:     ([$u[].input_tokens // 0] | add // 0),
        cached:    ([$u[].cached_input_tokens // 0] | add // 0),
        output:    ([$u[].output_tokens // 0] | add // 0),
        reasoning: ([$u[].reasoning_output_tokens // 0] | add // 0),
        seconds: $secs, calls: $calls, thread_id: $tid }' "$events"
}

# --- rendering ----------------------------------------------------------------------------

fmt_secs() { local s=$1; if [[ $s -ge 60 ]]; then echo "$((s / 60))m$((s % 60))s"; else echo "${s}s"; fi; }

# round_kind_in META N — what round N of a review is: full, extra (past the planned cap) or follow-up.
round_kind_in() {
  jq -r --argjson n "$2" 'if $n > (.planned_rounds // .max_rounds) then "extra"
    elif any((.full_rounds // [1])[]; . == $n) then "full" else "follow-up" end' "$1"
}

# JQ_CHAIN — jq def: chain($all) is the ids of the fixes an item descends from, nearest first.
JQ_CHAIN='def chain($all): if (.introduced_by // "") != "" then .introduced_by as $p
  | ([ $all[] | select(.id == $p) ] | first) as $pf | if $pf then [$pf.id] + ($pf | chain($all)) else [] end else [] end;'
# JQ_DISPUTED — jq def: an open blocker still open after two checks, or whose decline Codex rejected.
JQ_DISPUTED='def disputed: .blocking and .status == "open"
  and (((.open_checks // 0) >= 2) or (((.response // "") | test("^declined")) and (.last_check.status // "") == "open"));'

# render DIR ROUND — prints round ROUND's report (and saves it as round-N.md).
render() {
  local dir="$1" n="$2" ledger="$1/ledger.json" meta="$1/meta.json"
  local verdict open chain disputed sha max total_line round_line kind tag=""
  max=$(jq -r .max_rounds "$meta")
  kind="$(round_kind_in "$meta" "$n")"
  if [[ "$kind" == extra ]]; then tag=" (extra round)"; elif [[ "$kind" == full && $n -gt 1 ]]; then tag=" (full review)"; fi
  sha=$(jq -r ".snapshots[\"$n\"]" "$meta")
  verdict=$(jq -r 'if any(.[]; .blocking and .status=="open") then "REQUEST_CHANGES" else "APPROVE" end' "$ledger")
  open=$(jq -r '[.[] | select(.blocking and .status=="open") | .id] | if length == 0 then "none" else join(",") end' "$ledger")
  chain=$(jq -r --argjson n "$n" "$JQ_CHAIN"'
      . as $all
      | [ .[] | select(.round == $n and .blocking and .status == "open" and .introduced_by != "")
          | ([.id] + chain($all)) | join("<-") ]
      | if length == 0 then "none" else join(",") end' "$ledger")
  disputed=$(jq -r "$JQ_DISPUTED"'[.[] | select(disputed) | .id] | if length == 0 then "none" else join(",") end' "$ledger")
  round_line=$(jq -r '"input=\(.input) cached=\(.cached) output=\(.output) reasoning=\(.reasoning) calls=\(.calls // "n/a")"' "$dir/usage-$n.json")
  total_line=$(jq -s -r '"input=\(map(.input)|add) cached=\(map(.cached)|add) output=\(map(.output)|add)"' "$dir"/usage-*.json)
  {
    echo "# Codex $(jq -r .type "$meta") review, round $n of $max$tag: $verdict"
    echo
    echo "Target: $(jq -r .desc "$meta")"
    if [[ $n -eq 1 && $(jq -r '.passes // 1' "$meta") -eq 2 ]]; then
      echo
      echo "Two passes: contracts (budget $(jq -r .budget "$meta")), logic (budget $(logic_budget "$(jq -r .budget "$meta")"))."
    fi
    echo
    jq -r '.summary' "$dir/round-$n.json"
    if [[ $n -gt 1 ]]; then
      echo
      echo "## Earlier findings"
      echo
      jq -r --slurpfile led "$ledger" '
        .prior[] | . as $p | ($led[0][] | select(.id == $p.id)) as $l
        | "- **\($p.id)** \($l.status | ascii_upcase)\(if ($l.status != $p.status) and ($p.status != "open") then " (Codex proposed \($p.status); not applied)" else "" end): \($l.problem) — \($p.note)"' "$dir/round-$n.json" 2>/dev/null
    fi
    echo
    echo "## New findings"
    echo
    jq -r --argjson n "$n" '
      [ .[] | select(.round == $n) ] as $new
      | if ($new | length) == 0 then "None." else
          ($new | sort_by(if .blocking then 0 else 1 end, ({"critical":0,"high":1,"medium":2,"low":3}[.severity]))[]
           | "- **\(.id)** \(if .blocking then "BLOCKING" else "non-blocking" end), \(.severity)\(if (.pass // "") != "" then ", \(.pass)" else "" end)\(if .out_of_scope then ", outside the extra round'"'"'s scope" elif .introduced_by != "" then ", introduced by the fix for \(.introduced_by)" elif .origin == "missed_earlier" and .round > 1 then ", missed earlier" else "" end) [`\(.location)`]: \(.problem)\n  - Failure: \(.failure_scenario)\n  - Fix: \(.fix) (confidence \(.confidence))\(if (.related // "") != "" then "\n  - Keep consistent: \(.related)" else "" end)")
        end' "$ledger"
    if jq -e --argjson n "$n" 'any(.[]; .round == $n and .out_of_scope == true)' "$ledger" >/dev/null; then
      echo
      echo "An extra round only verifies fixes: a finding outside its scope (not caused by one of this round's fixes) is recorded as non-blocking. A new review can take it up."
    fi
    if [[ "$disputed" != none ]]; then
      echo
      echo "## Disputed: the user decides"
      echo
      echo "These blockers stayed open through repeated fixes or a decline. Put both positions to the user. If they accept the trade-off, record it with \`codex-review decide $(basename "$dir") <ID> --reason \"<their reason>\"\`; it then stops blocking and is never raised again."
      echo
      jq -r "$JQ_DISPUTED"'.[] | select(disputed)
        | "- **\(.id)** [`\(.location)`], checked open \(.open_checks // 1) time(s)\n  - Codex: \(.problem) Last check: \(.last_check.note // "none")\n  - Codex suggests: \(.fix)\n  - Author: \(if (.response // "") == "" then "(no response)" else .response end)"' "$ledger"
    fi
    local tradeoffs
    tradeoffs=$(jq -r '[.[] | select(.status == "tradeoff") | .id] | join(",")' "$ledger")
    if [[ -n "$tradeoffs" ]]; then
      echo
      echo "Accepted trade-offs (the user's decision): $tradeoffs."
    fi
    local deferred
    deferred=$(jq -r '[ .[] | select(.blocking | not) ] | length' "$ledger")
    if [[ $deferred -gt 0 ]]; then
      echo
      echo "Non-blocking findings so far: $deferred (all rounds; see ledger.json)."
    fi
    echo
    echo "VERDICT: $verdict"
    echo "ROUND: $n/$max"
    echo "NEXT_ROUND: $(if [[ $n -ge $max ]]; then echo none; else round_kind_in "$meta" $((n + 1)); fi)"
    echo "OPEN_BLOCKERS: $open"
    echo "CHAIN: $chain"
    echo "DISPUTED: $disputed"
    echo "SNAPSHOT: sha256 $sha"
    echo "TOKENS: round $round_line | total $total_line"
    echo "TIME: round $(fmt_secs "$(jq -r .seconds "$dir/usage-$n.json")") | total $(fmt_secs "$(jq -s 'map(.seconds)|add' "$dir"/usage-*.json)")"
    echo "REVIEW_ID: $(basename "$dir")"
  } > "$dir/round-$n.md"
  cat "$dir/round-$n.md"
  echo "SAVED: $dir/round-$n.md"
}

# --- subcommands --------------------------------------------------------------------------

default_base() {
  local ref
  ref="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)" && { echo "$ref"; return; }
  for ref in main master origin/main origin/master; do
    git rev-parse --verify --quiet "$ref" >/dev/null && { echo "$ref"; return; }
  done
  return 1
}

start_review() {
  TYPE="$1"; shift
  SCOPE=""; DOC=""; SINCE=""; BASE=""; RANGE=""; FOCUS=""; PRESET=""; LEVEL=""; RULES_FILE=""
  MODEL=""; EFFORT=""; BUDGET=6; MAX_ROUNDS=5; FULL_ROUNDS=""; PASSES=""
  FILES=(); REFS=()
  need_value() { [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "$1 needs a value"; }
  set_scope() { [[ -z "$SCOPE" || "$SCOPE" == "$1" ]] || die "only one scope allowed (got --$SCOPE and --$1)"; SCOPE="$1"; }
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --doc)          set_scope doc; need_value "$@"; DOC="$2"; shift 2 ;;
      --since)        need_value "$@"; SINCE="$2"; shift 2 ;;
      --ref)          need_value "$@"; REFS+=("$2"); shift 2 ;;
      --uncommitted|--staged|--last-commit) set_scope "${1#--}"; shift ;;
      --branch)       set_scope branch; shift; if [[ $# -gt 0 && "$1" != --* ]]; then BASE="$1"; shift; fi ;;
      --range)        set_scope range; need_value "$@"; RANGE="$2"; shift 2 ;;
      --files)        set_scope files; shift
                      while [[ $# -gt 0 && "$1" != --* ]]; do FILES+=("$1"); shift; done
                      [[ ${#FILES[@]} -gt 0 ]] || die "--files needs at least one path" ;;
      --focus)        need_value "$@"; FOCUS="$2"; shift 2 ;;
      --preset)       need_value "$@"; PRESET="$(lower "$2")"; shift 2 ;;
      --level)        need_value "$@"; LEVEL="$2"; shift 2 ;;
      --rules)        need_value "$@"; RULES_FILE="$2"; shift 2 ;;
      --max-rounds)   need_value "$@"; MAX_ROUNDS="$2"; shift 2 ;;
      --full-rounds)  need_value "$@"; FULL_ROUNDS="${2// /}"; shift 2 ;;
      --passes)       need_value "$@"; PASSES="$2"; shift 2 ;;
      --budget)       need_value "$@"; BUDGET="$2"; shift 2 ;;
      --model)        need_value "$@"; MODEL="$2"; shift 2 ;;
      --effort)       need_value "$@"; EFFORT="$(lower "$2")"; shift 2 ;;
      -h|--help)      usage ;;
      *)              die "unknown argument '$1'" ;;
    esac
  done

  case "$PRESET" in ""|security|architecture|api|test) ;; design) die "--preset design is now --preset api (codex-review design is for design docs)" ;; *) die "unknown preset '$PRESET' (security|architecture|api|test)" ;; esac
  case "$EFFORT" in ""|minimal|low|medium|high|xhigh) ;; *) die "unknown effort '$EFFORT' (minimal|low|medium|high|xhigh)" ;; esac
  [[ "$MAX_ROUNDS" =~ ^[1-9][0-9]*$ ]] || die "--max-rounds must be a positive number"
  [[ "$BUDGET" =~ ^[0-9]+$ ]] || die "--budget must be a number"
  [[ -n "$PASSES" ]] || PASSES="$(default_passes "$TYPE")"
  [[ "$PASSES" == 1 || "$PASSES" == 2 ]] || die "--passes must be 1 or 2"
  # Without --full-rounds, the second look is round 1's second pass, or else a full round 3.
  if [[ -z "$FULL_ROUNDS" ]]; then if [[ $PASSES -eq 2 ]]; then FULL_ROUNDS=1; else FULL_ROUNDS=1,3; fi; fi
  [[ "$FULL_ROUNDS" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] || die "--full-rounds takes round numbers separated by commas, e.g. 1,3"
  FULL_ROUNDS="$(jq -c -n --arg s "$FULL_ROUNDS" '$s | split(",") | map(tonumber) + [1] | unique')"  # round 1 is always full

  if [[ "$TYPE" == code ]]; then
    [[ "$SCOPE" != doc ]] || die "--doc is for plan and design reviews"
    [[ -z "$SINCE" && ${#REFS[@]} -eq 0 ]] || die "--since and --ref are for plan and design reviews"
    [[ -n "$SCOPE" ]] || SCOPE=uncommitted
  else
    [[ "$SCOPE" == doc ]] || die "a $TYPE review needs --doc FILE${SCOPE:+ (got --$SCOPE)}"
    [[ -f "$DOC" ]] || die "document not found: $DOC"
    DOC="$(abspath "$DOC")"
    is_text "$DOC" || die "$DOC is not a text file; export it to Markdown first"
    if [[ "$TYPE" == design ]]; then
      case "$(lower "$DOC")" in *.html|*.htm) die "a design review takes the handwritten doc (e.g. HANDOFF.md), never a generated .html mock" ;; esac
    else
      [[ -z "$SINCE" ]] || die "--since is for design reviews"
    fi
  fi
  if [[ "$SCOPE" == last-commit || "$SCOPE" == range ]] && [[ $MAX_ROUNDS -gt 1 ]]; then
    MAX_ROUNDS=1  # a fixed target can't change between rounds; use --branch to iterate
  fi

  need_tools; need_codex; check_timeout

  # Resolve every path the caller gave against the directory they ran us from, before any cd.
  local i
  for i in ${FILES[@]+"${!FILES[@]}"}; do
    [[ -e "${FILES[$i]}" ]] || die "path not found: ${FILES[$i]}"
    if [[ -d "${FILES[$i]}" ]]; then FILES[$i]="$(cd "${FILES[$i]}" && pwd)"; else FILES[$i]="$(abspath "${FILES[$i]}")"; fi
  done
  for i in ${REFS[@]+"${!REFS[@]}"}; do
    [[ -f "${REFS[$i]}" ]] || die "reference file not found: ${REFS[$i]}"
    case "$(lower "${REFS[$i]}")" in *.html|*.htm) [[ "$TYPE" != design ]] || die "generated .html mocks are never sent to a design review (pass the HANDOFF doc instead)" ;; esac
    REFS[$i]="$(abspath "${REFS[$i]}")"
  done
  if [[ -n "$RULES_FILE" ]]; then [[ -f "$RULES_FILE" ]] || die "rules file not found: $RULES_FILE"; RULES_FILE="$(abspath "$RULES_FILE")"; fi

  # Work dir: the repo root of the document or the first path; for a document outside any repo (a plan
  # in ~/.claude/plans), the repo the caller runs us from; else that folder. Always absolute.
  local probe_dir="$PWD" doc_in_repo=""
  [[ -n "$DOC" ]] && probe_dir="$(dirname "$DOC")"
  if [[ "$SCOPE" == files ]]; then
    if [[ -d "${FILES[0]}" ]]; then probe_dir="${FILES[0]}"; else probe_dir="$(dirname "${FILES[0]}")"; fi
  fi
  probe_dir="$(cd "$probe_dir" && pwd)"
  if WORKDIR="$(cd "$probe_dir" && git rev-parse --show-toplevel 2>/dev/null)"; then
    IN_GIT=1; [[ -z "$DOC" ]] || doc_in_repo=1
  elif [[ -n "$DOC" ]] && WORKDIR="$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null)"; then
    IN_GIT=1; doc_in_repo=0
  else
    IN_GIT=0; WORKDIR="$probe_dir"; [[ -z "$DOC" ]] || doc_in_repo=0
    [[ "$TYPE" != code || "$SCOPE" == files ]] || die "not inside a git repository; use --files"
  fi
  cd "$WORKDIR" || die "cannot cd to $WORKDIR"
  if [[ -n "$SINCE" && "$doc_in_repo" != 1 ]]; then
    [[ $IN_GIT -eq 1 ]] && die "--since needs the document inside the repository under review; $DOC is outside $WORKDIR"
    die "--since needs the document to be in a git repository"
  fi
  if [[ "$SCOPE" == branch && -z "$BASE" ]]; then BASE="$(default_base)" || die "cannot detect a base branch; pass --branch BASE"; fi
  if [[ -z "$RULES_FILE" && -f "$RULES_DIR/$(basename "$WORKDIR").md" ]]; then RULES_FILE="$RULES_DIR/$(basename "$WORKDIR").md"; fi

  local desc
  case "$SCOPE" in
    doc)         desc="$TYPE document $(basename "$DOC")${SINCE:+ (changes since $SINCE)}" ;;
    uncommitted) desc="uncommitted changes in $(basename "$WORKDIR")" ;;
    staged)      desc="staged changes in $(basename "$WORKDIR")" ;;
    branch)      desc="branch $(git rev-parse --abbrev-ref HEAD) vs $BASE" ;;
    last-commit) desc="the last commit ($(git log -1 --format='%h %s'))" ;;
    range)       desc="commit range $RANGE" ;;
    files)       desc="${#FILES[@]} path(s) in $(basename "$WORKDIR")" ;;
  esac

  WORK="$(mktemp -d "${TMPDIR:-/tmp}/codex-review.XXXXXX")" || die "mktemp failed"
  trap 'rm -rf "$WORK"' EXIT
  local st="$WORK/state"; mkdir -p "$st"
  capture "$st/snapshot-1.txt"
  if ! grep -q '[^[:space:]]' "$st/snapshot-1.txt"; then
    echo "codex-review: nothing to review for $desc." >&2; exit 3
  fi

  # --since frames round 1 only: the doc's plain git diff since REV (pinned to a commit). Follow-ups
  # review the round-to-round delta, like every other scope.
  local since_diff="$WORK/since.diff"
  if [[ -n "$SINCE" ]]; then
    SINCE="$(G rev-parse --verify --quiet "$SINCE^{commit}")" || die "unknown revision '$SINCE'"
    G diff "$SINCE" --no-color --no-ext-diff -- "$DOC" > "$since_diff" || die "cannot diff $DOC against $SINCE"
    if [[ ! -s "$since_diff" ]] && G ls-files --error-unmatch -- "$DOC" >/dev/null 2>&1; then
      echo "codex-review: $(basename "$DOC") has no changes since $SINCE." >&2; exit 3
    fi
    [[ -s "$since_diff" ]] || echo "(the document is new: not tracked at $SINCE)" > "$since_diff"
  fi

  local name id
  name="$(basename "${DOC:-$WORKDIR}")"; name="${name%.*}"
  name="$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-40)"
  id="$name-$TYPE-$(date +%Y%m%d-%H%M%S)-$$"

  # Round 1 runs one pass ("main"), or two independent passes at once ("contracts" and "logic").
  local names pass p pids="" pid prc any=0 got6=0 got124=0
  if [[ $PASSES -eq 2 ]]; then names="contracts logic"; else names="main"; fi
  for pass in $names; do
    p="$WORK/pass-$pass"; mkdir -p "$p"
    round1_prompt "$pass" "$st/snapshot-1.txt" "$since_diff" "$desc" > "$p/prompt.md"
  done

  local label="budget=$BUDGET"
  [[ $PASSES -eq 1 ]] || label="two passes: contracts budget=$BUDGET, logic budget=$(logic_budget "$BUDGET")"
  echo "codex-review: round 1 of $MAX_ROUNDS, $TYPE review of $desc (effort=${EFFORT:-codex default}, $label${MODEL:+, model=$MODEL})..." >&2
  for pass in $names; do
    p="$WORK/pass-$pass"
    ( run_codex "$p/prompt.md" "$p/out.json" "$p/events.jsonl" "$p/err.log"; rc=$?
      echo "$RUN_SECONDS" > "$p/secs"; exit $rc ) &
    pids="$pids $!"
  done
  for pid in $pids; do  # bash 3.2 has no `wait -n`: wait for each in turn
    wait "$pid"; prc=$?
    case $prc in 0) ;; 6) got6=1 ;; 124) got124=1 ;; *) any=1 ;; esac
  done
  if [[ $got6 -eq 1 ]]; then exit 6; elif [[ $got124 -eq 1 ]]; then exit 124; elif [[ $any -eq 1 ]]; then exit 1; fi

  local tid
  for pass in $names; do
    p="$WORK/pass-$pass"
    tid="$(jq -r 'select(.type=="thread.started") | .thread_id' "$p/events.jsonl" | head -1)"
    usage_json "$p/events.jsonl" "$tid" "$(cat "$p/secs")" | jq --arg pass "$pass" '. + {pass: $pass}' > "$p/usage.json"
  done
  if [[ $PASSES -eq 2 ]]; then
    jq -n --slurpfile c "$WORK/pass-contracts/out.json" --slurpfile l "$WORK/pass-logic/out.json" '
        { summary: "Contracts: \($c[0].summary) Logic: \($l[0].summary)", prior: [],
          findings: ([ $c[0].findings[] | . + {pass: "contracts"} ] + [ $l[0].findings[] | . + {pass: "logic"} ]) }' \
       > "$st/round-1.json"
    jq -s '{ input: (map(.input) | add), cached: (map(.cached) | add), output: (map(.output) | add),
             reasoning: (map(.reasoning) | add),
             calls: (if all(.[]; .calls != null) then (map(.calls) | add) else null end),
             seconds: (map(.seconds) | max), thread_id: (map(.thread_id) | join(",")), passes: . }' \
       "$WORK/pass-contracts/usage.json" "$WORK/pass-logic/usage.json" > "$st/usage-1.json"
    cp "$WORK/pass-contracts/events.jsonl" "$st/events-1-contracts.jsonl"
    cp "$WORK/pass-logic/events.jsonl" "$st/events-1-logic.jsonl"
  else
    cp "$WORK/pass-main/out.json" "$st/round-1.json"
    jq 'del(.pass)' "$WORK/pass-main/usage.json" > "$st/usage-1.json"
    cp "$WORK/pass-main/events.jsonl" "$st/events-1.jsonl"
  fi
  jq --argjson n 1 '[ .findings | to_entries[] | .value + { id: "R\($n)-\(.key + 1)", round: $n,
        introduced_by: "", status: (if .value.blocking then "open" else "noted" end), response: "" } ]' \
     "$st/round-1.json" > "$st/ledger.json"
  jq -n --arg type "$TYPE" --arg scope "$SCOPE" --arg doc "$DOC" --arg since "$SINCE" --arg base "$BASE" \
        --arg range "$RANGE" --arg focus "$FOCUS" --arg preset "$PRESET" --arg level "$LEVEL" \
        --arg rules "$RULES_FILE" --arg model "$MODEL" --arg effort "$EFFORT" --arg workdir "$WORKDIR" \
        --arg desc "$desc" --argjson in_git "$IN_GIT" --argjson max "$MAX_ROUNDS" --argjson budget "$BUDGET" \
        --arg sha "$(sha256 "$st/snapshot-1.txt")" --argjson full "$FULL_ROUNDS" --argjson passes "$PASSES" \
        --arg doc_in_repo "$doc_in_repo" \
        --argjson files "$(printf '%s\n' ${FILES[@]+"${FILES[@]}"} | jq -R . | jq -s 'map(select(length > 0))')" \
        --argjson refs "$(printf '%s\n' ${REFS[@]+"${REFS[@]}"} | jq -R . | jq -s 'map(select(length > 0))')" \
        '{type:$type, scope:$scope, doc:$doc, since:$since, base:$base, range:$range, files:$files, refs:$refs,
          focus:$focus, preset:$preset, level:$level, rules:$rules, model:$model, effort:$effort, workdir:$workdir,
          in_git:$in_git, desc:$desc, max_rounds:$max, planned_rounds:$max, full_rounds:$full, budget:$budget, round:1,
          passes:$passes, snapshots:{"1":$sha}}
         + (if $doc_in_repo == "" then {} else {doc_in_repo: ($doc_in_repo | tonumber)} end)' > "$st/meta.json"
  mkdir -p "$STATE_ROOT"
  mv "$st" "$STATE_ROOT/$id" || die "cannot save the review state under $STATE_ROOT"
  render "$STATE_ROOT/$id" 1
  finish_code "$STATE_ROOT/$id" 1
}

# Exit 5 when the cap is reached with blockers open.
finish_code() {
  local dir="$1" n="$2"
  if [[ $n -ge $(jq -r .max_rounds "$dir/meta.json") ]] && jq -e 'any(.[]; .blocking and .status=="open")' "$dir/ledger.json" >/dev/null; then
    echo "codex-review: round cap reached with blockers open; report the verdict as it stands." >&2
    case "$(jq -r .scope "$dir/meta.json")" in
      last-commit|range) ;;
      *) echo "codex-review: only the user can extend the cap. If they ask for another round, fold the fixes in and run: codex-review again $(basename "$dir") --response FILE --extra-rounds 1 (an extra round verifies the fixes only)." >&2 ;;
    esac
    exit 5
  fi
  exit 0
}

load_meta() {  # sets the globals start_review sets, from meta.json
  local m="$1/meta.json"
  [[ -f "$m" ]] || die "no review state in $1"
  TYPE=$(jq -r .type "$m"); SCOPE=$(jq -r .scope "$m"); DOC=$(jq -r .doc "$m"); SINCE=$(jq -r .since "$m")
  BASE=$(jq -r .base "$m"); RANGE=$(jq -r .range "$m"); FOCUS=$(jq -r .focus "$m"); PRESET=$(jq -r .preset "$m")
  LEVEL=$(jq -r .level "$m"); RULES_FILE=$(jq -r .rules "$m"); MODEL=$(jq -r .model "$m"); EFFORT=$(jq -r .effort "$m")
  WORKDIR=$(jq -r .workdir "$m"); IN_GIT=$(jq -r .in_git "$m"); MAX_ROUNDS=$(jq -r .max_rounds "$m")
  BUDGET=$(jq -r '.budget // 6' "$m"); PLANNED_ROUNDS=$(jq -r '.planned_rounds // .max_rounds' "$m")
  FILES=(); while IFS= read -r f; do [[ -n "$f" ]] && FILES+=("$f"); done < <(jq -r '.files[]' "$m")
  REFS=(); while IFS= read -r f; do [[ -n "$f" ]] && REFS+=("$f"); done < <(jq -r '(.refs // [])[]' "$m")
}

resolve_id() {
  local id="${1%/}"
  if [[ -d "$id" && -f "$id/meta.json" ]]; then echo "$(abspath "$id")"; return; fi
  [[ -d "$STATE_ROOT/$id" ]] || die "no review '$id' under $STATE_ROOT (run \`codex-review status\` to list them)"
  echo "$STATE_ROOT/$id"
}

again_review() {
  [[ $# -ge 1 ]] || die "usage: codex-review again ID --response FILE [--extra-rounds N]"
  local dir response="" extra_rounds=""; dir="$(resolve_id "$1")"; shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --response) [[ $# -ge 2 ]] || die "--response needs a file"; response="$2"; shift 2 ;;
      --extra-rounds) [[ $# -ge 2 ]] || die "--extra-rounds needs a number"; extra_rounds="$2"; shift 2 ;;
      *) die "unknown argument '$1'" ;;
    esac
  done
  [[ -n "$response" && -f "$response" ]] || die "again needs --response FILE (one line per ledger item: 'R1-2: fixed: ...')"
  if [[ -n "$extra_rounds" ]] && ! [[ "$extra_rounds" =~ ^[1-9][0-9]*$ ]]; then die "--extra-rounds must be a positive number"; fi
  need_tools; need_codex; check_timeout
  load_meta "$dir"
  local prev n; prev=$(jq -r .round "$dir/meta.json"); n=$((prev + 1))
  if [[ -n "$extra_rounds" ]]; then
    [[ "$SCOPE" != last-commit && "$SCOPE" != range ]] || die "a fixed target is single-round; start a --branch or --uncommitted review instead"
    MAX_ROUNDS=$((MAX_ROUNDS + extra_rounds))  # saved with the round, so a failed round keeps the old cap
  fi
  if [[ $prev -ge $MAX_ROUNDS ]]; then
    echo "codex-review: this review already used its $MAX_ROUNDS round(s); its verdict stands." >&2
    [[ "$SCOPE" == last-commit || "$SCOPE" == range ]] && echo "codex-review: a fixed target is single-round; start a --branch or --uncommitted review instead." >&2
    finish_code "$dir" "$prev"
  fi
  cd "$WORKDIR" || die "cannot cd to $WORKDIR"

  WORK="$(mktemp -d "${TMPDIR:-/tmp}/codex-review.XXXXXX")" || die "mktemp failed"
  trap 'rm -rf "$WORK"' EXIT

  # The host's responses, parsed against the ledger.
  local resp="$WORK/responses.json"
  jq -R -n '[ inputs
      | capture("^[\\s*-]*\\**(?<id>R[0-9]+-[0-9]+)\\**\\s*[:-]?\\s*(?<kind>fixed|declined|deferred)\\b\\s*[:-]?\\s*(?<note>.*)$"; "i")?
      | .kind |= ascii_downcase ]' "$response" > "$resp"
  jq -r --slurpfile led "$dir/ledger.json" '.[] | select(.id as $i | ($led[0] | map(.id) | index($i)) == null) | .id' "$resp" \
    | while IFS= read -r bad; do warn "response names an unknown finding '$bad'; ignored"; done
  local ledger="$WORK/ledger.json"
  jq --slurpfile r "$resp" 'map(. as $f | ($r[0] | map(select(.id == $f.id)) | last) as $x
       | if $x then .response = "\($x.kind): \($x.note)" else . end)' "$dir/ledger.json" > "$ledger"

  # Capture the target again; refuse when nothing changed and nothing was declined or deferred.
  local snap="$WORK/snapshot-$n.txt" prevsnap="$dir/snapshot-$prev.txt"
  capture "$snap"
  if cmp -s "$snap" "$prevsnap" && ! jq -e 'any(.[]; .kind == "declined" or .kind == "deferred")' "$resp" >/dev/null; then
    echo "codex-review: nothing changed since round $prev and no finding was declined or deferred." >&2
    [[ "$SCOPE" == staged ]] && echo "codex-review: this is a --staged review; stage the fixes first." >&2
    exit 3
  fi
  local delta="$WORK/delta.diff"
  diff -u --label "round-$prev" --label "round-$n" "$prevsnap" "$snap" > "$delta"
  [[ -s "$delta" ]] || echo "(no change to the target; the author declined or deferred findings)" > "$delta"

  local items="$WORK/ledger-items.md"
  jq -r "$JQ_CHAIN"'. as $all | .[] | select(.status == "open" or (.response != "" and .status != "resolved" and .status != "accepted" and .status != "tradeoff"))
         | chain($all) as $c
         | "- **\(.id)** (\(if .blocking then "BLOCKING" else "non-blocking" end), \(.severity)) [`\(.location)`]: \(.problem)\n  - Suggested fix: \(.fix)\(if (.related // "") != "" then "\n  - Keep consistent: \(.related)" else "" end)\(if .last_check then "\n  - Last check, round \(.last_check.round) (\(.last_check.status)): \(.last_check.note)" else "" end)\(if ($c | length) > 0 then "\n  - Fix history: a fix caused this blocker (\(([.id] + $c) | join(" <- "))). Patching the newest symptom tends to cause the next one: if you suggest a fix, prefer reworking that area at its root, stating a limit, or cutting scope." else "" end)\n  - Author: \(if .response == "" then "(no response)" else .response end)"' "$ledger" > "$items"
  local sent; sent="$(jq -c '[ .[] | select(.status == "open" or (.response != "" and .status != "resolved" and .status != "accepted" and .status != "tradeoff")) | .id ]' "$ledger")"

  # A full round re-reviews the whole target with round 1's budget, and is told what is already settled.
  # An extra round (past the planned cap, only on request) is never full: it verifies this round's fixes.
  local kind full=0 extra=0 budget=$FOLLOWUP_BUDGET label="follow-up" round_prompt="followup.md" i
  kind="$(round_kind_in "$dir/meta.json" "$n")"
  case "$kind" in
    full)  full=1; budget=$BUDGET; label="full review"; round_prompt="full.md" ;;
    extra) extra=1; label="extra round: verifies the fixes"; round_prompt="extra.md" ;;
  esac
  local fixed_ids; fixed_ids="$(jq -c '[ .[] | select(.kind == "fixed") | .id ] | unique' "$resp")"

  local prompt="$WORK/prompt.md"
  INLINE_LEFT=$INLINE_LIMIT
  {
    common_prompt
    echo
    sed -e "s/{{ROUND}}/$n/g" -e "s/{{MAX_ROUNDS}}/$MAX_ROUNDS/g" -e "s/{{PLANNED_ROUNDS}}/$PLANNED_ROUNDS/g" "$PROMPTS/$round_prompt"
    echo
    echo "# The ledger"
    echo
    if [[ -s "$items" ]]; then cat "$items"; else echo "(no open findings)"; fi
    if [[ $full -eq 1 ]]; then
      echo
      echo "# Already settled (never report these again)"
      echo
      jq -r --argjson sent "$sent" '[ .[] | select(.status != "tradeoff" and (.id as $i | $sent | index($i) | not)) ]
        | if length == 0 then "(none)" else .[] | "- **\(.id)** (\(.status)) [`\(.location)`]: \(.problem)" end' "$ledger"
    fi
    if jq -e 'any(.[]; .status == "tradeoff")' "$ledger" >/dev/null; then
      echo
      echo "# Decided trade-offs (the user's final decision)"
      echo
      echo "The user weighed each of these against the author's position and accepted the trade-off. They are closed."
      echo "Never report them again, in any wording, blocking or not, and never report a finding whose fix would undo"
      echo "one of these decisions."
      echo
      jq -r '.[] | select(.status == "tradeoff") | "- **\(.id)** [`\(.location)`]: \(.problem)\n  - Decision: \(.decision.reason)"' "$ledger"
    fi
    echo
    echo "# What to review"
    echo
    echo "Target: $(jq -r .desc "$dir/meta.json")"
    echo "Repository root (your working directory): $WORKDIR"
    if [[ $full -eq 1 ]]; then
      local refs; refs="$(referenced_files "$snap")"
      if [[ -n "$refs" ]]; then
        echo; echo "Files the target names (read only what you need to check a claim):"; echo "$refs" | sed 's/^/- /'
      fi
    fi
    echo
    emit_block delta "$delta"
    echo
    emit_block current_version "$snap"
    if [[ $full -eq 1 ]]; then
      for i in ${REFS[@]+"${!REFS[@]}"}; do
        [[ -f "${REFS[$i]}" ]] || continue
        echo; echo "Reference (context only, not under review): ${REFS[$i]}"
        emit_block reference "${REFS[$i]}"
      done
    else
      # Not inlined: a fix's "Keep consistent" places may sit in a reference, so name where they are.
      local listed=0
      for i in ${REFS[@]+"${!REFS[@]}"}; do
        [[ $listed -eq 1 ]] || { echo; echo "References (not inlined; read only the parts you need to verify a fix):"; listed=1; }
        echo "- ${REFS[$i]}"
      done
    fi
    limits_prompt "$budget" "$MAX_NONBLOCKING"
  } > "$prompt"

  echo "codex-review: round $n of $MAX_ROUNDS ($label), $(jq length <<<"$sent") ledger item(s) (effort=${EFFORT:-codex default}, budget=$budget)..." >&2
  run_codex "$prompt" "$WORK/out.json" "$WORK/events.jsonl" "$WORK/err.log"; local rc=$?
  [[ $rc -eq 0 ]] || exit "$rc"

  # Apply: an item's status changes only through a single, valid prior entry for an item we sent.
  local tid; tid="$(jq -r 'select(.type=="thread.started") | .thread_id' "$WORK/events.jsonl" | head -1)"
  jq --argjson sent "$sent" '
      [ .prior[] | select(.id as $i | $sent | index($i)) ] | group_by(.id)
      | map(select(length == 1) | .[0]) | map({ (.id): { status, note } }) | add // {}' "$WORK/out.json" > "$WORK/status.json"
  jq -r '.prior | map(.id) | group_by(.) | map(select(length > 1) | .[0]) | .[]' "$WORK/out.json" 2>/dev/null \
    | while IFS= read -r d; do warn "Codex reported $d more than once; it stays open"; done
  # Codex's note is kept as the item's last check, so the next round sees what was still wrong.
  # In an extra round, a new blocker counts only when one of this round's fixes caused it.
  jq --argjson n "$n" --argjson extra "$extra" --argjson fixed "$fixed_ids" \
     --slurpfile st "$WORK/status.json" --slurpfile out "$WORK/out.json" '
      (map(.id)) as $ids
      | map(($st[0][.id]) as $p
            | if $p == null then .
              else .last_check = { round: $n, status: $p.status, note: $p.note }
                | .open_checks = (if $p.status == "open" then (.open_checks // 0) + 1 else (.open_checks // 0) end)
                | if $p.status == "open" then .status = (if .blocking then "open" else "noted" end)
                  elif $p.status == "accepted" and ((.response | test("^(declined|deferred)")) | not) then .
                  else .status = $p.status end
              end)
      + [ $out[0].findings | to_entries[]
          | (.value.introduced_by as $x | if ($ids | index($x)) then $x else "" end) as $by
          | ($extra == 1 and .value.blocking and (($fixed | index($by)) | not)) as $oos
          | .value + { id: "R\($n)-\(.key + 1)", round: $n, introduced_by: $by,
                       blocking: (.value.blocking and ($oos | not)),
                       status: (if .value.blocking and ($oos | not) then "open" else "noted" end), response: "" }
          + (if $oos then { out_of_scope: true } else {} end) ]' \
     "$ledger" > "$WORK/ledger.next.json"

  cp "$WORK/out.json" "$dir/round-$n.json.tmp"
  cp "$WORK/events.jsonl" "$dir/events-$n.jsonl.tmp"
  usage_json "$WORK/events.jsonl" "$tid" "$RUN_SECONDS" > "$dir/usage-$n.json.tmp"
  cp "$snap" "$dir/snapshot-$n.txt.tmp"
  cp "$WORK/ledger.next.json" "$dir/ledger.json.tmp"
  jq --argjson n "$n" --arg sha "$(sha256 "$snap")" --argjson max "$MAX_ROUNDS" --argjson planned "$PLANNED_ROUNDS" \
     '.round = $n | .snapshots[($n|tostring)] = $sha | .max_rounds = $max | .planned_rounds = $planned' \
     "$dir/meta.json" > "$dir/meta.json.tmp"
  local f
  for f in round-$n.json events-$n.jsonl usage-$n.json snapshot-$n.txt ledger.json meta.json; do mv "$dir/$f.tmp" "$dir/$f"; done
  render "$dir" "$n"
  finish_code "$dir" "$n"
}

# decide ID FINDING --reason TEXT — the user accepts a finding as a trade-off. No Codex run.
decide_review() {
  [[ $# -ge 2 ]] || die "usage: codex-review decide ID FINDING --reason TEXT"
  local dir fid="$2" reason=""; dir="$(resolve_id "$1")"; shift 2
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --reason) [[ $# -ge 2 ]] || die "--reason needs text"; reason="$2"; shift 2 ;;
      *) die "unknown argument '$1'" ;;
    esac
  done
  [[ -n "${reason// /}" ]] || die "decide needs --reason TEXT: the user's reason for accepting the trade-off"
  need_tools
  local led="$dir/ledger.json" st
  st="$(jq -r --arg id "$fid" '[.[] | select(.id == $id) | .status] | first // ""' "$led")"
  [[ -n "$st" ]] || die "no finding '$fid' in review $(basename "$dir")"
  case "$st" in
    open|noted) ;;
    tradeoff) die "$fid is already an accepted trade-off" ;;
    *) die "$fid is already $st; only an open or noted finding can be decided" ;;
  esac
  local round; round=$(jq -r .round "$dir/meta.json")
  jq --arg id "$fid" --arg reason "$reason" --argjson r "$round" \
     'map(if .id == $id then .status = "tradeoff" | .decision = { round: $r, reason: $reason } else . end)' \
     "$led" > "$led.tmp" && mv "$led.tmp" "$led" || die "cannot update $led"
  echo "codex-review: $fid recorded as an accepted trade-off. Later rounds are told never to raise it again."
  echo "VERDICT: $(jq -r 'if any(.[]; .blocking and .status=="open") then "REQUEST_CHANGES" else "APPROVE" end' "$led")"
  echo "OPEN_BLOCKERS: $(jq -r '[.[] | select(.blocking and .status=="open") | .id] | if length == 0 then "none" else join(",") end' "$led")"
  echo "REVIEW_ID: $(basename "$dir")"
}

status_review() {
  need_tools
  if [[ $# -eq 0 ]]; then
    [[ -d "$STATE_ROOT" ]] || { echo "No reviews under $STATE_ROOT."; exit 0; }
    local d
    for d in $(ls -1t "$STATE_ROOT" 2>/dev/null | head -15); do
      [[ -f "$STATE_ROOT/$d/meta.json" ]] || continue
      printf '%s  round %s/%s  %s  %s\n' "$d" "$(jq -r .round "$STATE_ROOT/$d/meta.json")" \
        "$(jq -r .max_rounds "$STATE_ROOT/$d/meta.json")" \
        "$(jq -r 'if any(.[]; .blocking and .status=="open") then "REQUEST_CHANGES" else "APPROVE" end' "$STATE_ROOT/$d/ledger.json")" \
        "$(jq -r .desc "$STATE_ROOT/$d/meta.json")"
    done
    exit 0
  fi
  local dir; dir="$(resolve_id "$1")"
  load_meta "$dir"
  local n; n=$(jq -r .round "$dir/meta.json")
  echo "Review $(basename "$dir"): $(jq -r .desc "$dir/meta.json")"
  echo
  printf '%-6s %-16s %-9s %-7s %-10s %-10s %-8s %-9s %-6s %s\n' round kind new_block input cached uncached output reasoning calls time
  local i
  for ((i = 1; i <= n; i++)); do
    local kind; kind="$(round_kind_in "$dir/meta.json" "$i")"
    [[ $i -eq 1 && $(jq -r '.passes // 1' "$dir/meta.json") -eq 2 ]] && kind="full (2 passes)"
    jq -r --argjson i "$i" --arg kind "$kind" --slurpfile led "$dir/ledger.json" '
      "\($i)|\($kind)|\([$led[0][] | select(.round == $i and .blocking)] | length)|\(.input)|\(.cached)|\(.input - .cached)|\(.output)|\(.reasoning)|\(.calls // "n/a")|\(.seconds)s"' \
      "$dir/usage-$i.json" | awk -F'|' '{ printf "%-6s %-16s %-9s %-7s %-10s %-10s %-8s %-9s %-6s %s\n", $1, $2, $3, $4, $5, $6, $7, $8, $9, $10 }'
  done
  jq -s -r '"total  -          -         \(map(.input)|add)  \(map(.cached)|add)  \(map(.input - .cached)|add)  \(map(.output)|add)  \(if all(.[]; .calls != null) then (map(.calls)|add) else "n/a" end)  \(map(.seconds)|add)s   (reasoning \(map(.reasoning)|add))"' "$dir"/usage-*.json
  echo
  echo "VERDICT: $(jq -r 'if any(.[]; .blocking and .status=="open") then "REQUEST_CHANGES" else "APPROVE" end' "$dir/ledger.json")"
  echo "OPEN_BLOCKERS: $(jq -r '[.[] | select(.blocking and .status=="open") | .id] | if length == 0 then "none" else join(",") end' "$dir/ledger.json")"
  echo "DISPUTED: $(jq -r "$JQ_DISPUTED"'[.[] | select(disputed) | .id] | if length == 0 then "none" else join(",") end' "$dir/ledger.json")"
  echo "TRADEOFFS: $(jq -r '[.[] | select(.status == "tradeoff") | .id] | if length == 0 then "none" else join(",") end' "$dir/ledger.json")"
  echo "NON_BLOCKING: $(jq -r '[.[] | select(.blocking | not) | .id] | if length == 0 then "none" else join(",") end' "$dir/ledger.json")"
  # Has the target moved since the last reviewed round?
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/codex-review.XXXXXX")" || exit 0
  trap 'rm -rf "$WORK"' EXIT
  if (cd "$WORKDIR" 2>/dev/null && capture "$WORK/now.txt") 2>/dev/null; then
    if [[ "$(sha256 "$WORK/now.txt")" != "$(jq -r ".snapshots[\"$n\"]" "$dir/meta.json")" ]]; then
      echo "NOTE: the target has changed since round $n was reviewed; that verdict is for snapshot $(jq -r ".snapshots[\"$n\"]" "$dir/meta.json" | cut -c1-12)."
    fi
  else
    echo "NOTE: could not capture the target again, so whether it changed since round $n is unknown."
  fi
}

# --- main ---------------------------------------------------------------------------------

[[ $# -ge 1 ]] || usage
CMD="$1"; shift
case "$CMD" in
  plan|design|code) start_review "$CMD" "$@" ;;
  again)            again_review "$@" ;;
  status)           status_review "$@" ;;
  decide)           decide_review "$@" ;;
  -h|--help|help)   usage ;;
  *)                die "unknown command '$CMD' (plan|design|code|again|status|decide)" ;;
esac
