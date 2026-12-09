#!/usr/bin/env bash
#
# claude.sh — Claude Code with the Claude models (your claude.ai login) AND the
# local oMLX models in one /model picker.
#
#   ./claude.sh                      # starts on the fastest installed local model
#   ./claude.sh --model opus         # any Claude Code argument works
#   ./claude.sh --continue
#
# How: a LiteLLM proxy on 127.0.0.1:4100 (litellm.yaml, started here on demand)
# sends claude-* requests unchanged to Anthropic with your login and everything
# else to oMLX on localhost:8000. The local models appear in /model under the
# labels below (Claude Code's `modelPicker` setting, this session only).
#
# Plain `claude` is not touched. Tip: pick a local model in /model with `s`
# (this session only) — Enter saves it as your default for new sessions, and a
# plain `claude` (without this proxy) cannot reach a local model.
#
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="$HOME/.mac-local-coding-agent"
LITELLM_BIN="$STATE_DIR/litellm-venv/bin/litellm"
LITELLM_PORT="${LITELLM_PORT:-4100}"
LITELLM_URL="http://127.0.0.1:$LITELLM_PORT"
OMLX_URL="${OMLX_URL:-http://localhost:8000}"

# Local models: LiteLLM alias (litellm.yaml) | oMLX model id | label | description.
# Fastest first; the first installed one is the start model.
LOCAL_MODELS=(
  "qwen4-moe-splash|Qwen4-35B-A3B-4bit|Qwen4 MoE Splash|Local · Qwen4 35B-A3B via Splash · ~125 tok/s"
  "qwen4-moe-mlx|Qwen4-35B-A3B-oQ4e-mtp|Qwen4 MoE MLX|Local · Qwen4 35B-A3B on oMLX · ~100 tok/s"
  "qwen3.8-6bit|Qwen3.8-27B-oQ6e-mtp|Qwen3.8 6-Bit|Local · Qwen3.8 27B, near-lossless · ~27 tok/s"
)

die() { printf '✗ %s\n' "$*" >&2; exit 1; }
litellm_up() { curl -fsS -m 2 "$LITELLM_URL/health/liveliness" >/dev/null 2>&1; }

command -v claude >/dev/null 2>&1 || die "Claude Code is not installed (https://claude.com/claude-code)."
if ! litellm_up; then
  [[ -x "$LITELLM_BIN" ]] || die "LiteLLM is not installed — run ./setup.sh."
  mkdir -p "$STATE_DIR"
  echo "Starting LiteLLM on $LITELLM_URL (log: $STATE_DIR/litellm.log)…"
  # cd: LiteLLM loads litellm_hooks.py from next to the config. exec + the
  # redirects on the subshell: nothing keeps this script's stdout open, so
  # `./claude.sh -p … | tail` ends when Claude Code does.
  ( cd "$REPO_DIR" && exec nohup "$LITELLM_BIN" --config "$REPO_DIR/litellm.yaml" \
      --host 127.0.0.1 --port "$LITELLM_PORT" ) </dev/null >"$STATE_DIR/litellm.log" 2>&1 &
  for _ in $(seq 1 60); do litellm_up && break; sleep 1; done
  litellm_up || die "LiteLLM did not come up — see $STATE_DIR/litellm.log"
fi

# Only list models oMLX actually serves (oMLX down → Claude models only).
installed="$(curl -fsS -m 5 "$OMLX_URL/v1/models" 2>/dev/null || echo '{}')"
settings="$(python3 - "$installed" "${LOCAL_MODELS[@]}" <<'PY'
import json, sys
try:
    served = {m["id"] for m in json.loads(sys.argv[1]).get("data", [])}
except (ValueError, AttributeError):
    served = set()
rows = []
for entry in sys.argv[2:]:
    alias, omlx_id, label, description = entry.split("|", 3)
    if omlx_id in served:
        rows.append({"model": alias, "label": label, "description": description})
print(json.dumps({"modelPicker": {"options": rows}}))
PY
)"
start_model="$(python3 -c 'import json, sys; r = json.loads(sys.argv[1])["modelPicker"]["options"]; print(r[0]["model"] if r else "")' "$settings")"
[[ -n "$start_model" ]] || echo "oMLX is not serving any local model ($OMLX_URL) — only the Claude models are available." >&2

model_args=()
if [[ -n "$start_model" ]] && ! printf '%s\n' "$@" | grep -qE '^--model(=|$)'; then
  model_args=(--model "$start_model")
fi

export ANTHROPIC_BASE_URL="$LITELLM_URL"
# LiteLLM keeps Authorization (your claude.ai login) for Anthropic only when the
# client authenticates to LiteLLM with this header instead.
export ANTHROPIC_CUSTOM_HEADERS="x-litellm-api-key: local"
# Real window of the local models; Claude Code applies it only to non-claude ids.
export CLAUDE_CODE_MAX_CONTEXT_TOKENS="${CLAUDE_CODE_MAX_CONTEXT_TOKENS:-131072}"
# The per-request attribution header changes the prompt every turn, which would
# defeat oMLX's prefix cache (full re-prefill per turn).
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
# Local model load + long prefill can take minutes.
export API_TIMEOUT_MS="${API_TIMEOUT_MS:-3000000}"

exec claude --settings "$settings" ${model_args[@]+"${model_args[@]}"} "$@"
