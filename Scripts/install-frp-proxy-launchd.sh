#!/bin/sh
# install-frp-proxy-launchd.sh — 把 Scripts/companion-frp-proxy.py 安装为 macOS 开机常驻服务（LaunchAgent）
#
# 默认 --dry-run 只打印将要生成的 plist 与命令；传 --execute 才真正安装并拉起。
# 用法：
#   sh Scripts/install-frp-proxy-launchd.sh --public-base-url https://companion.example.com
#   sh Scripts/install-frp-proxy-launchd.sh --public-base-url https://companion.example.com --bind-lan --execute
#   sh Scripts/install-frp-proxy-launchd.sh --uninstall --execute

set -e

DRY_RUN=1
UNINSTALL=0
LISTEN_PORT=16322
GATEWAY_PORT=6322
MAP_PORT=18768
DSH_PROXY_PORT=0
PUBLIC_URL=""
BIND_LAN=0

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --execute) DRY_RUN=0; shift ;;
        --uninstall) UNINSTALL=1; shift ;;
        --listen-port) LISTEN_PORT="$2"; shift 2 ;;
        --gateway-port) GATEWAY_PORT="$2"; shift 2 ;;
        --map-port) MAP_PORT="$2"; shift 2 ;;
        --dsh-proxy-port) DSH_PROXY_PORT="$2"; shift 2 ;;
        --public-base-url) PUBLIC_URL="$2"; shift 2 ;;
        --bind-lan) BIND_LAN=1; shift ;;
        *) printf '未知参数: %s\n' "$1" >&2; exit 1 ;;
    esac
done

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROXY_SCRIPT="$SCRIPT_DIR/companion-frp-proxy.py"
PYTHON_BIN=$(command -v python3 || echo /usr/bin/python3)
LABEL="com.companion.frp-proxy"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_OUT="$HOME/Library/Logs/companion-frp-proxy.log"
LOG_ERR="$HOME/Library/Logs/companion-frp-proxy.err.log"
UID_NUM=$(id -u)

if [ "$UNINSTALL" -eq 1 ]; then
    printf '== 卸载 %s ==\n' "$LABEL"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] launchctl bootout gui/%s %s\n' "$UID_NUM" "$PLIST_PATH"
        printf '[dry-run] rm -f %s\n' "$PLIST_PATH"
    else
        launchctl bootout "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null || true
        rm -f "$PLIST_PATH"
        printf '已卸载 %s\n' "$PLIST_PATH"
    fi
    exit 0
fi

[ -f "$PROXY_SCRIPT" ] || { printf '找不到 %s\n' "$PROXY_SCRIPT" >&2; exit 1; }

ARGS_XML="        <string>$PYTHON_BIN</string>
        <string>$PROXY_SCRIPT</string>
        <string>--listen-port</string>
        <string>$LISTEN_PORT</string>
        <string>--gateway-port</string>
        <string>$GATEWAY_PORT</string>
        <string>--map-port</string>
        <string>$MAP_PORT</string>"

if [ "$DSH_PROXY_PORT" -gt 0 ] 2>/dev/null; then
    ARGS_XML="$ARGS_XML
        <string>--dsh-proxy-port</string>
        <string>$DSH_PROXY_PORT</string>"
fi

if [ -n "$PUBLIC_URL" ]; then
    ARGS_XML="$ARGS_XML
        <string>--public-base-url</string>
        <string>$PUBLIC_URL</string>"
fi

if [ "$BIND_LAN" -eq 1 ]; then
    ARGS_XML="$ARGS_XML
        <string>--bind-lan</string>"
fi

PLIST_CONTENT="<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
$ARGS_XML
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$LOG_OUT</string>
    <key>StandardErrorPath</key>
    <string>$LOG_ERR</string>
</dict>
</plist>"

if [ "$DRY_RUN" -eq 1 ]; then
    printf '== dry-run（加 --execute 才真正安装并启动）==\n'
    printf '目标 plist: %s\n\n%s\n' "$PLIST_PATH" "$PLIST_CONTENT"
    exit 0
fi

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
printf '%s\n' "$PLIST_CONTENT" > "$PLIST_PATH"
plutil -lint "$PLIST_PATH"
launchctl bootout "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"
printf '已安装并启动 %s（日志：%s）\n' "$LABEL" "$LOG_ERR"
