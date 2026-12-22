# AGENTS.md

Guidance for AI coding agents (and humans) working in this repo.

## What this is

A **local-only, $0** AI coding toolkit. Everything runs against oMLX on
`http://localhost:8000/v1` (OpenAI-compatible) / `http://localhost:8000/v1/messages`
(Anthropic-compatible). No cloud providers, no API keys, nothing leaves the
machine. Keep it that way. The one opt-in exception is `claude.sh`: it routes
Claude Code through LiteLLM (`litellm.yaml`, 127.0.0.1:4100) so `claude-*`
requests reach Anthropic on the user's own claude.ai login while the local
models stay on oMLX; `litellm_hooks.py` keeps that login away from oMLX.
LiteLLM must keep a `master_key` (random, `~/.mac-local-coding-agent/litellm.key`):
without one every endpoint is open to local processes and, via CORS, to web
pages. Never pin LiteLLM 1.82.7, 1.82.8 or 1.107.0 (malicious PyPI releases).

`chat.sh` runs Open WebUI as a family chat against oMLX. It listens on
127.0.0.1:3080 only; the LAN reaches it through Caddy (HTTPS, port 9443). Keep
web search, community sharing, version checks and telemetry off, and keep
`expose` refusing while no admin account exists.

## Stack & conventions

- **Runtime:** Bun (not Node). Use `Bun.file`, `Bun.write`, `Bun.spawn`, and
  Bun's native `fetch` rather than reaching for libraries.
- **Language:** TypeScript, strict mode. No `any`, no implicit `any`, no
  unchecked index access. Prefer `readonly` and explicit return types.
- **Style:** Functional and dependency-free. Do **not** add runtime dependencies
  unless explicitly asked — this project ships with none.
- **Errors:** Handle them explicitly. Surface failures with clear messages;
  don't swallow exceptions silently.
- **Shell:** `setup.sh`, `bench.sh` and `chat.sh` must stay `bash -n` clean, idempotent,
  and must never require `sudo` (print the command instead).
- **Frontend (when applicable):** React + Tailwind CSS, deploy target GitHub Pages.
- **Files:** When emitting a file, output the **complete** file with its path on
  the code-fence info line, e.g. ` ```ts src/foo.ts `.

## Local model map

| Key (`/model`) | oMLX model id | When to use |
| --- | --- | --- |
| `qwen4-moe-splash` | `Qwen4-35B-A3B-4bit` | **Default.** Qwen4 MoE Splash: Qwen4 35B MoE, 3B active, served by **Splash** (DFlash2) behind oMLX — fastest (~125 tok/s). Installed by plain `./setup.sh` on 48 GB+. |
| `qwen4-moe-mlx` | `Qwen4-35B-A3B-oQ4e-mtp` | Qwen4 MoE MLX: same model, oQ4e + MTP on oMLX's MLX engine (~100 tok/s). (`QWEN4_ENGINE=omlx` or `both`) |
| `qwen3.8-6bit` | `Qwen3.8-27B-oQ6e-mtp` | Qwen3.8 6-Bit: 27B dense, oQ6 (near-lossless) + Lightning MTP (~27 tok/s) — most reliable tool-calling, hard refactors. Always installed; default when Qwen4 is not installed (`INSTALL_QWEN4=0`, < 48 GB). |

Notes:
- The default model lives in one place per tool: `is_default` in
  `~/.omlx/model_settings.json` (oMLX, `/health`, `bench.sh`),
  `DEFAULT_MODEL_KEY` in `src/local-llm.ts`, `model`/`small_model` in
  `opencode.json` and the first row of `LOCAL_MODELS` in `claude.sh`. The
  `/model` keys are also the LiteLLM aliases (`litellm.yaml`) and the
  `claude.sh` picker ids — keep all of them in sync.
- Server = **oMLX 0.8.6+** (brew tap `jundot/omlx`) plus **Splash 1.7.6+**
  (brew tap `incoai/tap`) for Qwen4. Lightning MTP, the
  RAM+SSD prefix cache and Qwen-recommended sampling are configured per model in
  `~/.omlx/model_settings.json` by `setup.sh`; the admin UI is at `/admin`.
- Context window: 256K (262144) for Qwen4 MoE Splash (`QWEN4_SPLASH_CONTEXT`),
  128K for the other models (`OMLX_CONTEXT`). Splash behind oMLX is the
  fastest measured setup; keep it the default.
- **Do not lower the temperature** for "reliability": Qwen 3.8's tool calls are
  stable at the model-card defaults (1.0 / 0.95 / top_k 20) and MTP acceptance
  drops at low temperature.
- Ollama is a **fallback only** for Ollama-only tools (`INSTALL_OLLAMA_FALLBACK=1`,
  not in `opencode.json`): since 0.32 it
  re-prefills the whole prompt on every request for Qwen's hybrid attention.
- `tools: true` is required per-model in `opencode.json` or tools never fire.

## Security & git hygiene

- **Never commit secrets.** No `.env`, tokens, or keys (`.gitignore` covers
  `.env*`). This is a local-only setup; there should be nothing secret to commit
  in the first place — keep it that way.
- **Don't push without asking.** `git commit` and `git push` are set to `ask` in
  `opencode.json`. Confirm with the human before committing or pushing.
- `rm`, `curl`, `wget` prompt; `rm -rf` and `sudo` are denied.
