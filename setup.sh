#!/usr/bin/env bash
#
# setup.sh — one-shot bootstrap for the local-only coding toolkit (M5-era edition).
#
# On a fresh Apple Silicon Mac:  git clone … && cd … && ./setup.sh
# Installs Homebrew (if needed), Bun, the Hugging Face CLI, oMLX, Splash,
# OpenCode, downloads Qwen4-35B-A3B (default model) and Qwen3.8-27B 6-Bit
# into oMLX's model directory, writes the oMLX server + per-model
# settings (Splash/MTP, 256K context for Qwen4 Splash, 128K otherwise, Qwen-recommended sampling), restarts
# oMLX and copies the OpenCode config into place — leaving everything ready.
# If Claude Code is installed it also sets up LiteLLM for ./claude.sh (Claude
# models via your claude.ai login + the local models in one /model picker).
#
# Default (no env vars, 48 GB+): Qwen4-35B-A3B 4-bit served by Splash + DFlash2
# behind oMLX is the default model everywhere — the fastest setup measured on an
# M5 Pro 48 GB (~125 tok/s vs ~100 for oQ4e + MTP and ~27 for Qwen3.8-27B 6-Bit).
#
# Idempotent: re-running skips anything already installed/downloaded and
# re-applies the settings (merge, never clobber unrelated keys).
#
# Env toggles:
#   INSTALL_QWEN4=0          skip Qwen4-35B-A3B (default: on with 48 GB+ RAM); the
#                            Qwen3.8 6-Bit is then the default model
#   QWEN4_ENGINE=splash      how Qwen4 runs behind oMLX:
#                              splash (default, fastest) — mlx-community 4-bit (~32 GB) served
#                                by the Splash engine with its DFlash2 drafter (M3+, macOS 26.4+;
#                                without that the default falls back to omlx)
#                              omlx  — oQ4e + MTP on oMLX's own MLX engine (~35 GB, n-gram on SSD)
#                              both  — install both (model ids differ, see the summary)
#   QWEN4_SPEC=mtp           only for the omlx engine: mtp (Lightning MTP, default) |
#                            dflash (DFlash2 drafter) | off
#   INSTALL_OPENCODE=0       skip installing OpenCode / copying the config
#   INSTALL_OLLAMA_FALLBACK=1  also set up Ollama 0.34+ with qwen3.8-coder (fallback for
#                            Ollama-only tools; not wired into OpenCode)
#   OMLX_CONTEXT=131072      per-model max context window for oMLX (tokens)
#   QWEN4_SPLASH_CONTEXT=262144  context window of the default Qwen4 MoE Splash model
#                            (its full native 256K window)
#   OMLX_SSD_CACHE=50GB      cap for oMLX's on-disk prefix cache ("auto" = half the free disk)
#   OMLX_MEMORY_GUARD=aggressive  oMLX memory guard tier (safe | balanced | aggressive)
#
set -euo pipefail

INSTALL_QWEN4="${INSTALL_QWEN4:-auto}"
QWEN4_ENGINE_EXPLICIT="${QWEN4_ENGINE:+1}"
QWEN4_ENGINE="${QWEN4_ENGINE:-splash}"
QWEN4_SPEC="${QWEN4_SPEC:-mtp}"
# hf's Xet transfer stalled on resumed downloads (held >12 GB in RAM without
# writing); plain HTTP resumes cleanly at full line speed. Override with =0.
export HF_HUB_DISABLE_XET="${HF_HUB_DISABLE_XET:-1}"
INSTALL_OPENCODE="${INSTALL_OPENCODE:-1}"
INSTALL_OLLAMA_FALLBACK="${INSTALL_OLLAMA_FALLBACK:-0}"
OMLX_CONTEXT="${OMLX_CONTEXT:-131072}"
QWEN4_SPLASH_CONTEXT="${QWEN4_SPLASH_CONTEXT:-262144}"
OMLX_SSD_CACHE="${OMLX_SSD_CACHE:-50GB}"
OMLX_MEMORY_GUARD="${OMLX_MEMORY_GUARD:-aggressive}"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OMLX_URL="http://localhost:8000"
OMLX_HOME="$HOME/.omlx"
OMLX_MODEL_DIR="$OMLX_HOME/models"
OMLX_MIN_VERSION="0.7.0"
SPLASH_MIN_VERSION="1.7.6"   # first Splash release that serves Qwen4-35B-A3B

# oMLX-native checkpoints (oQ = oMLX mixed-precision quant, "-mtp" = the
# model's own multi-token-prediction head kept for Lightning MTP).
QWEN38_REPO="Jundot/Qwen3.8-27B-oQ6e-mtp";      QWEN38_NAME="Qwen3.8-27B-oQ6e-mtp"       # ~24 GB
# Earlier setups installed the oQ4e build as the default; it is no longer used.
OLD_QWEN38_4BIT_NAME="Qwen3.8-27B-oQ4e-mtp"
QWEN4_REPO="mlx-community/Qwen4-35B-A3B-oQ4e-mtp"; QWEN4_NAME="Qwen4-35B-A3B-oQ4e-mtp"   # ~35 GB
# Pinned: this checkpoint needs trust_remote_code (tokenizer, chat encoding and
# tool-call parser ship as Python). The four .py files at this commit were read
# (imports only tiktoken/tokenizers/xgrammar/sglang; no network, exec or
# subprocess). Bump the SHA only after re-reading them.
QWEN4_REV="b2ba2a33a33b9885ec2795ad418bcf54735499d1"
# DFlash drafter lives outside the model dir so it is not listed as a chat model.
# Splash variant: plain mlx-community 4-bit. Splash needs tokenizer.json, which
# the oQ4e build lacks (its tokenizer is Python). Weights + JSON only, no code.
QWEN4S_REPO="mlx-community/Qwen4-35B-A3B-4bit";   QWEN4S_NAME="Qwen4-35B-A3B-4bit"         # ~32 GB
QWEN4S_REV="8f55c0174eea7d6ee46ccaefdc1b59b219800209"
QWEN4_DRAFT_REPO="RadixArk/Qwen4-35B-A3B-Dflash2"
QWEN4_DRAFT_REV="162f0a55c9d0649a91eaf7d4514df15f6c5c95c8"   # weights only, no .py
QWEN4_DRAFT_DIR="$OMLX_HOME/drafts/Qwen4-35B-A3B-Dflash2"                                  # ~0.8 GB

# Ollama fallback (only with INSTALL_OLLAMA_FALLBACK=1)
OLLAMA_URL="http://localhost:11434"
OLLAMA_BASE="qwen3.8:27b-mtp-q4_K_M"
OLLAMA_NAME="qwen3.8-coder"

# --- pretty logging ----------------------------------------------------------
bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
info()  { printf '\033[36m▶ %s\033[0m\n' "$*"; }
ok()    { printf '\033[32m✓ %s\033[0m\n' "$*"; }
warn()  { printf '\033[33m! %s\033[0m\n' "$*"; }
die()   { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# version_ge A B → true if A >= B (dotted numeric versions)
version_ge() {
  [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]
}

# Splash ships Metal kernels for M3 and newer and needs macOS 26.4+.
splash_supported() {
  local gen
  gen="$(sysctl -n machdep.cpu.brand_string 2>/dev/null | grep -oE 'M[0-9]+' | head -1 | tr -d M || true)"
  [[ -n "$gen" ]] && (( gen >= 3 )) && version_ge "$(sw_vers -productVersion 2>/dev/null || echo 0)" "26.4"
}

mem_gb="$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 ))"

# --- Qwen4 / default model resolution -----------------------------------------
# Qwen4 (model_type qwen4_moe) loads from oMLX 0.8.5; DFlash and the Splash
# engine for Qwen4 need 0.8.6rc1. ~24 GB resident: needs a 48 GB Mac.
if [[ "$INSTALL_QWEN4" == "auto" ]]; then
  if (( mem_gb >= 48 )); then INSTALL_QWEN4=1; else INSTALL_QWEN4=0; fi
fi
QWEN4_SPLASH=0; QWEN4_OMLX=0
if [[ "$INSTALL_QWEN4" == "1" ]]; then
  case "$QWEN4_ENGINE" in
    splash) QWEN4_SPLASH=1 ;;
    omlx)   QWEN4_OMLX=1 ;;
    both)   QWEN4_SPLASH=1; QWEN4_OMLX=1 ;;
    *) die "QWEN4_ENGINE must be splash, omlx or both (got $QWEN4_ENGINE)." ;;
  esac
  if [[ "$QWEN4_SPLASH" == "1" ]] && ! splash_supported; then
    if [[ -n "$QWEN4_ENGINE_EXPLICIT" ]]; then
      die "Splash needs an M3 or newer on macOS 26.4+. Use QWEN4_ENGINE=omlx instead."
    fi
    warn "Splash needs an M3 or newer on macOS 26.4+: running Qwen4 on oMLX's MLX engine instead."
    QWEN4_ENGINE="omlx"; QWEN4_SPLASH=0; QWEN4_OMLX=1
  fi
  case "$QWEN4_SPEC" in
    mtp|off) OMLX_MIN_VERSION="0.8.5" ;;
    dflash)  OMLX_MIN_VERSION="0.8.6" ;;
    *) die "QWEN4_SPEC must be mtp, dflash or off (got $QWEN4_SPEC)." ;;
  esac
  if [[ "$QWEN4_SPLASH" == "1" ]]; then OMLX_MIN_VERSION="0.8.6"; fi
fi
# The fastest installed model answers requests without a model id and is the
# default in OpenCode, bench.sh, claude.sh and the terminal agent.
if [[ "$QWEN4_SPLASH" == "1" ]]; then
  DEFAULT_NAME="$QWEN4S_NAME"
elif [[ "$QWEN4_OMLX" == "1" ]]; then
  DEFAULT_NAME="$QWEN4_NAME"
else
  DEFAULT_NAME="$QWEN38_NAME"
fi

bold "mac-local-coding-agent — bootstrap (oMLX + Splash, default model $DEFAULT_NAME)"

# --- 1. platform sanity ------------------------------------------------------
if [[ "$(uname -s)" != "Darwin" ]]; then
  warn "This script targets macOS. Continuing, but installs may differ."
elif [[ "$(uname -m)" != "arm64" ]]; then
  warn "Not Apple Silicon (arm64). MLX needs an M-series Mac."
else
  chip="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo 'Apple Silicon')"
  ok "$chip, ${mem_gb} GB unified memory."
  if (( mem_gb < 36 )); then
    warn "Less than 36 GB: Qwen3.8 6-Bit (~22 GB of weights) only fits after raising the GPU memory limit (printed at the end), with little room for context."
  fi
  if (( mem_gb < 48 )) && [[ "$INSTALL_QWEN4" != "1" ]]; then
    info "Less than 48 GB: skipping Qwen4-35B-A3B (needs ~24 GB resident); $QWEN38_NAME is the default."
  fi
  osver="$(sw_vers -productVersion)"
  if ! version_ge "$osver" "26.2"; then
    warn "macOS $osver: the M5 Neural Accelerator (3-4x prefill) needs macOS 26.2+ for MLX."
  fi
fi

# --- 2. Homebrew -------------------------------------------------------------
if ! command -v brew >/dev/null 2>&1; then
  info "Homebrew not found. Installing…"
  read -r -p "Install Homebrew now? [Y/n] " reply
  if [[ "${reply:-Y}" =~ ^[Nn]$ ]]; then
    die "Homebrew is required. Aborting."
  fi
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  for p in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    [[ -x "$p" ]] && eval "$("$p" shellenv)"
  done
fi
command -v brew >/dev/null 2>&1 || die "brew still not on PATH; open a new shell and re-run."
ok "Homebrew: $(brew --version | head -1)"

# --- 3. Bun ------------------------------------------------------------------
if ! command -v bun >/dev/null 2>&1; then
  info "Installing Bun…"
  if ! brew install oven-sh/bun/bun; then
    warn "brew install failed; falling back to the official installer."
    curl -fsSL https://bun.sh/install | bash
    export PATH="$HOME/.bun/bin:$PATH"
  fi
fi
command -v bun >/dev/null 2>&1 || die "Bun install failed."
ok "Bun: $(bun --version)"

# --- 4. Hugging Face CLI (model downloads) -----------------------------------
if ! command -v hf >/dev/null 2>&1; then
  info "Installing the Hugging Face CLI (hf)…"
  brew install huggingface-cli || die "Failed to install huggingface-cli."
fi
command -v hf >/dev/null 2>&1 || die "hf not on PATH after install."
ok "hf: $(hf version 2>/dev/null | head -1 || echo installed)"

# --- 5. oMLX (>= 0.7.0) ------------------------------------------------------
# 0.6.x brings Lightning MTP (depth-k native multi-token prediction) for the
# Qwen 3.5/3.6/3.8 family, NAX GPU kernels for M5, TurboQuant KV, and the
# tiered RAM+SSD prefix cache that makes 30k-token agent turns cheap. 0.7.0
# makes MTP verify cheaper on Qwen3.8-27B (biggest gain at long context), stops
# re-prefilling stable system/tool prefixes, and keeps the GPU warm between
# requests (server.gpu_keep_warm_interval, default 0.5 s — no need to set it).
if ! brew tap | grep -qx "jundot/omlx"; then
  info "Adding the oMLX tap…"
  brew tap jundot/omlx https://github.com/jundot/omlx
fi
if command -v omlx >/dev/null 2>&1; then
  ver="$(omlx --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)"
  if [[ -n "$ver" ]] && version_ge "$ver" "$OMLX_MIN_VERSION"; then
    ok "oMLX $ver (>= $OMLX_MIN_VERSION)."
  else
    warn "oMLX ${ver:-?} is too old (< $OMLX_MIN_VERSION). Upgrading (builds a Python env, takes a few minutes)…"
    brew update >/dev/null || warn "brew update failed; trying the upgrade with the cached tap."
    brew upgrade jundot/omlx/omlx || die "brew upgrade omlx failed."
    ver="$(omlx --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)"
    version_ge "${ver:-0}" "$OMLX_MIN_VERSION" \
      || die "oMLX is still ${ver:-?} after upgrading; $OMLX_MIN_VERSION is required (check the jundot/omlx tap)."
  fi
else
  info "Installing oMLX (builds a Python env, takes a few minutes)…"
  brew install jundot/omlx/omlx || die "Failed to install oMLX via Homebrew."
fi
command -v omlx >/dev/null 2>&1 || die "omlx not on PATH after install."
# The oQ4e build's tokenizer (remote code) imports xgrammar. oMLX only bundles
# it with the formula's --with-grammar option (adds torch, ~2 GB; patches the wheel).
if [[ "$QWEN4_OMLX" == "1" ]]; then
  omlx_py="$(brew --prefix jundot/omlx/omlx)/libexec/bin/python"
  if "$omlx_py" -c "import xgrammar" >/dev/null 2>&1; then
    ok "oMLX has xgrammar (needed by the Qwen4 tokenizer)."
  else
    info "Reinstalling oMLX --with-grammar (Qwen4's tokenizer needs xgrammar; ~2 GB, a few minutes)…"
    brew reinstall jundot/omlx/omlx --with-grammar || die "brew reinstall omlx --with-grammar failed."
    "$omlx_py" -c "import xgrammar" >/dev/null 2>&1 || die "xgrammar still not importable in oMLX's Python ($omlx_py)."
  fi
fi

# --- 5b. Splash (only for QWEN4_ENGINE=splash|both) --------------------------
# Splash (incoai, Apache-2.0) is a Metal engine built for these models; oMLX
# starts it per model (`external_engine: splash`, always with --offline) and
# proxies requests, so the endpoint, model id, prefix cache and admin UI stay
# oMLX's. Measured on M5 Pro 48 GB: ~125 tok/s vs ~100 for oQ4e + MTP on MLX.
if [[ "$QWEN4_SPLASH" == "1" ]]; then
  if ! brew tap | grep -qx "incoai/tap"; then
    info "Adding the Splash tap…"
    brew tap incoai/tap || die "brew tap incoai/tap failed."
  fi
  if command -v splash >/dev/null 2>&1; then
    sver="$(splash --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
    if [[ -z "$sver" ]] || ! version_ge "$sver" "$SPLASH_MIN_VERSION"; then
      info "Splash ${sver:-?} < $SPLASH_MIN_VERSION. Upgrading…"
      brew upgrade incoai/tap/splash || die "brew upgrade splash failed."
    fi
  else
    info "Installing Splash…"
    brew install incoai/tap/splash || die "brew install incoai/tap/splash failed."
  fi
  ok "Splash: $(splash --version 2>/dev/null | head -1)"
fi

# --- 6. OpenCode (optional, small download) ----------------------------------
if [[ "$INSTALL_OPENCODE" == "1" ]]; then
  if ! command -v opencode >/dev/null 2>&1; then
    info "Installing OpenCode…"
    if ! brew install sst/tap/opencode; then
      warn "brew install failed; falling back to the official installer."
      curl -fsSL https://opencode.ai/install | bash || warn "OpenCode install failed; install it manually later."
    fi
  fi
  if command -v opencode >/dev/null 2>&1; then
    ok "OpenCode: $(opencode --version 2>/dev/null || echo installed)"
  fi
  mkdir -p "$HOME/.config/opencode"
  cp "$REPO_DIR/opencode.json" "$HOME/.config/opencode/opencode.json"
  # The repo config defaults to Qwen4 via Splash; point the copy at whatever
  # the default is here. small_model too: a second model would evict the first.
  python3 - "$HOME/.config/opencode/opencode.json" "omlx/$DEFAULT_NAME" <<'PY'
import json, sys
path, model = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    cfg = json.load(f)
if cfg.get("model") != model or cfg.get("small_model") != model:
    cfg["model"] = cfg["small_model"] = model
    with open(path, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
        f.write("\n")
PY
  ok "Copied opencode.json → ~/.config/opencode/ (default model: $DEFAULT_NAME)"
else
  info "Skipping OpenCode (INSTALL_OPENCODE=0)."
fi

# --- 6b. LiteLLM for ./claude.sh (Claude + local models in one picker) -------
# ./claude.sh runs Claude Code through a LiteLLM proxy (litellm.yaml) that sends
# claude-* requests to Anthropic with your claude.ai login and the Qwen models
# to oMLX. Own venv, pinned version; bump deliberately. 1.110.4 fixes
# CVE-2026-84377, CVE-2026-114612 and GHSA-g5ff-637f-6q2m (all in 1.92.0) and
# carries PyPI provenance from BerriAI's release workflow. Never pin 1.82.7,
# 1.82.8 or 1.107.0: those PyPI releases were malicious (Mar / Oct 2026).
LITELLM_VERSION="1.110.4"
LITELLM_VENV="$HOME/.mac-local-coding-agent/litellm-venv"
if command -v claude >/dev/null 2>&1; then
  if [[ -x "$LITELLM_VENV/bin/litellm" ]] \
     && "$LITELLM_VENV/bin/python" -c "import importlib.metadata as m, sys; sys.exit(m.version('litellm') != '$LITELLM_VERSION')" 2>/dev/null; then
    ok "LiteLLM $LITELLM_VERSION (for ./claude.sh)."
  else
    py311="$(command -v python3.11 || true)"
    if [[ -z "$py311" ]]; then
      info "Installing Python 3.11 for LiteLLM…"
      brew install python@3.11 || die "brew install python@3.11 failed."
      py311="$(brew --prefix python@3.11)/bin/python3.11"
    fi
    info "Installing LiteLLM $LITELLM_VERSION into $LITELLM_VENV (1–2 min)…"
    mkdir -p "$(dirname "$LITELLM_VENV")"
    "$py311" -m venv --clear "$LITELLM_VENV" || die "Creating the LiteLLM venv failed."
    "$LITELLM_VENV/bin/python" -m pip install --quiet --upgrade pip || die "pip upgrade in the LiteLLM venv failed."
    "$LITELLM_VENV/bin/python" -m pip install --quiet "litellm[proxy]==$LITELLM_VERSION" || die "pip install litellm failed."
    ok "LiteLLM $LITELLM_VERSION installed."
  fi
else
  info "Skipping LiteLLM: Claude Code is not installed (./claude.sh needs it)."
fi

# --- 7. project deps (none, but initialize cleanly) -------------------------
info "Initializing the Bun project…"
( cd "$REPO_DIR" && bun install ) || warn "bun install reported an issue (project has no deps; safe to ignore)."

# === Big downloads ===========================================================
# Pulled straight from Hugging Face into oMLX's model directory. `hf download`
# resumes partial files and skips complete ones, so re-runs are cheap.
mkdir -p "$OMLX_MODEL_DIR"

download_model() { # $1 = HF repo, $2 = local dir name, $3 = human size hint, $4 = optional revision
  local repo="$1" name="$2" hint="$3" rev="${4:-}" dir="$OMLX_MODEL_DIR/$2"
  # Complete = config + weights present and no partial (*.incomplete) files left
  # behind by hf in its per-directory download cache.
  if [[ -f "$dir/config.json" ]] && ls "$dir"/*.safetensors >/dev/null 2>&1 \
     && ! find "$dir/.cache" -name '*.incomplete' 2>/dev/null | grep -q .; then
    ok "Model '$name' already present."
    return 0
  fi
  info "Downloading $repo → $dir ($hint)…"
  hf download "$repo" ${rev:+--revision "$rev"} --local-dir "$dir" || die "Download of $repo failed (re-run to resume)."
  ok "Downloaded $name."
}

download_model "$QWEN38_REPO" "$QWEN38_NAME" "~24 GB"
if [[ "$INSTALL_QWEN4" == "1" ]]; then
  if [[ "$QWEN4_SPLASH" == "1" ]]; then download_model "$QWEN4S_REPO" "$QWEN4S_NAME" "~32 GB" "$QWEN4S_REV"; fi
  if [[ "$QWEN4_OMLX" == "1" ]]; then download_model "$QWEN4_REPO" "$QWEN4_NAME" "~35 GB" "$QWEN4_REV"; fi
  # Splash always decodes with the DFlash2 drafter; oMLX's engine only with QWEN4_SPEC=dflash.
  if [[ "$QWEN4_SPLASH" == "1" || "$QWEN4_SPEC" == "dflash" ]]; then
    if [[ -f "$QWEN4_DRAFT_DIR/config.json" ]]; then
      ok "DFlash drafter already present."
    else
      info "Downloading $QWEN4_DRAFT_REPO → $QWEN4_DRAFT_DIR (~0.8 GB)…"
      hf download "$QWEN4_DRAFT_REPO" --revision "$QWEN4_DRAFT_REV" --local-dir "$QWEN4_DRAFT_DIR" || die "Download of $QWEN4_DRAFT_REPO failed (re-run to resume)."
    fi
  fi
else
  info "Skipping Qwen4-35B-A3B (INSTALL_QWEN4=1 to force it)."
fi

# === oMLX settings ===========================================================
# Server-level (~/.omlx/settings.json): only touch the keys we need.
#   sampling.max_context_window / max_tokens — the global ceiling (per-model
#     settings can only go lower), Claude Code needs >= 48K.
#   server.preserve_mid_system_cache=false — OpenCode/Claude Code send a leading
#     `developer`/`system` pair; with the default (true) oMLX's cache-preservation
#     merges them in a way Qwen's "system only at position 0" template rejects
#     (jundot/omlx#1966, #1908, #1923).
#   cache.enabled=true — tiered RAM+SSD prefix cache (the whole point).
#   cache.ssd_cache_max_size — capped (default 50GB); "auto" grows to half the
#     free disk, which reached ~46 GB within a few weeks of agent use.
#   memory.memory_guard_tier=aggressive — keeps ~2 % RAM free instead of ~8 %.
#     With "balanced" a second ~123K-token request was rejected on 48 GB while
#     Chrome was open (25.6 GB in use + 8.3 GB KV > 30.8 GB ceiling).
info "Writing oMLX server settings ($OMLX_HOME/settings.json)…"
python3 - "$OMLX_HOME/settings.json" "$OMLX_MODEL_DIR" "$OMLX_CONTEXT" "$OMLX_SSD_CACHE" "$OMLX_MEMORY_GUARD" <<'PY'
import json, os, sys
path, model_dir, ctx, ssd_max, guard = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5]
if guard not in ("safe", "balanced", "aggressive"):
    sys.exit(f"OMLX_MEMORY_GUARD must be safe, balanced or aggressive, got {guard!r}")
data = {}
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
data.setdefault("version", "1.0")
srv = data.setdefault("server", {})
srv.setdefault("host", "127.0.0.1"); srv.setdefault("port", 8000)
srv["preserve_mid_system_cache"] = False
mdl = data.setdefault("model", {})
mdl["model_dir"] = model_dir
dirs = mdl.setdefault("model_dirs", [])
if model_dir not in dirs: dirs.insert(0, model_dir)
cache = data.setdefault("cache", {})
cache["enabled"] = True
cache["ssd_cache_max_size"] = ssd_max
mem = data.setdefault("memory", {})
mem["prefill_memory_guard"] = True
mem["memory_guard_tier"] = guard
samp = data.setdefault("sampling", {})
samp["max_context_window"] = max(int(samp.get("max_context_window") or 0), ctx)
samp["max_tokens"] = max(int(samp.get("max_tokens") or 0), 32768)
samp.setdefault("temperature", 1.0); samp.setdefault("top_p", 0.95)
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
PY
ok "Server settings written."

# Per-model (~/.omlx/model_settings.json):
#   mtp_enabled=true        — Lightning MTP: the checkpoint's own MTP head drafts
#                             1..N tokens per verify step (lossless, ~2x decode).
#   mtp_num_draft_tokens    — null = adaptive depth (oMLX picks 1..3 per sequence).
#   max_context_window      — 128K by default; Qwen3.8's KV cache is only ~64 KB/token
#                             (16 of 64 layers are full attention), so this is cheap.
#                             Qwen4 MoE Splash gets its full 256K ($QWEN4_SPLASH_CONTEXT).
#   temperature/top_p/top_k — Qwen3.8 model card, thinking mode. Do NOT lower the
#                             temperature "for reliability": it hurts MTP acceptance
#                             and the 3.8 tool calls are stable at 1.0.
#   is_default              — $DEFAULT_NAME (the fastest installed model) answers
#                             requests without a model id and is what /health reports.
#                             Models are NOT pinned so oMLX can swap gears (LRU).
info "Writing oMLX per-model settings ($OMLX_HOME/model_settings.json)…"
QWEN4_SPLASH_CONTEXT="$QWEN4_SPLASH_CONTEXT" python3 - "$OMLX_HOME/model_settings.json" "$OMLX_CONTEXT" "$DEFAULT_NAME" \
  "$QWEN38_NAME:qwen38" \
  "$( [[ "$QWEN4_OMLX" == "1" ]] && echo "$QWEN4_NAME:qwen4:$QWEN4_SPEC:$QWEN4_DRAFT_DIR" )" \
  "$( [[ "$QWEN4_SPLASH" == "1" ]] && echo "$QWEN4S_NAME:qwen4splash:splash:$QWEN4_DRAFT_DIR" )" <<'PY'
import json, os, sys
path, ctx, default_name = sys.argv[1], int(sys.argv[2]), sys.argv[3]
entries = [a for a in sys.argv[4:] if a]
data = {"version": 1, "models": {}}
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
models = data.setdefault("models", {})
for entry in entries:
    name, role, *extra = entry.split(":", 3)
    m = models.setdefault(name, {})
    m.update({
        "mtp_enabled": True,
        "mtp_num_draft_tokens": None,
        "max_context_window": ctx,
        "temperature": 1.0,
        "top_p": 0.95,
        "top_k": 20,
        "repetition_penalty": 1.0,
        "presence_penalty": 0.0,
        "display_name": {
            "qwen38": "Qwen3.8 6-Bit",
            "qwen4": "Qwen4 MoE MLX",
            "qwen4splash": "Qwen4 MoE Splash",
        }[role],
    })
    if role == "qwen4splash":
        _, draft_dir = extra
        m.pop("mtp_num_draft_tokens", None)
        m.update({
            # oMLX launches `splash serve --offline` for this model and proxies
            # it; Splash streams the n-gram table from SSD itself.
            "external_engine": "splash",
            "dflash_draft_model": draft_dir,
            "mtp_enabled": False,
            "dflash_enabled": False,
            "trust_remote_code": False,
            "max_context_window": int(os.environ["QWEN4_SPLASH_CONTEXT"]),
        })
    if role == "qwen4":
        spec, draft_dir = extra
        m.pop("mtp_num_draft_tokens", None)  # pre-0.8 key, ignored by 0.8.x
        m.update({
            # The tokenizer / chat template ship as Python in the repo.
            "trust_remote_code": True,
            # Keep the 12.8 GB n-gram (PLE) table on SSD and mmap the rows each
            # token needs: 35.2 GB -> 22.4 GB resident, which is what makes it
            # fit next to macOS under the ~36 GB Metal limit of a 48 GB Mac.
            "qwen4_ple_ssd_offload": True,
            # Lightning MTP and DFlash are mutually exclusive in oMLX.
            "mtp_enabled": spec == "mtp",
            "dflash_enabled": spec == "dflash",
            "dflash_draft_model": draft_dir if spec == "dflash" else None,
        })
    # Not pinned on purpose: a pinned model can never be LRU-evicted, so on a
    # 48 GB Mac the other models could not load next to it (Metal caps
    # wired memory at ~37 GB by default). Reload from SSD takes ~5 s.
    m["is_pinned"] = False
# Exactly one default: the fastest installed model.
for name, m in models.items():
    m["is_default"] = name == default_name
data["version"] = 1
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
PY
ok "Per-model settings written."

# --- restart oMLX and wait ---------------------------------------------------
omlx_up() { curl -fsS "$OMLX_URL/health" >/dev/null 2>&1; }
info "Restarting oMLX…"
omlx restart >/dev/null 2>&1 || brew services restart jundot/omlx/omlx >/dev/null 2>&1 || omlx start >/dev/null 2>&1 || true
for _ in $(seq 1 60); do
  omlx_up && break
  sleep 1
done
omlx_up || die "oMLX did not come up on $OMLX_URL. Check ~/.omlx/logs/server.log"
ok "oMLX is up at $OMLX_URL (admin UI: $OMLX_URL/admin)."
models_json="$(curl -fsS "$OMLX_URL/v1/models" 2>/dev/null || echo '{}')"
if grep -q "\"$DEFAULT_NAME\"" <<<"$models_json"; then
  ok "Default model '$DEFAULT_NAME' is served."
else
  warn "Default model not listed yet — oMLX may still be scanning $OMLX_MODEL_DIR. Check $OMLX_URL/admin."
fi
if [[ -d "$OMLX_MODEL_DIR/$OLD_QWEN38_4BIT_NAME" ]]; then
  info "$OLD_QWEN38_4BIT_NAME from an earlier setup is no longer used. Free ~17 GB with: rm -r \"$OMLX_MODEL_DIR/$OLD_QWEN38_4BIT_NAME\""
fi

# --- optional: Ollama fallback -----------------------------------------------
# Only if you need the Ollama API for other tools. NOT recommended as the agent
# driver: since 0.32 Ollama's llama.cpp runner cannot reuse its prompt cache for
# Qwen's hybrid (Gated DeltaNet) attention and re-prefills every agent turn.
if [[ "$INSTALL_OLLAMA_FALLBACK" == "1" ]]; then
  if ! command -v ollama >/dev/null 2>&1; then
    info "Installing Ollama…"; brew install ollama || die "Failed to install Ollama."
  fi
  over="$(ollama --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)"
  if [[ -n "$over" ]] && ! version_ge "$over" "0.34"; then
    warn "Ollama $over < 0.34 (needed for the qwen3.8 MTP tags). Upgrading…"
    brew upgrade ollama || warn "brew upgrade ollama failed; update manually."
  fi
  server_up() { curl -fsS "${OLLAMA_URL}/v1/models" >/dev/null 2>&1; }
  if ! server_up; then
    info "Starting Ollama server in the background…"
    nohup ollama serve >/tmp/ollama-serve.log 2>&1 &
    for _ in $(seq 1 30); do server_up && break; sleep 1; done
    server_up || die "Ollama server did not come up. Check /tmp/ollama-serve.log"
  fi
  if ollama list 2>/dev/null | awk '{print $1}' | grep -qxE "$OLLAMA_NAME(:latest)?"; then
    ok "Ollama fallback '$OLLAMA_NAME' already built."
  else
    info "Pulling $OLLAMA_BASE (~18 GB)…"
    ollama pull "$OLLAMA_BASE" || { warn "Pull failed (stale server?). Restarting and retrying once…"; pkill -f "ollama serve" || true; sleep 2; nohup ollama serve >/tmp/ollama-serve.log 2>&1 & sleep 5; ollama pull "$OLLAMA_BASE" || die "Pull failed twice."; }
    ollama create "$OLLAMA_NAME" -f "$REPO_DIR/Modelfile" || die "ollama create failed."
    ok "Built $OLLAMA_NAME (Ollama fallback)."
  fi
else
  info "Skipping the Ollama fallback (INSTALL_OLLAMA_FALLBACK=1 to add it)."
fi

# --- done --------------------------------------------------------------------
echo
bold "✅ Ready."
echo "Default model:            $DEFAULT_NAME (used by every command below unless you pick another)"
echo "Benchmark:                ./bench.sh"
echo "Run the terminal agent:   bun src/agent.ts"
if [[ "$INSTALL_OPENCODE" == "1" ]]; then
  echo "Run OpenCode:             opencode   (restart after editing opencode.json)"
fi
echo "Claude Code:              ./claude.sh   (Claude models + local models in /model, via LiteLLM)"
echo "Claude Code, local only:  omlx launch claude --model $DEFAULT_NAME"
echo "Models:                   $( [[ "$QWEN4_SPLASH" == "1" ]] && echo "$QWEN4S_NAME (qwen4-moe-splash), " )$( [[ "$QWEN4_OMLX" == "1" ]] && echo "$QWEN4_NAME (qwen4-moe-mlx, $QWEN4_SPEC), " )$QWEN38_NAME (qwen3.8-6bit)"
echo
if [[ "$(sysctl -n iogpu.wired_limit_mb 2>/dev/null || echo 0)" == "0" ]]; then
  warn "Optional, per boot: let the GPU use more than macOS's default ~75% of RAM"
  echo "   sudo sysctl iogpu.wired_limit_mb=$(( mem_gb * 1024 - 6144 ))    # leaves 6 GB for macOS"
fi
