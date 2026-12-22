#!/usr/bin/env bash
#
# chat.sh — family chat: Open WebUI in the browser, answered by the local oMLX.
#
#   ./chat.sh install   # uv + Open WebUI + autostart, on 127.0.0.1 only
#   ./chat.sh expose    # HTTPS for the LAN via Caddy (create the admin account first)
#   ./chat.sh start | stop | status
#   ./chat.sh upgrade   # backup, then `uv tool upgrade open-webui`
#   ./chat.sh backup
#   ./chat.sh terminal install|start|stop|status|upgrade
#                       # Open Terminal in a microsandbox VM: code runs on the Mac
#                       # (not in the browser tab), without internet or LAN access
#
# Open WebUI comes from uv (no Homebrew formula exists for the server); uv and
# Caddy come from Homebrew. Data, key and backups live in
# ~/.mac-local-coding-agent. Idempotent, never uses sudo.
#
# Env toggles:
#   CHAT_PORT=3080        Open WebUI's local port
#   CHAT_HTTPS_PORT=9443  port Caddy serves the LAN on
#   CHAT_HOSTS="a b"      names/IPs for the HTTPS site (default: LAN IP, localhost, <name>.local)
#   TERMINAL_PORT=8010    Open Terminal's local port (127.0.0.1 only)
#   CADDYFILES="a b"      Caddyfiles that get the site block; the first one is reloaded
#
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="$HOME/.mac-local-coding-agent"
DATA="$STATE_DIR/open-webui"
KEY_FILE="$STATE_DIR/openwebui.key"
OFFLINE_MARKER="$STATE_DIR/openwebui.offline"
BACKUP_DIR="$STATE_DIR/backups"
LOG_FILE="$STATE_DIR/open-webui.log"
LABEL="local.mac-coding-agent.open-webui"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
WEBUI_BIN="${UV_TOOL_BIN_DIR:-$HOME/.local/bin}/open-webui"
CHAT_PORT="${CHAT_PORT:-3080}"
CHAT_HTTPS_PORT="${CHAT_HTTPS_PORT:-9443}"
CHAT_URL="http://127.0.0.1:$CHAT_PORT"
OMLX_URL="${OMLX_URL:-http://127.0.0.1:8000}"
CADDYFILES="${CADDYFILES:-/opt/homebrew/etc/Caddyfile $HOME/macvibes/Caddyfile}"
CADDY_MARKER="# family chat (mac-local-coding-agent/chat.sh)"
DEFAULT_CHAT_MODEL="Qwen4-35B-A3B-4bit"

# Open Terminal (code execution for the chat), in a microsandbox VM.
MSB="$(command -v msb || echo /opt/homebrew/bin/msb)"
TERMINAL_NAME="family-chat-terminal"
TERMINAL_VOLUME="family-chat-home"          # /home: one folder per chat user
TERMINAL_IMAGE="ghcr.io/open-webui/open-terminal:latest"
TERMINAL_PORT="${TERMINAL_PORT:-8010}"
TERMINAL_URL="http://127.0.0.1:$TERMINAL_PORT"
TERMINAL_KEY_FILE="$STATE_DIR/open-terminal.key"

bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
info()  { printf '\033[36m▶ %s\033[0m\n' "$*"; }
ok()    { printf '\033[32m✓ %s\033[0m\n' "$*"; }
warn()  { printf '\033[33m! %s\033[0m\n' "$*"; }
die()   { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

up()      { curl -fsS -m 2 "$CHAT_URL/health" >/dev/null 2>&1; }
loaded()  { launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1; }
version() { uv tool list 2>/dev/null | awk '$1 == "open-webui" { sub(/^v/, "", $2); print $2 }'; }

ensure_key() {
  mkdir -p "$STATE_DIR" "$DATA"
  chmod 700 "$STATE_DIR" "$DATA"
  if [[ ! -s "$KEY_FILE" ]]; then
    ( umask 077 && openssl rand -hex 32 >"$KEY_FILE" ) || die "Could not write $KEY_FILE"
  fi
}

# What launchd runs. All settings live here. Open WebUI stores many of them in
# its database on the first start; after that the admin screen wins.
run() {
  ensure_key
  [[ -x "$WEBUI_BIN" ]] || die "Open WebUI is not installed — run ./chat.sh install."
  export DATA_DIR="$DATA"
  WEBUI_SECRET_KEY="$(tr -d '\n' <"$KEY_FILE")"
  export WEBUI_SECRET_KEY

  export OPENAI_API_BASE_URL="$OMLX_URL/v1"
  export OPENAI_API_KEY="omlx"
  export ENABLE_OLLAMA_API=False
  # No model_ids: the picker shows whatever oMLX lists at /v1/models, so a model
  # added to or removed from oMLX needs no change here.
  export OPENAI_API_CONFIGS='{"0":{"enable":true,"model_ids":[]}}'
  # Otherwise only admins see the models and the family gets an empty picker.
  export BYPASS_MODEL_ACCESS_CONTROL=True
  export DEFAULT_MODELS="$DEFAULT_CHAT_MODEL"
  export DEFAULT_MODEL_PARAMS='{"function_calling":"native"}'
  # Code interpreter on in every new chat: without it the model cannot write
  # files (Word, Excel) and says so.
  export DEFAULT_MODEL_METADATA='{"defaultFeatureIds":["code_interpreter"]}'

  # Only the chat's own pages may call the API; the default is any website.
  local origins="http://127.0.0.1:$CHAT_PORT;http://localhost:$CHAT_PORT" host
  for host in $(chat_hosts); do origins="$origins;https://$host:$CHAT_HTTPS_PORT"; done
  export CORS_ALLOW_ORIGIN="$origins"

  # Nothing leaves the machine.
  export ENABLE_WEB_SEARCH=False
  export ENABLE_COMMUNITY_SHARING=False
  export ENABLE_VERSION_UPDATE_CHECK=False
  export ANONYMIZED_TELEMETRY=False
  export DO_NOT_TRACK=true
  export SCARF_NO_ANALYTICS=true
  # Offline only after one online start has fetched what Open WebUI needs.
  if [[ -f "$OFFLINE_MARKER" ]]; then export OFFLINE_MODE=True; fi

  # Whole documents go into the context instead of search snippets; files made
  # by the code interpreter survive a page reload.
  export BYPASS_EMBEDDING_AND_RETRIEVAL=True
  export ENABLE_PYODIDE_FILE_PERSISTENCE=True

  # Extra requests would queue behind each other on the one local model.
  export ENABLE_FOLLOW_UP_GENERATION=False
  export ENABLE_TAGS_GENERATION=False

  export DEFAULT_USER_ROLE=pending
  export USER_PERMISSIONS_WORKSPACE_SKILLS_ACCESS=True
  export USER_PERMISSIONS_WORKSPACE_SKILLS_IMPORT=True

  # After a reboot the VM is stopped; a failure here must not block the chat.
  if terminal_exists; then ( terminal_start ) || true; fi

  cd "$STATE_DIR"
  exec "$WEBUI_BIN" serve --host 127.0.0.1 --port "$CHAT_PORT"
}

terminal_up()      { curl -fsS -m 2 "$TERMINAL_URL/health" >/dev/null 2>&1; }
terminal_state()   { "$MSB" ls 2>/dev/null | awk -v n="$TERMINAL_NAME" '$1 == n { print $(NF-2) }'; }
terminal_exists()  { [[ -x "$MSB" && -n "$(terminal_state)" ]]; }

# Copies the helper scripts that skills call (skills/*/*.py) to /opt/chat-tools
# in the VM. The VM has no network, so skills cannot fetch anything themselves.
terminal_tools() {
  local tool
  "$MSB" exec "$TERMINAL_NAME" -- sh -c 'sudo mkdir -p /opt/chat-tools && sudo chmod 755 /opt/chat-tools' \
    || die "Could not create /opt/chat-tools in $TERMINAL_NAME."
  for tool in "$REPO_DIR"/skills/*/*.py; do
    [[ -f "$tool" ]] || continue
    "$MSB" exec "$TERMINAL_NAME" -- sh -c \
      "sudo tee /opt/chat-tools/$(basename "$tool") >/dev/null && sudo chmod 755 /opt/chat-tools/$(basename "$tool")" \
      <"$tool" || die "Could not copy $(basename "$tool") into $TERMINAL_NAME."
  done
}

terminal_start() {
  terminal_exists || die "Open Terminal is not installed — run ./chat.sh terminal install."
  if terminal_up; then ok "Open Terminal is running on $TERMINAL_URL"; return; fi
  if [[ "$(terminal_state)" != "running" ]]; then
    "$MSB" start "$TERMINAL_NAME" >/dev/null || die "msb start $TERMINAL_NAME failed."
  fi
  # msb boots the VM without the image's entrypoint. The volume hides the
  # image's /home/user, so create it first.
  "$MSB" exec "$TERMINAL_NAME" -- sh -c 'sudo mkdir -p /home/user && sudo chown user:user /home/user' \
    || die "Could not prepare /home/user in $TERMINAL_NAME."
  terminal_tools
  "$MSB" exec -d "$TERMINAL_NAME" -- sh -c \
    'cd /home/user && exec /app/entrypoint.sh run --host 0.0.0.0 --port 8000 >/tmp/open-terminal.log 2>&1' >/dev/null \
    || die "Could not start Open Terminal in $TERMINAL_NAME."
  for _ in $(seq 1 60); do terminal_up && break; sleep 1; done
  terminal_up || die "Open Terminal did not answer on $TERMINAL_URL (msb exec $TERMINAL_NAME -- cat /tmp/open-terminal.log)."
  ok "Open Terminal is running on $TERMINAL_URL"
}

# Creates (or with "replace": recreates) the VM. Files in /home survive.
terminal_create() {
  local key replace=()
  [[ "${1:-}" == "replace" ]] && replace=(--replace)
  key="$(tr -d '\n' <"$TERMINAL_KEY_FILE")"
  # No internet and no LAN from inside: uploaded files and model-written code
  # run there. Multi-user: one Linux account and home folder per chat user
  # (keeps people out of each other's way; it is not a security boundary).
  "$MSB" create "$TERMINAL_IMAGE" -n "$TERMINAL_NAME" ${replace[@]+"${replace[@]}"} -c 2 -m 4G -w /home \
    -p "127.0.0.1:$TERMINAL_PORT:8000" --mount-named "$TERMINAL_VOLUME:/home" \
    -e OPEN_TERMINAL_API_KEY="$key" -e OPEN_TERMINAL_MULTI_USER=true \
    --net-default-egress deny --net-rule "deny@public" >/dev/null \
    || die "msb create $TERMINAL_NAME failed."
}

terminal_install() {
  [[ -x "$MSB" ]] || die "microsandbox (msb) is not installed."
  mkdir -p "$STATE_DIR"
  if [[ ! -s "$TERMINAL_KEY_FILE" ]]; then
    ( umask 077 && openssl rand -hex 32 >"$TERMINAL_KEY_FILE" ) || die "Could not write $TERMINAL_KEY_FILE"
  fi
  if ! terminal_exists; then
    info "Downloading $TERMINAL_IMAGE (~2 GB)…"
    "$MSB" pull "$TERMINAL_IMAGE" >/dev/null || die "msb pull failed."
    "$MSB" volume ls 2>/dev/null | grep -qw "$TERMINAL_VOLUME" \
      || "$MSB" volume create "$TERMINAL_VOLUME" >/dev/null || die "msb volume create failed."
    terminal_create
  fi
  terminal_start
  echo
  bold "Connect it once in Open WebUI: Admin Panel → Settings → Integrations → Open Terminal"
  echo "  URL: $TERMINAL_URL"
  echo "  Key: pbcopy < $TERMINAL_KEY_FILE   (copies it to the clipboard)"
}

terminal_upgrade() {
  terminal_exists || die "Open Terminal is not installed — run ./chat.sh terminal install."
  info "Downloading the current $TERMINAL_IMAGE…"
  "$MSB" pull "$TERMINAL_IMAGE" >/dev/null || die "msb pull failed."
  terminal_create replace
  terminal_start
}

terminal() {
  case "${1:-}" in
    install) terminal_install ;;
    start)   terminal_start ;;
    stop)    "$MSB" stop "$TERMINAL_NAME" >/dev/null || die "msb stop failed."; ok "Open Terminal is stopped." ;;
    upgrade) terminal_upgrade ;;
    tools)   terminal_up || die "Open Terminal is not running — ./chat.sh terminal start."; terminal_tools; ok "Skill helpers copied to /opt/chat-tools." ;;
    status)  if terminal_up; then ok "Open Terminal is running on $TERMINAL_URL"; else warn "Open Terminal is not answering on $TERMINAL_URL (VM: $(terminal_state || true))"; fi ;;
    *) die "usage: ./chat.sh terminal install|start|stop|status|upgrade|tools" ;;
  esac
}

plist_content() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$REPO_DIR/chat.sh</string>
    <string>run</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>CHAT_PORT</key><string>$CHAT_PORT</string>
    <key>CHAT_HTTPS_PORT</key><string>$CHAT_HTTPS_PORT</string>
    <key>CHAT_HOSTS</key><string>${CHAT_HOSTS:-}</string>
    <key>OMLX_URL</key><string>$OMLX_URL</string>
    <key>UV_TOOL_BIN_DIR</key><string>$(dirname "$WEBUI_BIN")</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>Umask</key><integer>63</integer>
  <key>StandardOutPath</key><string>$LOG_FILE</string>
  <key>StandardErrorPath</key><string>$LOG_FILE</string>
</dict>
</plist>
EOF
}

wait_up() { # the first start migrates the database and loads libraries
  for _ in $(seq 1 300); do up && return 0; sleep 1; done
  die "Open WebUI did not answer on $CHAT_URL — see $LOG_FILE"
}

stop() {
  if loaded; then
    launchctl bootout "gui/$UID/$LABEL" || die "Could not stop $LABEL."
    for _ in $(seq 1 30); do loaded || break; sleep 1; done
    loaded && die "$LABEL is still loaded."
  fi
  ok "Open WebUI is stopped."
}

start() {
  [[ -f "$PLIST" ]] || die "Not installed — run ./chat.sh install."
  if ! loaded; then
    up && die "Port $CHAT_PORT is already in use by another program (set CHAT_PORT)."
    launchctl bootstrap "gui/$UID" "$PLIST" || die "launchctl bootstrap failed for $PLIST."
  fi
  wait_up
  ok "Open WebUI is running on $CHAT_URL"
}

install_chat() {
  command -v brew >/dev/null 2>&1 || die "Homebrew is required — run ./setup.sh first."
  if ! command -v uv >/dev/null 2>&1; then
    info "Installing uv…"; brew install uv || die "brew install uv failed."
  fi
  if [[ -z "$(version)" ]]; then
    info "Installing Open WebUI (a few minutes)…"
    uv tool install --python 3.12 open-webui || die "uv tool install open-webui failed."
  fi
  ok "Open WebUI $(version)"
  curl -fsS -m 5 "$OMLX_URL/health" >/dev/null 2>&1 || warn "oMLX is not answering on $OMLX_URL: the chat will list no model until it does."
  ensure_key

  mkdir -p "$(dirname "$PLIST")"
  if [[ ! -f "$PLIST" ]] || [[ "$(plist_content)" != "$(cat "$PLIST")" ]]; then
    stop
    plist_content >"$PLIST"
  fi
  start
  if [[ ! -f "$OFFLINE_MARKER" ]]; then
    info "First start done; restarting in offline mode…"
    touch "$OFFLINE_MARKER"
    stop
    start
  fi

  echo
  bold "Next:"
  echo "1. Open $CHAT_URL and create the admin account (the first account is the admin)."
  echo "2. ./chat.sh expose    # then the family can reach it in the LAN"
}

chat_hosts() {
  if [[ -n "${CHAT_HOSTS:-}" ]]; then printf '%s\n' $CHAT_HOSTS; return; fi
  ipconfig getifaddr en0 2>/dev/null || true
  echo localhost
  printf '%s.local\n' "$(scutil --get LocalHostName)"
}

expose() {
  command -v caddy >/dev/null 2>&1 || die "Caddy is not installed (brew install caddy)."
  up || die "Open WebUI is not running — run ./chat.sh install."
  # Without an account, the first visitor from the LAN would become the admin.
  curl -fsS -m 5 "$CHAT_URL/api/config" \
    | python3 -c 'import json, sys; sys.exit(1 if json.load(sys.stdin).get("onboarding") else 0)' \
    || die "Create the admin account on $CHAT_URL first."

  local sites="" host file main="" backup
  for host in $(chat_hosts); do sites="$sites${sites:+, }https://$host:$CHAT_HTTPS_PORT"; done

  for file in $CADDYFILES; do
    [[ -f "$file" ]] || continue
    main="${main:-$file}"
    if grep -qF "$CADDY_MARKER" "$file"; then ok "$file already has the chat site."; continue; fi
    backup="$file.before-chat"
    cp "$file" "$backup"
    printf '\n%s\n%s {\n\treverse_proxy 127.0.0.1:%s\n}\n' "$CADDY_MARKER" "$sites" "$CHAT_PORT" >>"$file"
    if ! caddy validate --adapter caddyfile --config "$file" >/dev/null 2>&1; then
      cp "$backup" "$file"
      die "Caddy rejected the new block; $file is unchanged."
    fi
    ok "Added the chat site to $file (previous version: $backup)."
  done
  [[ -n "$main" ]] || die "No Caddyfile found in: $CADDYFILES"
  caddy reload --adapter caddyfile --config "$main" || die "caddy reload failed."

  bold "Family chat:"
  for host in $(chat_hosts); do echo "  https://$host:$CHAT_HTTPS_PORT"; done
  echo "Each device must trust Caddy's root certificate (see the README)."
}

backup() {
  [[ -d "$DATA" ]] || die "Nothing to back up: $DATA does not exist."
  local was_running=0 target
  if loaded; then was_running=1; stop; fi
  mkdir -p "$BACKUP_DIR"
  target="$BACKUP_DIR/open-webui-$(date +%Y%m%d-%H%M%S).tgz"
  ( umask 077 && tar -czf "$target" -C "$STATE_DIR" open-webui openwebui.key ) || die "Backup failed."
  ok "Backup: $target"
  if (( was_running )); then start; fi
}

upgrade() {
  local old was_running=0
  old="$(version)"
  [[ -n "$old" ]] || die "Not installed — run ./chat.sh install."
  if loaded; then was_running=1; fi
  stop
  backup
  info "Upgrading Open WebUI $old…"
  uv tool upgrade open-webui || die "Upgrade failed; still on $(version). Start again with ./chat.sh start."
  ok "Open WebUI $old → $(version)"
  if (( was_running )); then start; fi
  echo "Roll back: ./chat.sh stop, uv tool install --python 3.12 --force open-webui==$old, restore the backup into $STATE_DIR."
}

status() {
  local v
  v="$(version)"
  echo "Version:  ${v:-not installed}"
  if up; then ok "Running on $CHAT_URL"; else warn "Not answering on $CHAT_URL"; fi
  echo "Data:     $DATA"
  echo "Log:      $LOG_FILE"
}

case "${1:-}" in
  install) install_chat ;;
  expose)  expose ;;
  start)   start ;;
  stop)    stop ;;
  status)  status ;;
  upgrade) upgrade ;;
  backup)  backup ;;
  run)     run ;;
  terminal) terminal "${2:-}" ;;
  *) die "usage: ./chat.sh install|expose|start|stop|status|upgrade|backup|terminal …" ;;
esac
