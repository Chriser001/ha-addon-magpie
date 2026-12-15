#!/usr/bin/env bash
# Magpie Home Assistant add-on entrypoint.
#
# Binary-separated wrapper:
#   - the magpie binary lives in /data/bin/magpie (volume), NOT in the image;
#   - first start fetches the release for the chosen channel from the
#     usemagpie.ai feed (SHA-256 verified, same source as install.sh);
#   - later starts reuse the binary; magpie updates itself in place (same PID,
#     re-exec) for the configured update channel;
#   - add-on options come from /data/options.json (HA Supervisor), with env
#     fallbacks so the same image also runs as a plain container.
set -euo pipefail

DATA="${MAGPIE_DATA_DIR:-/data}"
BIN_DIR="$DATA/bin"
BIN="$BIN_DIR/magpie"
OPTIONS="$DATA/options.json"
FEED_BASE="${MAGPIE_FEED_BASE:-https://usemagpie.ai}"

CHANNEL="${MAGPIE_UPDATE_CHANNEL:-stable}"
AUTO_DOWNLOAD="${MAGPIE_AUTO_DOWNLOAD:-true}"
AUTO_RESTART="${MAGPIE_AUTO_RESTART:-false}"
GATEWAY_KEY="${MAGPIE_GATEWAY_KEY:-}"
WEB_KEY="${MAGPIE_WEB_KEY:-}"
PUBLIC_URL="${MAGPIE_PUBLIC_URL:-}"
GIT_MIRROR="${MAGPIE_GIT_MIRROR:-}"
NO_ACCOUNTS="${MAGPIE_NO_ACCOUNTS:-false}"

if [ -f "$OPTIONS" ]; then
  while IFS=$'\t' read -r k v; do
    case "$k" in
      CHANNEL) CHANNEL="$v" ;;
      AUTO_DOWNLOAD) AUTO_DOWNLOAD="$v" ;;
      AUTO_RESTART) AUTO_RESTART="$v" ;;
      GATEWAY_KEY) GATEWAY_KEY="$v" ;;
      WEB_KEY) WEB_KEY="$v" ;;
      PUBLIC_URL) PUBLIC_URL="$v" ;;
      GIT_MIRROR) GIT_MIRROR="$v" ;;
      NO_ACCOUNTS) NO_ACCOUNTS="$v" ;;
    esac
  done < <(node -e '
const fs = require("fs");
const o = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
const one = (v) => String(v == null ? "" : v).replace(/[\r\n\t]+/g, " ");
const emit = (k, v) => console.log(k + "\t" + one(v));
emit("CHANNEL", o.update_channel || "stable");
emit("AUTO_DOWNLOAD", o.auto_download === false ? "false" : "true");
emit("AUTO_RESTART", o.auto_restart === true ? "true" : "false");
emit("GATEWAY_KEY", o.gateway_key || "");
emit("WEB_KEY", o.web_key || "");
emit("PUBLIC_URL", o.public_url || "");
emit("GIT_MIRROR", o.git_mirror || "");
emit("NO_ACCOUNTS", o.no_accounts === true ? "true" : "false");
' "$OPTIONS")
fi

case "$(uname -m)" in
  aarch64|arm64) ARCH=arm64 ;;
  x86_64|amd64)  ARCH=amd64 ;;
  *) echo "[wrapper] unsupported arch $(uname -m)" >&2; exit 1 ;;
esac
FILE="magpie-cli-linux-${ARCH}"

mkdir -p "$DATA/config/magpie" "$DATA/cache" "$DATA/data" "$DATA/state" "$DATA/home" "$BIN_DIR"

fetch_binary() {
  local channel="$1"
  local tmp="$BIN_DIR/magpie.download"
  local feed ver url sha actual
  echo "[wrapper] fetching release info from $FEED_BASE/api/latest?channel=$channel" >&2
  feed="$(curl -fsSL --retry 3 --connect-timeout 15 -m 60 "$FEED_BASE/api/latest?channel=$channel")" || return 1
  IFS=$'\t' read -r ver url sha < <(printf '%s' "$feed" | node -e '
let s = "";
process.stdin.on("data", d => s += d).on("end", () => {
  const j = JSON.parse(s);
  const a = j.assets && j.assets[process.argv[1]];
  if (!a || !a.url || !a.sha256) { process.exit(2); }
  console.log([j.version, a.url, a.sha256].join("\t"));
});' "$FILE")
  if [ -z "${ver:-}" ] || [ -z "${url:-}" ] || [ -z "${sha:-}" ]; then
    echo "[wrapper] feed has no usable entry for $FILE" >&2
    return 1
  fi
  echo "[wrapper] downloading magpie $ver ($FILE) from $url" >&2
  rm -f "$tmp"
  curl -fsSL --retry 3 --connect-timeout 15 -m 1800 -o "$tmp" "$url" || return 1
  actual="$(sha256sum "$tmp" | cut -d' ' -f1)"
  if [ "$actual" != "$sha" ]; then
    echo "[wrapper] checksum mismatch for $FILE: expected $sha, got $actual" >&2
    rm -f "$tmp"
    return 1
  fi
  chmod 755 "$tmp"
  mv -f "$tmp" "$BIN"
  printf '%s\n' "$ver" > "$BIN_DIR/magpie.version"
  echo "[wrapper] installed magpie $ver at $BIN (sha256 $actual)" >&2
}

if [ ! -x "$BIN" ]; then
  fetch_binary "$CHANNEL" || { echo "[wrapper] bootstrap failed" >&2; exit 1; }
else
  echo "[wrapper] using existing binary at $BIN" >&2
fi

# Add-on options are the source of truth for update behaviour, re-applied on
# every start (settings survive in /data/config/magpie/settings.json).
"$BIN" update channel "$CHANNEL" >/dev/null || echo "[wrapper] failed to set update channel=$CHANNEL" >&2
case "$AUTO_DOWNLOAD" in
  false|no|off|0) "$BIN" settings set noAutoDownload on >/dev/null || true ;;
  *) "$BIN" settings set noAutoDownload off >/dev/null || true ;;
esac
case "$AUTO_RESTART" in
  true|yes|on|1) "$BIN" settings set autoRestart on >/dev/null || true ;;
  *) "$BIN" settings set autoRestart off >/dev/null || true ;;
esac

# Web UI key: option, else a persisted random key (so browser sign-ins survive
# add-on restarts), else magpie would make a new one every start.
if [ -z "$WEB_KEY" ]; then
  if [ -s "$DATA/web_key.txt" ]; then
    WEB_KEY="$(tr -d '\r\n' < "$DATA/web_key.txt")"
  else
    WEB_KEY="$(od -An -tx1 -N 24 /dev/urandom | tr -d ' \n')"
    printf '%s' "$WEB_KEY" > "$DATA/web_key.txt"
    chmod 600 "$DATA/web_key.txt"
  fi
fi
export MAGPIE_WEB_KEY="$WEB_KEY"

# Gateway key for LAN clients: option, else a persisted random key. Requests
# from outside the container need one; inside the container any key works.
if [ -z "$GATEWAY_KEY" ]; then
  if [ -s "$DATA/gateway_key.txt" ]; then
    GATEWAY_KEY="$(tr -d '\r\n' < "$DATA/gateway_key.txt")"
  else
    GATEWAY_KEY="$(od -An -tx1 -N 24 /dev/urandom | tr -d ' \n')"
    printf '%s' "$GATEWAY_KEY" > "$DATA/gateway_key.txt"
    chmod 600 "$DATA/gateway_key.txt"
  fi
fi
KEYS_FILE="$DATA/config/magpie/caller-keys.json"
key_state="$(node -e '
const fs = require("fs");
const [file, secret] = process.argv.slice(1);
let list = [];
try { list = JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) {}
const arr = Array.isArray(list) ? list : [];
const has = arr.some(x => x && x.secret === secret);
const named = arr.find(x => x && x.name === "HA clients");
console.log((has ? "present" : "missing") + "\t" + (named && named.id ? named.id : ""));
' "$KEYS_FILE" "$GATEWAY_KEY")"
IFS=$'\t' read -r kstatus kid <<<"$key_state"
if [ "$kstatus" != "present" ]; then
  if [ -n "${kid:-}" ]; then
    if printf '%s' "$GATEWAY_KEY" | "$BIN" gateway-key rotate "$kid" --key - >/dev/null; then
      echo "[wrapper] rotated gateway key 'HA clients' to the configured value" >&2
    else
      echo "[wrapper] warning: could not rotate gateway key 'HA clients' (check the gateway_key option)" >&2
    fi
  else
    if printf '%s' "$GATEWAY_KEY" | "$BIN" gateway-key add "HA clients" --key - >/dev/null; then
      echo "[wrapper] created gateway key 'HA clients'" >&2
    else
      echo "[wrapper] warning: could not create gateway key 'HA clients' (check the gateway_key option)" >&2
    fi
  fi
fi

if [ -n "$PUBLIC_URL" ]; then
  export MAGPIE_PUBLIC_URL="$PUBLIC_URL"
fi

# Optional GitHub mirror for git-sourced plugins/skills: rewrites
# https://github.com/... to <mirror>https://github.com/... system-wide (git
# insteadOf). Empty removes any earlier rewrite.
configure_git_mirror() {
  local mirror="$1" line prefix
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    prefix="${line%% *}"
    prefix="${prefix#url.}"
    prefix="${prefix%.insteadof}"
    git config --system --remove-section "url.${prefix}" >/dev/null 2>&1 || true
  done < <(git config --system --get-regexp '^url\..*\.insteadof$' 2>/dev/null || true)
  if [ -n "$mirror" ]; then
    case "$mirror" in */) ;; *) mirror="$mirror/" ;; esac
    git config --system --add "url.${mirror}.insteadOf" "https://github.com/"
    echo "[wrapper] git mirror: ${mirror} (insteadOf https://github.com/)" >&2
  fi
}
configure_git_mirror "$GIT_MIRROR"

if [ -n "$NO_ACCOUNTS" ] && [ "$NO_ACCOUNTS" != "false" ]; then
  case "$NO_ACCOUNTS" in
    false|no|off|0) unset MAGPIE_NO_ACCOUNTS || true ;;
    *) export MAGPIE_NO_ACCOUNTS=1 ;;
  esac
else
  unset MAGPIE_NO_ACCOUNTS || true
fi

CUR_VER="$("$BIN" --version 2>/dev/null | awk '{print $2}' || true)"
echo "[wrapper] starting magpie ${CUR_VER:-unknown} | channel=$CHANNEL auto_download=$AUTO_DOWNLOAD auto_restart=$AUTO_RESTART no_accounts=$NO_ACCOUNTS" >&2
echo "[wrapper] gateway (OpenAI/Anthropic/Gemini API + MCP hub): http://<host-ip>:3425  key: $GATEWAY_KEY" >&2
echo "[wrapper] web UI: http://<host-ip>:3430/?k=$WEB_KEY" >&2
exec "$BIN" serve --web="${MAGPIE_WEB_ADDR:-0.0.0.0:3430}"
