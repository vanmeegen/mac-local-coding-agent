# mac-local-coding-agent

A **fully local, private, $0** AI coding setup for an Apple Silicon Mac,
tuned for an **M5 Pro with 48 GB** (works on any M-series with 32 GB+).
No cloud providers, no API keys, nothing leaves the machine — unless you
opt into `claude.sh`, which puts your Claude subscription models next to the
local ones in Claude Code.

It gives you five things:

1. **`src/local-llm.ts`** — a dependency-free TypeScript client for a local,
   OpenAI-compatible LLM server (oMLX), using only Bun's native `fetch`.
2. **`src/agent.ts`** — a minimal terminal coding agent (REPL) built on that client.
3. **`opencode.json`** — a ready-to-use [OpenCode](https://opencode.ai) config
   wired to oMLX, with Qwen4 MoE Splash as the default model.
4. **`bench.sh`** — a 30-second tok/s check (prefill, prefix-cache hit, decode).
5. **`claude.sh`** — Claude Code with the Claude models *and* the local models
   in one `/model` picker (via a LiteLLM proxy).

Everything talks to oMLX's OpenAI-compatible endpoint at
`http://localhost:8000/v1` (it also serves Anthropic's `/v1/messages`, which
is how Claude Code / the Claude Agent SDK connect — see below).

## What we run (Dec 2026)

- **Model: Qwen4 35B MoE** (`Qwen4-35B-A3B-4bit`, 3B active). Very good coding
  and tool-calling results in daily use, at ~125 tok/s on an M5 Pro 48 GB.
- **Engine: Splash behind oMLX.** This pairing is the fastest we measured —
  ahead of oMLX's own MLX engine (~100 tok/s) and of Splash with a GGUF (see
  the table under [The models](#the-models)). oMLX stays the single endpoint.
- **Context: 256K** (262,144 tokens, the model's full window) for Qwen4 Splash;
  the other two models stay at 128K.
- **Fallback: Qwen3.8 6-Bit** (~27 tok/s) for hard refactors. Qwen3.8 4-Bit,
  Qwen3.6 and Ollama are no longer installed.
- **Claude Code:** `./claude.sh` adds the local models to Claude's `/model`
  list through LiteLLM 1.110.4, protected by its own random key.

## One-shot install

On a fresh Mac (Apple Silicon), clone and run the bootstrap script. It installs
Homebrew (if needed), Bun, the Hugging Face CLI, **oMLX 0.8.6+**, **Splash**,
OpenCode, downloads the models, writes the oMLX settings (Splash / Lightning
MTP, 256K context for Qwen4 Splash and 128K for the other models,
Qwen-recommended sampling) and restarts the server:

```sh
git clone https://github.com/vanmeegen/mac-local-coding-agent
cd mac-local-coding-agent
./setup.sh
```

`setup.sh` is **idempotent** — re-running it skips anything already installed
and re-applies the settings without clobbering unrelated keys.

**Without any parameters you get the fastest setup:** Qwen4-35B-A3B 4-bit,
served by Splash with its DFlash2 drafter behind oMLX (~125 tok/s on an M5 Pro
48 GB), is made the default model for oMLX, the terminal agent, OpenCode,
`claude.sh` and `bench.sh`. Qwen3.8 6-Bit (`qwen3.8-6bit`, dense 27B,
near-lossless, ~27 tok/s) is installed next to it. Downloads: **~33 GB**
(Qwen4 + drafter) + **~24 GB** (Qwen3.8-27B). Without 48 GB RAM Qwen4 is
skipped and Qwen3.8 6-Bit is the default (under 36 GB it needs the raised GPU
memory limit, see Gotchas); without an M3+ on macOS 26.4+ Qwen4 runs on oMLX's
MLX engine instead of Splash. Options:

```sh
INSTALL_QWEN4=0 ./setup.sh             # no Qwen4: Qwen3.8 6-Bit is the default
QWEN4_ENGINE=omlx ./setup.sh           # Qwen4 MoE MLX: oQ4e + MTP on oMLX's own engine (~100 tok/s)
QWEN4_ENGINE=both ./setup.sh           # both Qwen4 MoE variants (Splash stays the default)
INSTALL_OLLAMA_FALLBACK=1 ./setup.sh   # + Ollama 0.34 with qwen3.8-coder (for Ollama-only tools)
INSTALL_OPENCODE=0 ./setup.sh          # skip OpenCode
```

Prefer to install by hand? `setup.sh` is short and readable — it documents every
step it automates (Homebrew → Bun → hf → oMLX → OpenCode → model download →
`~/.omlx/settings.json` + `~/.omlx/model_settings.json` → `omlx restart`).

## Quickstart

**Benchmark first** (so you know what "normal" looks like on your box):

```sh
./bench.sh                      # default model (Qwen4 MoE Splash)
./bench.sh Qwen3.8-27B-oQ6e-mtp # any other oMLX model
```

**Terminal agent:**

```sh
bun src/agent.ts                 # start the REPL (Qwen4 MoE Splash)
bun src/agent.ts src/foo.ts      # preload files into context
```

Inside the REPL: `@path` inlines a file, `/run <cmd>` feeds command output back
to the model, `/write <path>` saves the last code block, `/model qwen4-moe-splash|qwen4-moe-mlx|qwen3.8-6bit`
switches models, `/help` lists everything. If the default model is not
installed, the agent picks the fastest one that is.

**OpenCode:**

```sh
cp opencode.json ~/.config/opencode/   # setup.sh already does this
opencode
```

Restart OpenCode after editing `opencode.json` — config changes are read at
startup.

**Claude Code with Claude and local models side by side:**

```sh
./claude.sh                    # starts on Qwen4 MoE Splash; /model lists Opus, Fable, Sonnet, Haiku + the local models
./claude.sh --model opus       # start on a Claude model (any claude argument works)
omlx launch claude --model Qwen4-35B-A3B-4bit   # local only: nothing leaves the machine
```

The `/model` picker in `./claude.sh` (captured on the reference machine):

```
    1. Default (recommended)  Opus 5.5 · Best for everyday, complex tasks
    2. Opus                   Opus 5.5 · Best for everyday, complex tasks
    3. Fable                  Fable 5.2 · Most capable for your hardest and longest-running tasks
    4. Sonnet                 Sonnet 5.5 · Efficient for routine tasks
    5. Haiku                  Haiku 5.5 · Fastest for quick answers
  ❯ 6. Qwen4 MoE Splash ✔     Local · Qwen4 35B-A3B via Splash · ~125 tok/s
    7. Qwen4 MoE MLX          Local · Qwen4 35B-A3B on oMLX · ~100 tok/s
    8. Qwen3.8 6-Bit          Local · Qwen3.8 27B, near-lossless · ~27 tok/s
```

How it works: `claude.sh` starts a [LiteLLM](https://docs.litellm.ai) proxy on
`127.0.0.1:4100` (`litellm.yaml`, own venv under `~/.mac-local-coding-agent`,
pinned version, installed by `setup.sh` when Claude Code is present) and points
Claude Code at it. `claude-*` requests go unchanged to Anthropic with your
claude.ai login (your subscription, as in a plain `claude`); the local model
ids go to oMLX. `litellm_hooks.py` drops your login from every non-Claude
request, so oMLX never sees it. LiteLLM itself only answers requests that carry
its own random key (`~/.mac-local-coding-agent/litellm.key`, generated by
`claude.sh`), so neither other local programs nor web pages can use it. The labels come from Claude Code's
`modelPicker` setting, passed with `--settings` for this session only — a plain
`claude` is not changed. Good to know:

- Switching models mid-conversation works in both directions (tested Qwen4 →
  Sonnet → Qwen4 with the history intact); Claude Code asks for confirmation
  because the new model re-reads the whole conversation.
- Pick a local model with `s` (*this session only*), not Enter: Enter saves it
  as the default for new sessions, and a plain `claude` cannot reach it.
- Local models have a 128K window (Claude: 1M). A conversation already longer
  than that cannot continue on a local model.
- Remote Control is off in these sessions (Claude Code disables it whenever
  `ANTHROPIC_BASE_URL` points elsewhere). Anthropic does not support non-Claude
  models behind a gateway — the local rows are on you, the Claude rows are
  regular subscription traffic.

Scripted / CI use of OpenCode: close stdin (`opencode run … </dev/null`),
otherwise `opencode run` can sit waiting on the terminal before it sends the
first request.

## The models

| Role | oMLX model id | Notes |
| --- | --- | --- |
| **Qwen4 MoE Splash** (`qwen4-moe-splash`) | `Qwen4-35B-A3B-4bit` | **Default.** Qwen4 MoE (Dec 2026, Apache 2.0), 35 B total / 3 B active plus a 20 B n-gram embedding table. **Fastest option:** oMLX hands this model to the [Splash](https://github.com/incoai/splash) engine (`external_engine: splash`, DFlash2 drafter, n-gram table streamed from SSD). Same endpoint and model id as every other model. No dense Qwen4 has been released yet. |
| Qwen4 MoE MLX (`qwen4-moe-mlx`) | `Qwen4-35B-A3B-oQ4e-mtp` | Same model as oMLX's calibrated oQ4e with Lightning MTP on oMLX's own engine; ~22 GB resident with `qwen4_ple_ssd_offload`. Needs `--with-grammar` (setup.sh does it) and `trust_remote_code` (pinned, reviewed revision). |
| Qwen3.8 6-Bit (`qwen3.8-6bit`) | `Qwen3.8-27B-oQ6e-mtp` | Qwen3.8-27B (Aug 2026, Apache 2.0, 262K context, vision), dense, in oMLX's calibrated mixed-precision oQ6 (~24 GB, near-lossless) **with its MTP head kept** so Lightning MTP can draft tokens. Best tool-calling reliability of anything that fits 48 GB — testers report zero failed tool calls over multi-hour agent sessions. ~27 tok/s; use it for hard refactors, or as the default without Qwen4. (Earlier versions also installed the oQ4 build, `Qwen3.8-27B-oQ4e-mtp`, only ~10 % faster; `setup.sh` no longer does.) |

Qwen4 decode on an M5 Pro 48 GB (20-core GPU), real code, cold prompts, tok/s:

| Engine | 512-token codegen | 4k | 16k | 76k ctx | 76k TTFT |
| --- | --- | --- | --- | --- | --- |
| Splash, mlx-community 4-bit (via oMLX) | 129 | 137 | 123 | 112 | 31 s |
| Splash, same, standalone | 140 | 127 | 122 | 123 | 32 s |
| Splash, unsloth UD-Q4_K_M GGUF | 118 | 114 | 111 | 103 | 31 s |
| oMLX MLX engine, oQ4e + MTP | 101 | 112 | 103 | 82 | 33 s |
| Qwen3.8-27B oQ4e + MTP (for scale; oQ6e ~10 % slower) | — | 27 | 33 | 23 | 215 s |

There is no small Qwen 3.8: the family is 27B dense, a 176B MoE (needs 163 GB)
and an API-only Max. Qwen 3.8 has no "Coder" variant either — the base model
was trained for agentic coding and evaluated with the Claude Code harness
(SWE-bench Pro 61.7, Terminal-Bench 2.1 73.0).

### Why this quant

oQ is oMLX's data-driven mixed-precision format: it calibrates per-layer
sensitivity and spends extra bits where they matter (lm_head, attention
projections) while keeping the bulk at 4 bits. On Qwen3.5-35B it scored
*higher* than plain 4-bit mlx-lm on MMLU/HumanEval/MBPP. The `-mtp` suffix
means the checkpoint keeps the model's own multi-token-prediction head, which
plain mlx-community conversions strip — without it there is no speculative
decoding.

## Why oMLX (and not Ollama) — updated September 2026

This repo used to recommend Ollama. That advice is obsolete for agent work on
Qwen; three things changed:

1. **Ollama ≥ 0.32 lost its prompt cache for Qwen 3.5/3.6/3.8.** Its
   llama.cpp runner cannot checkpoint Qwen's hybrid Gated-DeltaNet attention
   and logs *"forcing full prompt re-processing due to lack of cache data"* on
   every request. An agent harness sends 20–40k tokens per turn, so every turn
   pays a full prefill — minutes of time-to-first-token on an M5 Pro. (Measured
   in the sister project macvibes, which had to pin Ollama 0.30.8.) Ollama
   doesn't pass the llama.cpp flags that would help through.
2. **oMLX has the cache Ollama lost — and then some.** A block-based prefix
   cache in RAM with an SSD cold tier: after the first turn, the system prompt
   and the whole conversation prefix are restored from cache (96 % hit rate in
   a real OpenCode session), so time-to-first-token is seconds, not minutes.
   Copy-on-write means branching conversations don't recompute either.
3. **Lightning MTP.** oMLX 0.6 runs the model's own MTP head as a lossless
   speculative drafter with adaptive depth (1–3 tokens per verify step). On an
   M3 Ultra it took Qwen3.6-27B from 35 → 55 tok/s and 35B-A3B from 90 → 140.
   The verify kernels are ported from MTPLX and use the M5 GPU's tensor units.

On top of that oMLX gives you: native `/v1/messages` (Claude Code / Agent SDK
connect without a LiteLLM shim), a one-click Claude Code / OpenCode / Codex /
Pi integration, per-model settings in a web UI (`http://localhost:8000/admin`),
TurboQuant KV compression for very long contexts, NAX kernels for M5 prefill,
and an INT8-activation prefill path for Qwen on M5 (+34 % prefill, 0.7.0-dev).

What about the others?

- **`mlx_lm.server`** — no. Its KV cache grows unbounded during agent sessions
  and takes the GPU driver down with it (ml-explore/mlx-lm #883, #1390, #1672),
  `--max-kv-size` never made it into the server, tool-call parsing for plain
  Qwen templates is still broken, and its `--draft-model` flag cannot drive
  an MTP head.
- **MTPLX** — the fastest published decode numbers (63 tok/s on Qwen3.8-27B
  4-bit on an M5 Max, 2.24x over baseline, exact rejection sampling so it is
  lossless at any temperature) and the same Anthropic + OpenAI endpoints. It
  has no KV quantization, no multi-model, and a simpler session cache. Worth a
  10-minute A/B if raw tok/s is all you care about: `brew install
  youssofal/mtplx/mtplx && mtplx start`.
- **LM Studio** — fine GUI fallback: MTP stable since 0.4.14, mlx-engine
  1.8.5 checkpoints KV cache to disk for agent workflows, serves both API
  styles. Less control than oMLX's per-model settings.
- **Rapid-MLX** — strong feature list (radix prompt cache, TurboQuant KV, 17
  tool parsers) but no M5 support documented as of August 2026.

## What to expect on an M5 Pro 48 GB

Decode is memory-bandwidth-bound (M5 Pro: 307 GB/s; M5 Max: 614 GB/s), prefill
is compute-bound and 3–4x faster on M5 than M4 thanks to the per-core Neural
Accelerators (needs macOS 26.2+).

<!-- BENCH:START -->
Measured with `./bench.sh` on this repo's reference machine (MacBook Pro
M5 Pro 18-core, 48 GB, macOS 26.6.2, Lightning MTP adaptive, 8.2k-token
prompt, 256 generated tokens, no `iogpu.wired_limit_mb` tweak). Rows are oMLX
0.6.4 unless marked:

| Model | Cold prefill | Cached prefill (same prefix) | Decode |
| --- | --- | --- | --- |
| `Qwen3.8-27B-oQ4e-mtp`, oMLX 0.7.0 | 460–469 tok/s (17.6 s) | 0.34 s (52x) | **37.3–43.1 tok/s** |
| `Qwen3.8-27B-oQ4e-mtp` | 458 tok/s (18.0 s) | 0.57 s (32x) | 30.9–33.8 tok/s |
| `Qwen3.8-27B-oQ4e-mtp`, MTP off | — | — | 16.5 tok/s |
| `Qwen3.8-27B-oQ6e-mtp` | 412 tok/s (20.0 s) | 0.63 s (32x) | 27.8 tok/s |

So Lightning MTP is worth **1.9x** on decode, and the oQ6e variant costs
only ~10 % decode (not the 30 % you'd expect from weight size alone, because
MTP acceptance is slightly higher on the better quant).

Real harness turns against the same server (one file-write task, Qwen3.8-27B oQ4e):

| Harness | Prompt tokens / turn | Turn 1 (cold) | Turn 2 (cache hit) | Total |
| --- | --- | --- | --- | --- |
| OpenCode 1.17 | ~7.5k | 24 s | 5 s | 31 s |
| Claude Code (`claude -p`, Agent SDK) | ~23k | 57 s | 4 s | 61 s, `cache_read_input_tokens: 22528` |

The second turn is fast in both because the whole prefix comes from the
cache; Claude Code's bigger system prompt only costs once per session.
<!-- BENCH:END -->

Rules of thumb: the Qwen4 MoE (3 B active) decodes ~4x faster than the dense 27B; an
M5 Max (2x the memory bandwidth) roughly doubles all decode numbers.

## Gotchas

- **`tools: true` is required.** Each model in `opencode.json` must set it or
  tools never fire.
- **Sampling: leave it at the Qwen3.8 defaults** (temperature 1.0, top_p 0.95,
  top_k 20, thinking mode). Lowering the temperature does not make Qwen 3.8's
  tool calls more reliable, and it *lowers* MTP draft acceptance, i.e. makes
  decode slower. Both the client and the oMLX per-model settings are set
  accordingly by `setup.sh`.
- **Thinking mode is on** and Qwen 3.8 handles it cleanly (3.6 needed it off to
  avoid loops). If a task is simple and you want speed, cap it per model in the
  oMLX admin UI (*thinking budget*) rather than disabling it.
- **Context.** `setup.sh` sets 256K for Qwen4 MoE Splash
  (`QWEN4_SPLASH_CONTEXT=…`) and 128K for the other models (`OMLX_CONTEXT=…`).
  `claude.sh` still tells Claude Code 128K for local models
  (`CLAUDE_CODE_MAX_CONTEXT_TOKENS=262144 ./claude.sh` to use the full window).
  Qwen 3.8's KV cache costs only ~64 KB per token (16 of 64 layers are full
  attention), so 128K is ~8 GB — fine next to the 22 GB oQ6e. Claude Code
  needs at least 48K.
- **Memory headroom / switching gears.** macOS lets the GPU wire only ~75 %
  of RAM by default (37.4 GB of 48). Each model fits on its own with 128K
  context, but Qwen4 (24 GB) and Qwen3.8 6-Bit (22 GB) do **not** fit next to
  each other, so oMLX evicts the idle one when you switch models (LRU, ~5 s
  reload from SSD).
  That is why `setup.sh` does not pin any model — a pinned model can never be
  evicted and the second one would fail with a 507. If you want both resident
  (instant switching), raise the limit per boot:
  `sudo sysctl iogpu.wired_limit_mb=43008` (leaves 6 GB for macOS).
- **`preserve_mid_system_cache: false`** in `~/.omlx/settings.json` (written by
  `setup.sh`). OpenCode and Claude Code send a leading `developer`/`system`
  pair; with the default `true`, oMLX's cache preservation merges them in a way
  Qwen's "system message only at position 0" template rejects
  (jundot/omlx#1966, #1908, #1923).
- **First request after a restart is slow** (model load ≈ 5 s from SSD plus
  the cold prefill). Models stay resident afterwards until another one needs
  the memory.
- **Ollama fallback** (`INSTALL_OLLAMA_FALLBACK=1`) builds `qwen3.8-coder`
  from the library `qwen3.8:27b-mtp-q4_K_M` tag with `num_ctx 65536`. Use it
  only for tools that speak Ollama-only APIs — not as the agent driver (see
  above); it is not wired into OpenCode.

## Which harness

- **OpenCode** (this repo's default): model-agnostic, per-agent model config,
  LSP, skills, reads Qwen's reasoning fields. Its system prompt is bigger than
  Pi's, but with oMLX's prefix cache you pay it once per session.
- **Pi** (`pi.dev`): system prompt + 4 tools under ~1,000 tokens — the least
  prefill per turn and the fastest median turn time in harness comparisons.
  `omlx launch pi` sets it up.
- **Claude Code / Claude Agent SDK**: `./claude.sh` (Claude + local, see
  Quickstart) or local-only via oMLX's `/v1/messages`. It sends the largest system prompt and tool set of the three
  (roughly 2–3x the input tokens per session of Codex or Qwen-Code in
  published comparisons), so the prefix cache is essential. `omlx launch claude`
  sets the right env for local-only use — the important ones if you wire it
  yourself:

  ```sh
  ANTHROPIC_BASE_URL=http://localhost:8000
  ANTHROPIC_AUTH_TOKEN=omlx            # or your oMLX api key
  ANTHROPIC_API_KEY=                   # empty
  ANTHROPIC_DEFAULT_OPUS_MODEL=Qwen4-35B-A3B-4bit
  ANTHROPIC_DEFAULT_SONNET_MODEL=Qwen4-35B-A3B-4bit
  ANTHROPIC_DEFAULT_HAIKU_MODEL=Qwen4-35B-A3B-4bit
  CLAUDE_CODE_SUBAGENT_MODEL=Qwen4-35B-A3B-4bit
  CLAUDE_CODE_ATTRIBUTION_HEADER=0     # per-request header breaks prefix caching
  CLAUDE_CODE_MAX_CONTEXT_TOKENS=131072
  CLAUDE_CODE_AUTO_COMPACT_WINDOW=131072
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
  API_TIMEOUT_MS=3000000
  ```

## Family chat (Open WebUI)

A browser chat for the household on the same local model: accounts per person,
PDF and Excel upload and download, `SKILL.md` skills, HTML/SVG artifacts.

```sh
./chat.sh install   # uv + Open WebUI, autostart at login, this Mac only
                    # open http://127.0.0.1:3080 and create the admin account
./chat.sh expose    # https://<mac>:9443 for the LAN, through Caddy
./chat.sh upgrade   # backup, then upgrade Open WebUI (uv); brew upgrade does the rest
./chat.sh status | stop | start | backup
```

Once, in the admin panel:

1. Create one account per person, then turn signup off.
2. The model picker offers every model oMLX serves (it asks oMLX for the
   list), with **Qwen4 MoE Splash** as the default. To hide one from the
   family, hide it under Admin Panel → Settings → Models. Switching can push
   the other model out of memory, so the next answer waits for a reload.
3. Check that users have "Skills Access", "Import Skills" and the code
   interpreter (`chat.sh` sets these on the first start).

**Code execution on the Mac (Open Terminal).** The built-in code interpreter
runs in the browser tab and stops when that tab loses its connection.
`./chat.sh terminal install` runs Open Terminal in a microsandbox VM instead
(2 CPUs, 4 GB, no internet or LAN access from inside, one home folder per chat
user). Connect it once under Admin Panel → Settings → Integrations → Open
Terminal with the URL and key the command prints. `./chat.sh terminal upgrade`
fetches the current image; files in the home folders are kept. Its user
separation is not a security boundary: give access only to people who may see
each other's files.

Skills live in `skills/`; import a skill's `SKILL.md` as ZIP under Workspace →
Skills. A skill's helper script (`skills/*/*.py`, for example `pdftool.py` of
`pdf-bearbeiten`) is copied to `/opt/chat-tools` in the VM on every terminal
start, or right away with `./chat.sh terminal tools`.

On each family device, install and trust Caddy's root certificate
(`pki/authorities/local/root.crt` in Caddy's storage, here
`~/macvibes/caddy-storage/`), and give the Mac a fixed IP in the router.

Settings in `chat.sh` seed the database on the first start; afterwards the admin
panel wins. Data, key and backups are in `~/.mac-local-coding-agent/`; a backup
contains everyone's chats. Database migrations are one-way, so a rollback needs
the old version **and** its backup.

Limits: one model for everyone (requests queue), scanned PDFs have no text to
read, and the Mac must be on and logged in. The server is configured without
cloud connections, but code and artifacts run in each person's browser and could
load things from the internet.

## License

See [LICENSE](./LICENSE).
