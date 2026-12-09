#!/usr/bin/env bash
# Static checks: bash syntax, shellcheck (when installed), JSON validity, and that the output
# schema is valid for strict structured output (every property required, no extra properties).
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
fail=0
for f in scripts/*.sh tests/*.sh tests/mock-codex; do
  bash -n "$f" || { echo "syntax error: $f"; fail=1; }
done
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -S warning scripts/*.sh tests/*.sh tests/mock-codex || fail=1
else
  echo "shellcheck not installed; skipped (CI runs it)"
fi
for f in schemas/*.json .claude-plugin/*.json; do
  jq empty "$f" || { echo "invalid JSON: $f"; fail=1; }
done
jq -e '
  def strict: if type == "object" then
      (if .type == "object" then
         (.additionalProperties == false) and ((.required // []) | sort) == ((.properties // {}) | keys | sort)
       else true end)
      and ([.[] | strict] | all)
    elif type == "array" then ([.[] | strict] | all)
    else true end;
  strict' schemas/review.schema.json >/dev/null || { echo "schema is not strict-mode safe"; fail=1; }
for p in prompts/_common.md prompts/plan.md prompts/design.md prompts/code.md prompts/followup.md \
         prompts/full.md prompts/extra.md prompts/_limits.md prompts/passes/contracts.md prompts/passes/logic.md \
         prompts/presets/security.md prompts/presets/architecture.md prompts/presets/api.md prompts/presets/test.md; do
  [[ -s "$p" ]] || { echo "missing prompt: $p"; fail=1; }
done
for ph in '{{BUDGET}}' '{{MAX_NONBLOCKING}}'; do
  grep -qF "$ph" prompts/_limits.md || { echo "_limits.md lost its $ph placeholder"; fail=1; }
  ! grep -qF "$ph" prompts/_common.md || { echo "_common.md has $ph: round-specific limits belong in _limits.md"; fail=1; }
done
grep -qx '# Pass: contracts' prompts/passes/contracts.md && grep -qx '# Pass: logic' prompts/passes/logic.md \
  || { echo "a pass prompt lost its '# Pass: <name>' line"; fail=1; }
[[ $fail -eq 0 ]] && echo "lint ok"
exit $fail
