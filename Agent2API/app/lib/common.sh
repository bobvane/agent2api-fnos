#!/bin/bash
# Shared helpers for Agent2API fnOS lifecycle scripts. Sourced, not executed.
# The app runs as the package user (Agent2API); no root needed anywhere.
set -u

TRIM_PKGVAR="${TRIM_PKGVAR:-/var/apps/Agent2API/var}"
TRIM_APPDEST="${TRIM_APPDEST:-/var/apps/Agent2API/target}"
TRIM_PKGTMP="${TRIM_PKGTMP:-${TRIM_PKGVAR}/tmp}"

# Agent2API program (server + web panel), unpacked from the official Linux
# server tarball. Nothing of the program is bundled inside the .fpk.
SERVER_DIR="${TRIM_APPDEST}/server"
SERVER_BIN="${SERVER_DIR}/agent2api-server"
UI_DIR="${SERVER_DIR}/ui"

# Agent2API data (database, account.key, plugins, runtimes). Reuses the
# directory of the old third-party app (same appname), so existing accounts
# and passwords keep working after an uninstall(keep data) + reinstall.
DATA_DIR="${TRIM_PKGVAR}"

LOG_FILE="${TRIM_PKGVAR}/app.log"
PID_FILE="${TRIM_PKGVAR}/app.pid"
STOP_FLAG="${TRIM_PKGVAR}/.stop"
SETTINGS_FILE="${TRIM_PKGVAR}/settings.env"
VERSION_FILE="${TRIM_PKGVAR}/installed_version"

# Official release feed + package source (works from mainland China directly).
FEED_URL="https://cdn.agent2api.dev/agent2api/feeds/updates/releases.json"
PKG_PREFIX="agent2api-server-linux-"

PORT="3065"

mkdir -p "$TRIM_PKGVAR" 2>/dev/null || true

log_msg() {
    printf '%s - %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null || true
}

fail() {
    log_msg "ERROR: $*"
    if [ -n "${TRIM_TEMP_LOGFILE:-}" ]; then
        printf '%s\n' "$*" > "$TRIM_TEMP_LOGFILE" 2>/dev/null || true
    fi
    printf '%s\n' "$*" >&2
    exit 1
}

normalize_bool() {
    case "${1:-}" in
        true|True|TRUE|1|yes) printf 'true' ;;
        *) printf 'false' ;;
    esac
}

validate_port() {
    local p="$1"
    case "$p" in
        ''|*[!0-9]*) fail "端口必须是数字，收到：$p" ;;
    esac
    if [ "$p" -lt 1024 ] || [ "$p" -gt 65535 ]; then
        fail "端口必须在 1024-65535 之间，收到：$p"
    fi
}

# --- settings persistence ---------------------------------------------------
save_settings() {
    local tmp="${SETTINGS_FILE}.tmp"
    printf 'PORT=%s\n' "$PORT" > "$tmp" || fail "无法写入设置文件 $SETTINGS_FILE"
    chmod 600 "$tmp" 2>/dev/null || true
    mv "$tmp" "$SETTINGS_FILE"
}

load_settings() {
    [ -f "$SETTINGS_FILE" ] || return 0
    local key value
    while IFS='=' read -r key value; do
        case "$key" in
            PORT) [ -n "$value" ] && PORT="$value" ;;
        esac
    done < "$SETTINGS_FILE"
}

apply_wizard_values() {
    [ -n "${wizard_port:-}" ] && PORT="$wizard_port"
}

validate_all() {
    validate_port "$PORT"
}

# --- ports ------------------------------------------------------------------
port_listening() {
    (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null
}

# curl with any ambient proxy env removed: install/update downloads go direct
# (the user configures outbound proxies inside the Agent2API panel instead).
curl_direct() {
    env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
        curl "$@"
}

health_ok() {
    curl_direct -fsS --noproxy '*' --max-time 2 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1
}

# Download a URL to a file, retrying the whole request (the official CDN
# occasionally drops TLS handshakes). Returns non-zero if all attempts fail.
fetch_file() {
    local url="$1" dest="$2" max_time="${3:-900}" attempt=1
    while [ "$attempt" -le 5 ]; do
        if curl_direct -fsSL --connect-timeout 20 --max-time "$max_time" \
                --retry 2 --retry-delay 2 --retry-all-errors \
                -o "$dest" "$url" 2>>"$LOG_FILE"; then
            [ -s "$dest" ] && return 0
        fi
        log_msg "Download attempt $attempt/5 failed: $url"
        [ "$attempt" -lt 5 ] && sleep $((attempt * 2))
        attempt=$((attempt + 1))
    done
    return 1
}

# --- official release feed --------------------------------------------------
detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64) printf 'amd64' ;;
        aarch64|arm64) printf 'arm64' ;;
        *) printf 'unknown' ;;
    esac
}

# Prints "<version>\t<tar_url>\t<sha256_url>" for the newest stable release that
# ships the Linux server package for this arch.
latest_release_info() {
    local arch="$1" feed="" attempt=1
    while [ "$attempt" -le 5 ]; do
        if feed="$(curl_direct -fsSL --connect-timeout 15 --max-time 60 "$FEED_URL" 2>>"$LOG_FILE")" \
                && [ -n "$feed" ]; then
            break
        fi
        feed=""
        log_msg "Release feed attempt $attempt/5 failed"
        [ "$attempt" -lt 5 ] && sleep $((attempt * 2))
        attempt=$((attempt + 1))
    done
    [ -n "$feed" ] || fail "无法获取官方版本清单（$FEED_URL）。请检查 NAS 网络后重试。"
    printf '%s' "$feed" | python3 -c '
import sys, json
arch = sys.argv[1]
name = "agent2api-server-linux-%s.tar.gz" % arch
try:
    d = json.load(sys.stdin)
except Exception as e:
    sys.stderr.write("release feed parse error: %s\n" % e)
    sys.exit(2)
for r in d.get("releases", []):
    if r.get("draft") or r.get("prerelease"):
        continue
    assets = {}
    for a in r.get("assets", []):
        assets[a.get("name")] = a.get("url") or a.get("browser_download_url")
    if name in assets and (name + ".sha256") in assets:
        ver = (r.get("tag_name") or r.get("name") or "").lstrip("v")
        print("%s\t%s\t%s" % (ver, assets[name], assets[name + ".sha256"]))
        break
else:
    sys.stderr.write("no release asset named %s in feed\n" % name)
    sys.exit(3)
' "$arch"
}

# Download, verify and unpack the newest official Linux server package into a
# staging dir. Prints the staging dir path on stdout (all logs go to LOG_FILE);
# the caller owns it and must clean it up.
stage_package() {
    local arch ver tar_url sha_url tmp work expected actual
    arch="$(detect_arch)"
    [ "$arch" != "unknown" ] || fail "不支持的 CPU 架构：$(uname -m)"

    log_msg "Fetching release info (arch=$arch) from $FEED_URL"
    IFS=$'\t' read -r ver tar_url sha_url < <(latest_release_info "$arch") || true
    [ -n "${ver:-}" ] && [ -n "${tar_url:-}" ] && [ -n "${sha_url:-}" ] \
        || fail "官方版本清单里没有找到 linux-$arch 服务端包，详见日志 $LOG_FILE"
    log_msg "Latest stable Agent2API: $ver ($tar_url)"

    tmp="$TRIM_PKGTMP"
    mkdir -p "$tmp" 2>/dev/null || tmp="$TRIM_PKGVAR/tmp"
    mkdir -p "$tmp" || fail "无法创建临时目录 $tmp"
    work="$(mktemp -d "$tmp/agent2api.XXXXXX")" || fail "无法创建临时目录"

    log_msg "Downloading package $ver ..."
    if ! fetch_file "$tar_url" "$work/pkg.tar.gz" 900; then
        rm -rf -- "$work"
        fail "下载 Agent2API $ver 安装包失败（网络中断或官网不可达）。请重试；详见日志 $LOG_FILE"
    fi
    if ! fetch_file "$sha_url" "$work/pkg.sha256" 120; then
        rm -rf -- "$work"
        fail "下载 Agent2API $ver 校验文件失败。请重试；详见日志 $LOG_FILE"
    fi

    expected="$(awk 'NR==1 {print $1}' "$work/pkg.sha256" | tr 'A-F' 'a-f')"
    actual="$(sha256sum "$work/pkg.tar.gz" | awk '{print $1}')"
    if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
        rm -rf -- "$work"
        fail "Agent2API $ver 安装包校验失败（期望 ${expected:-空}，实际 $actual），已放弃安装。"
    fi
    log_msg "SHA-256 verified: $actual"

    mkdir -p "$work/new" || { rm -rf -- "$work"; fail "无法创建解包目录"; }
    if ! tar -xzf "$work/pkg.tar.gz" -C "$work/new" agent2api-server ui 2>>"$LOG_FILE"; then
        rm -rf -- "$work"
        fail "解包 Agent2API $ver 失败，详见日志 $LOG_FILE"
    fi
    if [ ! -f "$work/new/agent2api-server" ] || [ ! -d "$work/new/ui" ]; then
        rm -rf -- "$work"
        fail "Agent2API $ver 安装包内容不符合预期（缺少 agent2api-server 或 ui/）。"
    fi
    chmod 755 "$work/new/agent2api-server" 2>/dev/null || true
    chmod -R u+rwX,go+rX,go-w "$work/new" 2>/dev/null || true
    rm -f "$work/pkg.tar.gz" "$work/pkg.sha256" 2>/dev/null || true
    printf '%s\n' "$ver" > "$work/VERSION"
    printf '%s' "$work"
}

# Swap a staged package into place (replaces binary + ui/ only).
commit_staged() {
    local work="$1" ver=""
    [ -n "$work" ] && [ -d "$work/new" ] || fail "内部错误：暂存目录不完整"
    ver="$(head -n 1 "$work/VERSION" 2>/dev/null | tr -d '[:space:]')"
    mkdir -p "$TRIM_APPDEST" || { rm -rf -- "$work"; fail "无法创建应用目录 $TRIM_APPDEST"; }
    rm -rf -- "${SERVER_DIR}.old" 2>/dev/null || true
    if [ -d "$SERVER_DIR" ]; then
        mv "$SERVER_DIR" "${SERVER_DIR}.old" || { rm -rf -- "$work"; fail "无法替换程序目录 $SERVER_DIR"; }
    fi
    if ! mv "$work/new" "$SERVER_DIR"; then
        [ -d "${SERVER_DIR}.old" ] && mv "${SERVER_DIR}.old" "$SERVER_DIR" 2>/dev/null
        rm -rf -- "$work"
        fail "无法写入程序目录 $SERVER_DIR"
    fi
    rm -rf -- "${SERVER_DIR}.old" "$work" 2>/dev/null || true
    [ -n "$ver" ] && printf '%s\n' "$ver" > "$VERSION_FILE" 2>/dev/null
    log_msg "Agent2API ${ver:-?} installed to $SERVER_DIR"
}

# Download, verify and install the newest official Linux server package.
install_or_update() {
    local work
    work="$(stage_package)" || exit 1
    commit_staged "$work"
}

installed_version() {
    [ -f "$VERSION_FILE" ] && head -n 1 "$VERSION_FILE" | tr -d '[:space:]'
}

main_script() {
    local candidate="$(dirname "$TRIM_APPDEST")/cmd/main"
    if [ -x "$candidate" ]; then
        printf '%s' "$candidate"
    else
        printf '%s' "/var/apps/Agent2API/cmd/main"
    fi
}
