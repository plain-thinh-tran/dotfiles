#!/usr/bin/env bash
# Shared runner for the peer reviewers, sourced by review.sh and debate.sh.
# Env: PEER_TIMEOUT (default 900s), CODEX_MODEL and CURSOR_MODEL (default: the Codex and Cursor seats from `mc seats`, else gpt-6.1-sol and gpt-5.6-sol-high-fast), CODEX_EFFORT (default: the Codex seat's effort from `mc seats codex --effort`, else high), FABLE_MODEL (default claude-fable-5-2), FABLE_EFFORT (default high), FABLE_BUDGET_USD (default 10, per call)

peer_name() {
  case "$1" in
  codex) echo Codex ;;
  cursor) echo Cursor ;;
  fable) echo Fable ;;
  *) echo "unknown peer: $1 (codex|cursor|fable)" >&2; return 1 ;;
  esac
}

codex_effort() {
  local effort
  effort="$("$HOME/.claude/bin/mc" seats codex --effort 2>/dev/null)"
  case "$effort" in low | medium | high | xhigh) echo "$effort" ;; *) echo high ;; esac
}

peer_model() {
  case "$1" in
  codex) echo "${CODEX_MODEL:-$("$HOME/.claude/bin/mc" seats codex 2>/dev/null || echo gpt-6.1-sol)}" ;;
  cursor) echo "${CURSOR_MODEL:-$("$HOME/.claude/bin/mc" seats cursor 2>/dev/null || echo gpt-5.6-sol-high-fast)}" ;;
  fable) echo "${FABLE_MODEL:-claude-fable-5-2}" ;;
  esac
}

peer_fail() {
  if [ "$2" -eq 142 ]; then
    echo "$1 timed out after ${PEER_TIMEOUT:-900}s, see $3" >&2
  else
    echo "$1 failed (exit $2), see $3" >&2
  fi
}

# run_peer <peer> <repo-dir> <schema> <out-json> <log> <prompt>
run_peer() {
  local peer="$1" repo="$2" schema="$3" out="$4" log="$5" prompt="$6"
  case "$peer" in
  codex)
    command -v codex >/dev/null || { echo "codex not installed" >&2; return 1; }
    perl -e 'alarm shift; exec @ARGV' "${PEER_TIMEOUT:-900}" codex exec \
      -m "$(peer_model codex)" \
      -c "model_reasoning_effort=\"${CODEX_EFFORT:-$(codex_effort)}\"" \
      -s read-only \
      -C "$repo" \
      --ephemeral \
      --output-schema "$schema" \
      -o "$out" \
      "$prompt" </dev/null >"$log" 2>&1 || { peer_fail codex $? "$log"; return 1; }
    ;;
  cursor)
    local agent
    agent="$(command -v cursor-agent || echo "$HOME/.local/bin/cursor-agent")"
    [ -x "$agent" ] || { echo "cursor-agent not installed: curl https://cursor.com/install -fsS | bash" >&2; return 1; }
    [ -n "${CURSOR_API_KEY:-}" ] || { echo "CURSOR_API_KEY not set" >&2; return 1; }
    perl -e 'alarm shift; exec @ARGV' "${PEER_TIMEOUT:-900}" "$agent" -p \
      --mode ask \
      --trust \
      --model "$(peer_model cursor)" \
      --output-format json \
      --workspace "$repo" \
      "$prompt

Your final reply must be only one JSON object matching this JSON schema, with no prose before or after it and no code fences:
$(cat "$schema")" </dev/null >"$log" 2>"${log%.log}.err" || { peer_fail cursor $? "$log"; return 1; }
    jq -e '.is_error == false' "$log" >/dev/null || { echo "cursor run failed, see $log" >&2; return 1; }
    jq -r '.result' "$log" | python3 -I -c '
import json, sys
required = json.load(open(sys.argv[1]))["required"]
text, dec, found = sys.stdin.read(), json.JSONDecoder(), None
for i, ch in enumerate(text):
    if ch != "{":
        continue
    try:
        obj, _ = dec.raw_decode(text, i)
    except ValueError:
        continue
    if isinstance(obj, dict) and all(k in obj for k in required):
        found = obj
if found is None:
    sys.exit("no JSON object with keys %s in cursor reply" % required)
json.dump(found, sys.stdout, indent=2)
' "$schema" >"$out"
    ;;
  fable)
    local claude strip
    claude="$(command -v claude || echo "$HOME/.local/bin/claude")"
    [ -x "$claude" ] || { echo "claude not installed" >&2; return 1; }
    strip="$(env | grep -oE '^(CONDUCTOR|CLAUDE_CODE|CLAUDE_RC)_[A-Za-z0-9_]*' | sed 's/^/-u /' | tr '\n' ' ')"
    (cd "$repo" && perl -e 'alarm shift; exec @ARGV' "${PEER_TIMEOUT:-900}" env $strip "$claude" -p "$prompt" \
      --model "$(peer_model fable)" \
      --effort "${FABLE_EFFORT:-high}" \
      --output-format json \
      --json-schema "$(cat "$schema")" \
      --no-session-persistence \
      --setting-sources project \
      --strict-mcp-config \
      --max-budget-usd "${FABLE_BUDGET_USD:-10}" \
      --allowedTools Read Grep Glob "Bash(git show:*)" "Bash(git grep:*)" "Bash(git log:*)" "Bash(git diff:*)" \
      --disallowedTools Edit Write NotebookEdit WebFetch WebSearch Task Agent) </dev/null >"$log" 2>"${log%.log}.err" || { peer_fail fable $? "$log"; return 1; }
    jq -e '.is_error == false and .structured_output != null' "$log" >/dev/null || { echo "fable run failed, see $log" >&2; return 1; }
    jq '.structured_output' "$log" >"$out"
    ;;
  *)
    peer_name "$peer" >/dev/null
    ;;
  esac
}
