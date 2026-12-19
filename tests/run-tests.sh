#!/usr/bin/env bash
# shellcheck disable=SC2164,SC2120  # tests cd into throwaway repos; args_of defaults to call 1
# Tests for scripts/codex-review.sh against tests/mock-codex. Needs git and jq; no network.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../scripts/codex-review.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/codex-review-tests.XXXXXX")"
trap 'rm -rf "$T"' EXIT

export CODEX_BIN="$HERE/mock-codex"
export CODEX_REVIEW_DIR="$T/state"
export CODEX_REVIEW_RULES_DIR="$T/rules"
export CODEX_HOME="$T/codex-home"
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1; : > "$T/gitconfig"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset MOCK_MODE MOCK_ANSWERS CODEX_REVIEW_TIMEOUT 2>/dev/null || true

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "FAIL $1"; [[ -n "${2:-}" ]] && echo "$2" | sed 's/^/     /'; }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name" "${OUT:-}"; fi; }

# run [args...]: runs the script with a fresh mock state; sets OUT and RC.
run() {
  export MOCK_STATE="$T/mock-$RANDOM$RANDOM"
  OUT="$("$SCRIPT" "$@" 2>&1)"; RC=$?
}
# again: like run, but keeps the mock state's call counter (for MOCK_ANSWERS numbering).
run_more() { OUT="$("$SCRIPT" "$@" 2>&1)"; RC=$?; }
review_id() { sed -n 's/^REVIEW_ID: //p' <<<"$OUT" | tail -1; }
answers() {  # answers DIR JSON... — answer-1.json, answer-2.json, ...
  local d="$1" i=1; shift; mkdir -p "$d"
  for j in "$@"; do printf '%s\n' "$j" > "$d/answer-$i.json"; i=$((i + 1)); done
  export MOCK_ANSWERS="$d"
}
finding() {  # finding BLOCKING [INTRODUCED_BY [RELATED]]
  printf '{"severity":"high","blocking":%s,"origin":"%s","introduced_by":"%s","location":"a.txt:1","problem":"p","failure_scenario":"f","fix":"x","related":"%s","confidence":"high"}' \
    "$1" "$([[ -n "${2:-}" ]] && echo introduced_by_fix || echo new_area)" "${2:-}" "${3:-}"
}
new_repo() {
  local d="$T/repo-$RANDOM$RANDOM"; mkdir -p "$d"
  (cd "$d" && git init -q -b main && echo one > a.txt && git add a.txt && git commit -qm init)
  echo "$d"
}
prompt_of() { cat "$MOCK_STATE/prompt-${1:-1}"; }
prompt_of_pass() {  # prompt_of_pass NAME — the prompt of a two-pass round's NAME pass
  local f; for f in "$MOCK_STATE"/prompt-*; do grep -qx "# Pass: $1" "$f" && { cat "$f"; return; }; done; return 1
}
args_of() { cat "$MOCK_STATE/args-${1:-1}"; }
calls_of() {  # calls_of — how many Codex calls the mock has seen in this mock state
  set -- "$MOCK_STATE"/call-*; if [[ -e "$1" ]]; then echo $#; else echo 0; fi
}

# --- usage -------------------------------------------------------------------------------

run;                       check "no args is a usage error" test "$RC" -eq 2
run bogus;                 check "unknown command is a usage error" test "$RC" -eq 2
run plan;                  check "plan without --doc is refused" test "$RC" -eq 2
run code --preset design;  check "--preset design points to api" grep -q 'preset api' <<<"$OUT"
run code --full-rounds 1,x; check "a bad --full-rounds is a usage error" test "$RC" -eq 2
run code --full-rounds 0;  check "--full-rounds 0 is a usage error" test "$RC" -eq 2
run code --passes 3;       check "--passes 3 is a usage error" test "$RC" -eq 2

# --- plan outside git; review section stripped; work dir ----------------------------------

P="$T/outside/plan.md"; mkdir -p "$T/outside"
printf '# Plan\n\nDo the thing.\n\n## Plan reviews\n\n- Codex round 1: SECRET-REVIEW-TEXT\n\n### details\nmore\n' > "$P"
unset MOCK_ANSWERS
cd "$T/outside"
run plan --doc "$P" --passes 1
check "plan outside git succeeds" test "$RC" -eq 0
check "no findings is APPROVE" grep -q '^VERDICT: APPROVE' <<<"$OUT"
check "outside git passes --skip-git-repo-check" grep -qx -- '--skip-git-repo-check' <(args_of)
check "the review section is stripped" bash -c '! grep -q SECRET-REVIEW-TEXT "$1" && grep -q "Do the thing" "$1"' _ "$MOCK_STATE/prompt-1"
check "web search off and read-only" bash -c 'grep -qx "web_search=\"disabled\"" "$1" && grep -qx read-only "$1"' _ "$MOCK_STATE/args-1"
check "effort is left to Codex's config by default" bash -c '! grep -q model_reasoning_effort "$1"' _ "$MOCK_STATE/args-1"
run plan --doc "$P" --effort HIGH --passes 1
check "--effort is passed to Codex" grep -qx 'model_reasoning_effort=high' <(args_of)
check "round-1 budget is 6" grep -q 'at most 6 shell commands' <(prompt_of)
check "round cap defaults to 5" grep -q 'round 1 of 5,' <<<"$OUT"
run plan --doc "$P"
check "plan reviews default to one pass and full rounds [1,3]" \
  test "$(jq -c '[.passes, .full_rounds]' "$CODEX_REVIEW_DIR/$(review_id)/meta.json")" = '[1,[1,3]]'

(unset TMPDIR CODEX_REVIEW_DIR; export MOCK_STATE="$T/mock-tmpdir"; out="$("$SCRIPT" plan --doc "$P" 2>&1)"; rc=$?
 id="$(sed -n 's/^REVIEW_ID: //p' <<<"$out")"; [[ -n "$id" ]] && rm -rf "/tmp/codex-reviews/$id"; [[ $rc -eq 0 && "$out" == *"SAVED: /tmp/codex-reviews/"* ]])
check "TMPDIR and CODEX_REVIEW_DIR unset fall back to /tmp" test $? -eq 0
cd "$HERE"

# A plan outside any repo is reviewed against the repo it is run from: rules and named files included.
R="$(new_repo)"; mkdir -p "$T/rules"; echo "CALLER-REPO-RULE" > "$T/rules/$(basename "$R").md"
printf '# Plan\n\nChange `a.txt`.\n' > "$T/outside/named.md"
cd "$R"
run plan --doc "$T/outside/named.md" --passes 1; ID="$(review_id)"
check "a plan outside git run from a repo uses that repo" \
  test "$(jq -c '[.in_git, .doc_in_repo, .workdir]' "$CODEX_REVIEW_DIR/$ID/meta.json")" = "[1,0,\"$(git -C "$R" rev-parse --show-toplevel)\"]"
check "... with its rules and the files the plan names" bash -c 'grep -q CALLER-REPO-RULE "$1" && grep -qx -- "- a.txt" "$1" && ! grep -qx -- --skip-git-repo-check "$2"' _ "$MOCK_STATE/prompt-1" "$MOCK_STATE/args-1"
printf '# D\n' > "$T/outside/d.md"
run design --doc "$T/outside/d.md" --since HEAD
check "design --since on a doc outside the repo is refused" bash -c '[[ $1 -eq 2 && $2 == *"is outside"* ]]' _ "$RC" "$OUT"
rm -f "$T/rules/$(basename "$R").md"
cd "$HERE"

# --- design --------------------------------------------------------------------------------

R="$(new_repo)"
printf '<html>mock</html>\n' > "$R/mock.dc.html"; printf '# Handoff\n' > "$R/HANDOFF.md"
run design --doc "$R/mock.dc.html";                 check "design refuses an .html doc" test "$RC" -eq 2
run design --doc "$R/HANDOFF.md" --ref "$R/mock.dc.html"; check "design refuses an .html --ref" test "$RC" -eq 2
(cd "$R" && printf '# Design\n\nv1\n' > design.md && git add design.md && git commit -qm d && printf '# Design\n\nv2 CHANGED\n' > design.md)
run design --doc "$R/design.md" --since HEAD --passes 1
check "design --since succeeds" test "$RC" -eq 0
check "--since adds the change under review" bash -c 'grep -q "<change_under_review>" "$1" && grep -q "^+v2 CHANGED" "$1"' _ "$MOCK_STATE/prompt-1"
check "design uses the design prompt" grep -q 'Review type: design document' <(prompt_of)
run plan --doc "$R/design.md" --since HEAD;         check "--since is refused for plan" test "$RC" -eq 2

# --- rules: user-level only, never from the checkout ----------------------------------------

mkdir -p "$T/rules"; echo "USER-LEVEL-RULE" > "$T/rules/$(basename "$R").md"
echo "CHECKOUT-RULE" > "$R/.codex-review.md"
run code --files "$R/a.txt"
check "user-level rules are included" grep -q USER-LEVEL-RULE <(prompt_of)
check "rules in the checkout are not" bash -c '! grep -q CHECKOUT-RULE <(grep -v "codex-review.md" "$1")' _ "$MOCK_STATE/prompt-1"
rm -f "$T/rules/$(basename "$R").md" "$R/.codex-review.md"
mkdir -p "$R/newdir"; echo UNTRACKED-CONTENT > "$R/newdir/n.txt"
run code --files "$R/newdir"
check "--files on a directory includes untracked files" grep -q UNTRACKED-CONTENT <(prompt_of)

# --- code snapshots ------------------------------------------------------------------------

R="$(new_repo)"
(cd "$R" && echo STAGED > a.txt && git add a.txt && echo UNSTAGED > a.txt)
OUT="$(cd "$R" && MOCK_STATE="$T/mock-staged" "$SCRIPT" code --staged 2>&1)"; RC=$?
ID="$(review_id)"
check "staged snapshot has the staged text only" bash -c 'grep -q "^+STAGED" "$1" && ! grep -q UNSTAGED "$1"' _ "$CODEX_REVIEW_DIR/$ID/snapshot-1.txt"

R="$(mktemp -d "$T/unborn.XXXX")"
(cd "$R" && git init -q -b main && echo FIRST > f.txt && git add f.txt && echo SECOND >> f.txt)
OUT="$(cd "$R" && MOCK_STATE="$T/mock-unborn" "$SCRIPT" code 2>&1)"; RC=$?; ID="$(review_id)"
check "unborn HEAD: review runs" test "$RC" -eq 0
check "unborn HEAD: staged and unstaged both captured" bash -c 'grep -q "^+FIRST" "$1" && grep -q "^+SECOND" "$1"' _ "$CODEX_REVIEW_DIR/$ID/snapshot-1.txt"

R="$(new_repo)"
(cd "$R" && echo two >> a.txt && printf '\x00\x01\x02binary' > img.bin)
idx_before="$(cd "$R" && shasum .git/index)"; touch "$R/a.txt"
OUT="$(cd "$R" && MOCK_STATE="$T/mock-bin" "$SCRIPT" code 2>&1)"; RC=$?; ID="$(review_id)"
SNAP="$CODEX_REVIEW_DIR/$ID/snapshot-1.txt"
check "binary untracked file appears as path and hash" grep -q 'new file: img.bin (binary, .* sha256 ' "$SNAP"
check "text change sits next to it" grep -q '^+two' "$SNAP"
check ".git/index untouched by a stat-only change" test "$idx_before" == "$(cd "$R" && shasum .git/index)"
check "changed files are named for the reviewer" grep -q '^- a.txt' "$T/mock-bin/prompt-1"

# A staged change hidden by a working copy restored to HEAD is still reviewed.
R="$(new_repo)"
(cd "$R" && echo STAGED-ONLY > a.txt && git add a.txt && echo one > a.txt)
OUT="$(cd "$R" && MOCK_STATE="$T/mock-hidden" "$SCRIPT" code 2>&1)"; RC=$?; ID="$(review_id)"
check "a staged change under a restored working copy is captured" grep -q '^+STAGED-ONLY' "$CODEX_REVIEW_DIR/$ID/snapshot-1.txt"

# Relative --files from a subdirectory resolves against the caller's directory.
R="$(new_repo)"; mkdir -p "$R/src"; echo SUBDIR-FILE > "$R/src/app.ts"
OUT="$(cd "$R/src" && MOCK_STATE="$T/mock-rel" "$SCRIPT" code --files app.ts 2>&1)"; RC=$?
check "relative --files resolves from the caller's directory" grep -q SUBDIR-FILE "$T/mock-rel/prompt-1"

# Untracked symlinks are shown as links, not followed.
echo SECRET-TARGET > "$T/outside-secret"; ln -s "$T/outside-secret" "$R/link"
OUT="$(cd "$R" && MOCK_STATE="$T/mock-link" "$SCRIPT" code 2>&1)"; RC=$?
check "symlinks are shown as links" bash -c 'grep -q "link (symlink -> " "$1" && ! grep -q SECRET-TARGET "$1"' _ "$T/mock-link/prompt-1"

# More than 200 files is refused, not truncated.
mkdir -p "$R/many"; for i in $(seq 1 201); do echo "$i" > "$R/many/f$i.txt"; done
run code --files "$R/many"
check "a --files scope over 200 files is refused" bash -c '[[ $1 -eq 2 ]] && grep -q "over 200" <<<"$2"' _ "$RC" "$OUT"

# --since: no change exits 3; a real change is framed for round 1 and pinned to a commit.
R="$(new_repo)"
(cd "$R" && printf '# D\n\nbody\n' > d.md && git add d.md && git commit -qm d && printf '# D\n\nbody\n\n## Review log\n\n- round 1\n' > d.md)
(cd "$R" && git stash -q)
run design --doc "$R/d.md" --since HEAD
check "--since with no change exits 3" test "$RC" -eq 3
(cd "$R" && git stash pop -q && printf '# D\n\nbody\n\nnew paragraph\n\n## Review log\n\n- round 1\n' > d.md)
run design --doc "$R/d.md" --since HEAD --passes 1
check "--since sees a real change next to a review log" grep -q '^+new paragraph' <(prompt_of)
check "--since is pinned to a commit" grep -q '"since": "[0-9a-f]\{40\}"' "$CODEX_REVIEW_DIR/$(review_id)/meta.json"

# --- the loop: verdicts, ledger, again ----------------------------------------------------

R="$(new_repo)"
cd "$R" && echo change >> a.txt
answers "$T/ans-loop" \
  "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true),$(finding false)]}" \
  '{"summary":"s","prior":[{"id":"R1-1","status":"open","note":"still wrong"}],"findings":[]}' \
  '{"summary":"s","prior":[{"id":"R1-1","status":"resolved","note":"ok"}],"findings":[]}'
run code --max-rounds 3
ID="$(review_id)"
check "a blocking finding is REQUEST_CHANGES" grep -q '^VERDICT: REQUEST_CHANGES' <<<"$OUT"
check "open blockers are listed" grep -q '^OPEN_BLOCKERS: R1-1$' <<<"$OUT"
check "round 1 of 3 exits 0" test "$RC" -eq 0
check "tokens are reported" grep -q '^TOKENS: round input=1000 cached=600 output=50 reasoning=10 calls=2' <<<"$OUT"
check "full rounds default to 1 and 3" test "$(jq -c .full_rounds "$CODEX_REVIEW_DIR/$ID/meta.json")" = '[1,3]'
check "round 1 says the next round is a follow-up" grep -q '^NEXT_ROUND: follow-up$' <<<"$OUT"

echo "R1-1: fixed: changed it" > "$T/resp1"
run_more again "$ID" --response "$T/resp1"
check "again on an unchanged target with only 'fixed' exits 3" test "$RC" -eq 3

echo more >> a.txt
run_more again "$ID" --response "$T/resp1"
check "a 'fixed' claim stays open when Codex says open" grep -q '^OPEN_BLOCKERS: R1-1$' <<<"$OUT"
check "follow-up budget is 3" grep -q 'at most 3 shell commands' <(prompt_of 2)
check "follow-up sends the ledger with the response" grep -q 'Author: fixed: changed it' <(prompt_of 2)
check "follow-up sends the delta" grep -q '^+more' <(prompt_of 2)
check "follow-up never resumes" bash -c '! grep -qx resume "$1"' _ "$MOCK_STATE/args-2"
check "round 2 is a plain follow-up" grep -q '^# This is a follow-up round' <(prompt_of 2)
check "round 2 says the next round is full" grep -q '^NEXT_ROUND: full$' <<<"$OUT"

echo "R1-1: declined: out of scope" > "$T/resp2"
run_more again "$ID" --response "$T/resp2"
check "a decline may run on an unchanged target" test "$RC" -eq 0
check "resolved blocker gives APPROVE" grep -q '^VERDICT: APPROVE' <<<"$OUT"
check "round 3 is a full review" grep -q '^# This is a full-review round' <(prompt_of 3)
check "a full round gets round 1's budget" grep -q 'at most 6 shell commands' <(prompt_of 3)
check "a full round still sends the open ledger" grep -q 'Author: declined: out of scope' <(prompt_of 3)
check "a full round lists settled findings" grep -q '^- \*\*R1-2\*\* (noted)' <(prompt_of 3)
check "a full round inlines the whole target" bash -c 'grep -q "<current_version>" "$1" && grep -q "^+more" "$1"' _ "$MOCK_STATE/prompt-3"
check "a full round is marked in the report" grep -q '^# Codex code review, round 3 of 3 (full review)' <<<"$OUT"
check "the last round has no next round" grep -q '^NEXT_ROUND: none$' <<<"$OUT"
run_more again "$ID" --response "$T/resp2"
check "again after the cap (approved) exits 0 and runs nothing" bash -c '[[ $1 -eq 0 && $2 == *"verdict stands"* ]]' _ "$RC" "$OUT"
run_more status "$ID"
check "status shows a row per round and a total" bash -c 'grep -q "^3 " <<<"$1" && grep -q "^total" <<<"$1"' _ "$OUT"
check "status shows which rounds were full" bash -c 'grep -qE "^1 +full " <<<"$1" && grep -qE "^2 +follow-up " <<<"$1" && grep -qE "^3 +full " <<<"$1"' _ "$OUT"
run_more status
check "status with no id lists reviews" grep -q "$ID" <<<"$OUT"
cd "$HERE"

# --full-rounds 1 keeps every later round a follow-up; a review saved before full rounds existed does too.
R="$(new_repo)"; cd "$R" && echo change >> a.txt
blocked='{"summary":"s","prior":[{"id":"R1-1","status":"open","note":"no"}],"findings":[]}'
answers "$T/ans-full1" "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true)]}" "$blocked" "$blocked"
run code --max-rounds 3 --full-rounds 1; ID="$(review_id)"
check "--full-rounds 1 is saved as [1]" test "$(jq -c .full_rounds "$CODEX_REVIEW_DIR/$ID/meta.json")" = '[1]'
echo "R1-1: fixed: x" > "$T/r"
echo r2 >> a.txt; run_more again "$ID" --response "$T/r"
echo r3 >> a.txt; run_more again "$ID" --response "$T/r"
check "with --full-rounds 1, round 3 is a follow-up" grep -q '^# This is a follow-up round' <(prompt_of 3)
R="$(new_repo)"; cd "$R" && echo change >> a.txt
missed="$(finding true | sed 's/"new_area"/"missed_earlier"/')"
answers "$T/ans-missed" "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true)]}" \
  "{\"summary\":\"s\",\"prior\":[{\"id\":\"R1-1\",\"status\":\"resolved\",\"note\":\"\"}],\"findings\":[$missed]}"
run code; ID="$(review_id)"
echo r2 >> a.txt; run_more again "$ID" --response "$T/r"
check "a finding missed earlier is marked in the report" grep -q '^- \*\*R2-1\*\* BLOCKING, high, missed earlier' <<<"$OUT"
run code --max-rounds 3 --full-rounds 3; ID="$(review_id)"
check "round 1 is always full" test "$(jq -c .full_rounds "$CODEX_REVIEW_DIR/$ID/meta.json")" = '[1,3]'
jq 'del(.full_rounds)' "$CODEX_REVIEW_DIR/$ID/meta.json" > "$T/m" && mv "$T/m" "$CODEX_REVIEW_DIR/$ID/meta.json"
echo r4 >> a.txt; run_more again "$ID" --response "$T/r"
echo r5 >> a.txt; run_more again "$ID" --response "$T/r"
check "an older review without full_rounds stays follow-up only" grep -q '^# This is a follow-up round' <(prompt_of 3)
cd "$HERE"

# Missing and duplicated prior entries keep a blocker open; the cap exits 5.
R="$(new_repo)"; cd "$R" && echo change >> a.txt
answers "$T/ans-dup" \
  "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true),$(finding true)]}" \
  '{"summary":"s","prior":[{"id":"R1-1","status":"resolved","note":"a"},{"id":"R1-1","status":"open","note":"b"}],"findings":[]}'
run code --max-rounds 2; ID="$(review_id)"
echo again >> a.txt
printf 'R1-1: fixed: a\nR1-2: fixed: b\n' > "$T/resp3"
run_more again "$ID" --response "$T/resp3"
check "duplicated and missing prior ids stay open" grep -q '^OPEN_BLOCKERS: R1-1,R1-2$' <<<"$OUT"
check "cap reached with blockers exits 5" test "$RC" -eq 5
cd "$HERE"

# "accepted" closes only a declined or deferred item, never a "fixed" claim; again after an APPROVE cap exits 0.
R="$(new_repo)"; cd "$R" && echo change >> a.txt
answers "$T/ans-acc" \
  "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true),$(finding true)]}" \
  '{"summary":"s","prior":[{"id":"R1-1","status":"accepted","note":"a"},{"id":"R1-2","status":"accepted","note":"b"}],"findings":[]}'
run code --max-rounds 2; ID="$(review_id)"
echo again >> a.txt
printf 'R1-1: fixed: a\nR1-2: declined: edge case\n' > "$T/resp4"
run_more again "$ID" --response "$T/resp4"
check "accepted on a fixed claim keeps it open" grep -q '^OPEN_BLOCKERS: R1-1$' <<<"$OUT"
cd "$HERE"
R="$(new_repo)"; cd "$R" && echo change >> a.txt
answers "$T/ans-cap-ok" '{"summary":"s","prior":[],"findings":[]}'
run code --max-rounds 1; ID="$(review_id)"
echo more >> a.txt; run_more again "$ID" --response "$T/resp4"
check "again after an approved last round exits 0" test "$RC" -eq 0
cd "$HERE"

# CHAIN: a blocker introduced by a fix, with its whole ancestry; follow-ups get the fix history.
R="$(new_repo)"; cd "$R" && echo change >> a.txt
answers "$T/ans-chain" \
  "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true)]}" \
  "{\"summary\":\"s\",\"prior\":[{\"id\":\"R1-1\",\"status\":\"resolved\",\"note\":\"\"}],\"findings\":[$(finding true R1-1)]}" \
  "{\"summary\":\"s\",\"prior\":[{\"id\":\"R2-1\",\"status\":\"resolved\",\"note\":\"\"}],\"findings\":[$(finding true R2-1)]}"
run code --max-rounds 4; ID="$(review_id)"
echo r2 >> a.txt; echo "R1-1: fixed: x" > "$T/r"; run_more again "$ID" --response "$T/r"
check "one level of fix-introduced is a CHAIN" grep -q '^CHAIN: R2-1<-R1-1$' <<<"$OUT"
echo r3 >> a.txt; echo "R2-1: fixed: y" > "$T/r"; run_more again "$ID" --response "$T/r"
check "two levels are a CHAIN" grep -q '^CHAIN: R3-1<-R2-1<-R1-1$' <<<"$OUT"
check "a fix-caused item carries its fix history to Codex" grep -q 'Fix history: a fix caused this blocker (R2-1 <- R1-1)' <(prompt_of 3)
check "follow-ups state the bar for fix-caused blockers" grep -q 'A fix causes a new \*\*blocker\*\* only when' <(prompt_of 2)
cd "$HERE"

# Extra rounds: only on request, verify-only, never full, and saved only when the round succeeds.
R="$(new_repo)"; cd "$R" && echo change >> a.txt
answers "$T/ans-extra" \
  "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true)]}" \
  '{"summary":"s","prior":[{"id":"R1-1","status":"open","note":"STILL-MISSES-X"}],"findings":[]}' \
  "{\"summary\":\"s\",\"prior\":[{\"id\":\"R1-1\",\"status\":\"open\",\"note\":\"n\"}],\"findings\":[$(finding true R1-1),$(finding true)]}"
run code --max-rounds 2; ID="$(review_id)"
check "a new review records its planned cap" test "$(jq .planned_rounds "$CODEX_REVIEW_DIR/$ID/meta.json")" -eq 2
echo r2 >> a.txt; echo "R1-1: fixed: x" > "$T/r"; run_more again "$ID" --response "$T/r"
check "the cap with blockers open exits 5 and names --extra-rounds" bash -c '[[ $1 -eq 5 && $2 == *"--extra-rounds 1"* ]]' _ "$RC" "$OUT"
echo r3 >> a.txt
run_more again "$ID" --response "$T/r"
check "again past the cap without --extra-rounds runs nothing" bash -c '[[ $1 -eq 5 && $2 == *"verdict stands"* && $3 -eq 2 ]]' _ "$RC" "$OUT" "$(calls_of)"
run_more again "$ID" --response "$T/r" --extra-rounds 0
check "--extra-rounds 0 is a usage error" test "$RC" -eq 2
MOCK_STATE="$T/mock-extra-fail" MOCK_MODE=credits run_more again "$ID" --response "$T/r" --extra-rounds 1
check "a failed extra round keeps the old cap" bash -c '[[ $1 -eq 6 && $(jq -c "[.max_rounds, .round]" "$2") == "[2,2]" ]]' _ "$RC" "$CODEX_REVIEW_DIR/$ID/meta.json"
run_more again "$ID" --response "$T/r" --extra-rounds 1
check "an extra round runs past the cap" grep -q '^ROUND: 3/3$' <<<"$OUT"
check "an extra round is never full (3 is a default full round)" grep -q '^# This is an extra verification round' <(prompt_of 3)
check "an extra round gets the follow-up budget" grep -q 'at most 3 shell commands' <(prompt_of 3)
check "an extra round is told the planned cap" grep -q 'used its 2 planned rounds' <(prompt_of 3)
check "the ledger carries the last round's note" grep -q '^  - Last check, round 2 (open): STILL-MISSES-X$' <(prompt_of 3)
check "an extra round is marked in the report" grep -q '^# Codex code review, round 3 of 3 (extra round)' <<<"$OUT"
check "a blocker caused by this round's fix stays blocking" grep -q '^- \*\*R3-1\*\* BLOCKING, high, introduced by the fix for R1-1' <<<"$OUT"
check "a blocker no fix caused is recorded as non-blocking" grep -q "^- \*\*R3-2\*\* non-blocking, high, outside the extra round's scope" <<<"$OUT"
check "only real blockers stay open" grep -q '^OPEN_BLOCKERS: R1-1,R3-1$' <<<"$OUT"
check "the extended cap is saved" test "$(jq -c '[.max_rounds, .planned_rounds]' "$CODEX_REVIEW_DIR/$ID/meta.json")" = '[3,2]'
check "the extended cap reached with blockers exits 5" test "$RC" -eq 5
run_more status "$ID"
check "status marks extra rounds" grep -qE '^3 +extra ' <<<"$OUT"
cd "$HERE"

# Fixed targets are single-round.
R="$(new_repo)"; cd "$R"
answers "$T/ans-last" "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true)]}"
run code --last-commit
check "--last-commit with a blocker exits 5 (cap 1)" test "$RC" -eq 5
check "--last-commit shows round 1/1" grep -q '^ROUND: 1/1$' <<<"$OUT"
check "--last-commit never offers an extra round" bash -c '[[ $1 != *"--extra-rounds"* ]]' _ "$OUT"
ID="$(review_id)"; echo "R1-1: declined: x" > "$T/r"
run_more again "$ID" --response "$T/r" --extra-rounds 1
check "--extra-rounds is refused for a fixed target" test "$RC" -eq 2
cd "$HERE"; unset MOCK_ANSWERS

# --- two passes in round 1 ------------------------------------------------------------------

R="$(new_repo)"; cd "$R"
printf '# Plan\n\nChange `a.txt`.\n' > "$T/outside/two.md"; printf 'REF-BODY\n' > "$T/outside/ref.md"
mkdir -p "$T/ans-pass"
echo "{\"summary\":\"C\",\"prior\":[],\"findings\":[$(finding true "" "docs/x.md §Retries")]}" > "$T/ans-pass/pass-contracts.json"
echo "{\"summary\":\"L\",\"prior\":[],\"findings\":[$(finding true)]}" > "$T/ans-pass/pass-logic.json"
export MOCK_ANSWERS="$T/ans-pass"
run plan --doc "$T/outside/two.md" --ref "$T/outside/ref.md" --passes 2; ID="$(review_id)"
check "two passes run two Codex sessions" bash -c '[[ $1 -eq 2 ]] || { ls -la "$2" >&2; false; }' _ "$(calls_of)" "$MOCK_STATE"
check "contracts gets the budget, the refs and the named files" \
  bash -c 'p="$(cat)"; grep -q "at most 6 shell commands" <<<"$p" && grep -q REF-BODY <<<"$p" && grep -qx -- "- a.txt" <<<"$p"' < <(prompt_of_pass contracts)
check "logic gets a third of the budget and the target, but no refs or file list" \
  bash -c 'p="$(cat)"; grep -q "at most 2 shell commands" <<<"$p" && grep -q "^Change " <<<"$p" && ! grep -q REF-BODY <<<"$p" && ! grep -qx -- "- a.txt" <<<"$p"' < <(prompt_of_pass logic)
check "a pass's limits come last" bash -c 'tail -4 | grep -q "^# Limits for this review"' < <(prompt_of_pass logic)
check "the merged ledger keeps each finding's pass" test "$(jq -c 'map(.pass)' "$CODEX_REVIEW_DIR/$ID/ledger.json")" = '["contracts","logic"]'
check "the report tags each finding with its pass" \
  bash -c 'grep -q "^- \*\*R1-1\*\* BLOCKING, high, contracts" <<<"$1" && grep -q "^- \*\*R1-2\*\* BLOCKING, high, logic" <<<"$1"' _ "$OUT"
check "the report says round 1 had two passes" grep -q '^Two passes: contracts (budget 6), logic (budget 2)\.$' <<<"$OUT"
check "related shows as Keep consistent" grep -q '^  - Keep consistent: docs/x.md §Retries$' <<<"$OUT"
check "usage is the sum of both passes" test "$(jq -c '[.input, .calls, (.passes | length)]' "$CODEX_REVIEW_DIR/$ID/usage-1.json")" = '[2000,4,2]'
run_more status "$ID"
check "status marks a two-pass round 1" grep -qE '^1 +full \(2 passes\) ' <<<"$OUT"
echo more >> "$T/outside/two.md"; printf 'R1-1: fixed: x\nR1-2: fixed: y\n' > "$T/r"
run_more again "$ID" --response "$T/r"
check "the next round's ledger shows Keep consistent" grep -q '^  - Keep consistent: docs/x.md §Retries$' <(prompt_of 3)
check "a follow-up lists the refs without inlining them" \
  bash -c 'grep -qx -- "- $2" "$1" && ! grep -q REF-BODY "$1"' _ "$MOCK_STATE/prompt-3" "$(cd "$T/outside" && pwd)/ref.md"

CODEX_HOME="$T/codex-home-fresh" MOCK_NO_ROLLOUT_PASS=logic run plan --doc "$T/outside/two.md" --passes 2
check "a pass without a rollout makes the summed calls null" \
  bash -c '[[ $1 -eq 0 && $(jq -c .calls "$2") == null ]]' _ "$RC" "$CODEX_REVIEW_DIR/$(review_id)/usage-1.json"
run plan --doc "$T/outside/two.md" --passes 2 --full-rounds 1,3
check "an explicit --full-rounds wins over the two-pass default" test "$(jq -c .full_rounds "$CODEX_REVIEW_DIR/$(review_id)/meta.json")" = '[1,3]'
run plan --doc "$T/outside/two.md" --passes 1
check "one pass keeps the full round 3" test "$(jq -c .full_rounds "$CODEX_REVIEW_DIR/$(review_id)/meta.json")" = '[1,3]'
echo change >> a.txt
run code --passes 2
check "code --passes 2 runs two passes" bash -c '[[ $2 -eq 2 ]] && grep -qx "# Pass: logic" "$1"/prompt-*' _ "$MOCK_STATE" "$(calls_of)"

before="$(ls "$CODEX_REVIEW_DIR" | wc -l)"
MOCK_FAIL_PASS=logic run plan --doc "$T/outside/two.md" --passes 2
check "a pass out of credits fails the round (6)" test "$RC" -eq 6
start=$(date +%s)
MOCK_HANG_PASS=logic CODEX_REVIEW_TIMEOUT=2s run plan --doc "$T/outside/two.md" --passes 2
check "a hung pass times the round out (124), promptly" bash -c '[[ $1 -eq 124 && $2 -lt 20 ]]' _ "$RC" "$(( $(date +%s) - start ))"
check "failed passes save no state" test "$(ls "$CODEX_REVIEW_DIR" | wc -l)" -eq "$before"
CODEX_REVIEW_TIMEOUT=abc run plan --doc "$T/outside/two.md"
check "a bad CODEX_REVIEW_TIMEOUT exits 2 before any Codex call" bash -c '[[ $1 -eq 2 && $2 -eq 0 ]]' _ "$RC" "$(calls_of)"
cd "$HERE"; unset MOCK_ANSWERS

# The stable instructions are the same in every round (cache-friendly); the limits come last.
R="$(new_repo)"; cd "$R" && echo change >> a.txt
answers "$T/ans-prefix" "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true)]}"
run code; ID="$(review_id)"
echo more >> a.txt; echo "R1-1: fixed: x" > "$T/r"; run_more again "$ID" --response "$T/r"
N=$(( $(grep -n -m1 '^# What to review' "$MOCK_STATE/prompt-1" | cut -d: -f1) - 1 ))
check "every round starts with the same stable instructions" \
  test "$(head -n "$N" "$MOCK_STATE/prompt-1")" = "$(head -n "$N" "$MOCK_STATE/prompt-2")"
check "the limits come last in every round" \
  bash -c 'tail -4 "$1" | grep -q "^# Limits for this review" && tail -4 "$2" | grep -q "^# Limits for this review"' _ "$MOCK_STATE/prompt-1" "$MOCK_STATE/prompt-2"
cd "$HERE"; unset MOCK_ANSWERS

# --- failures never change state ---------------------------------------------------------

R="$(new_repo)"; cd "$R" && echo change >> a.txt
before="$(ls "$CODEX_REVIEW_DIR" | wc -l)"
MOCK_MODE=credits run code;  check "out of credits exits 6" test "$RC" -eq 6
MOCK_MODE=badjson run code;  check "bad JSON exits 1" test "$RC" -eq 1
MOCK_MODE=fail run code;     check "a Codex failure exits 1" test "$RC" -eq 1
start=$(date +%s)
MOCK_MODE=hang CODEX_REVIEW_TIMEOUT=2s run code
check "a hang times out with 124" test "$RC" -eq 124
check "the timeout is prompt (< 20s)" test $(( $(date +%s) - start )) -lt 20
check "failed rounds save no state" test "$(ls "$CODEX_REVIEW_DIR" | wc -l)" -eq "$before"
CODEX_REVIEW_TIMEOUT=97 run code
sleep 1
check "a fast run leaves no watchdog timer behind" bash -c '! pgrep -f "[s]leep 97" >/dev/null'
cd "$HERE"

# Disputes and decide: a blocker open after two checks is DISPUTED; decide closes it as a trade-off.
R="$(new_repo)"; cd "$R" && echo change >> a.txt
answers "$T/ans-dispute" \
  "{\"summary\":\"s\",\"prior\":[],\"findings\":[$(finding true)]}" \
  '{"summary":"s","prior":[{"id":"R1-1","status":"open","note":"STILL-WRONG-1"}],"findings":[]}' \
  '{"summary":"s","prior":[{"id":"R1-1","status":"open","note":"STILL-WRONG-2"}],"findings":[]}' \
  '{"summary":"s","prior":[],"findings":[]}'
run code --max-rounds 5; ID="$(review_id)"
echo r2 >> a.txt; echo "R1-1: fixed: x" > "$T/r"; run_more again "$ID" --response "$T/r"
check "one open check is not a dispute" grep -q '^DISPUTED: none$' <<<"$OUT"
echo r3 >> a.txt; echo "R1-1: fixed: y" > "$T/r"; run_more again "$ID" --response "$T/r"
check "two open checks are a dispute" grep -q '^DISPUTED: R1-1$' <<<"$OUT"
check "the dispute shows both positions" bash -c 'grep -q "Last check: STILL-WRONG-2" <<<"$1" && grep -q "Author: fixed: y" <<<"$1"' _ "$OUT"
run_more decide "$ID" R1-1;  check "decide needs a reason" test "$RC" -eq 2
run_more decide "$ID" R9-9 --reason r;  check "decide refuses an unknown finding" test "$RC" -eq 2
run_more decide "$ID" R1-1 --reason "USER-ACCEPTS-AUTHORED-REPEATS"
check "decide closes the blocker" bash -c 'grep -q "^VERDICT: APPROVE" <<<"$1" && grep -q "^OPEN_BLOCKERS: none" <<<"$1"' _ "$OUT"
check "decide runs no Codex round" test "$(calls_of)" -eq 3
run_more decide "$ID" R1-1 --reason again;  check "decide twice is refused" test "$RC" -eq 2
echo r4 >> a.txt; : > "$T/r"; run_more again "$ID" --response "$T/r"
check "later rounds are told the trade-off is final" grep -q 'Decision: USER-ACCEPTS-AUTHORED-REPEATS' <(prompt_of 4)
check "a trade-off is not sent as a ledger item" bash -c '! sed -n "/^# The ledger/,/^# Decided/p" "$1" | grep -q "R1-1"' _ "$MOCK_STATE/prompt-4"
check "the report lists the trade-off" grep -q 'Accepted trade-offs (the user.s decision): R1-1' <<<"$OUT"
run_more status "$ID"; check "status lists trade-offs" grep -q '^TRADEOFFS: R1-1$' <<<"$OUT"
cd "$HERE"

R="$(new_repo)"; OUT="$(cd "$R" && MOCK_STATE="$T/mock-clean" "$SCRIPT" code 2>&1)"; RC=$?
check "a clean tree has nothing to review (3)" test "$RC" -eq 3

echo
echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
