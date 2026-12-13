#!/bin/sh
# selfsign.sh — 免费 Apple ID 自签分发 / 7 天重签（M14b）
#
# 事实（docs/09-release.md §2，D4）：
#   * 免费个人团队只能做 development 签名：描述文件 7 天过期，到期必须连 Mac 重签重装；
#   * Ad Hoc（100 台/年、证书 1 年）与 TestFlight 都需要付费 Apple Developer Program（$99/年）；
#     免费账号没有这两条路径，本脚本不伪造 Ad Hoc 能力。
#
# 用法（默认 --dry-run，只打印将要执行的命令，不真跑 xcodebuild / devicectl）：
#   sh Scripts/selfsign.sh
#   sh Scripts/selfsign.sh --team ABCDE12345 --device <UDID或设备名> --execute
#
# 参数（team / UDID / 证书全部从命令行传入，仓库内不写死）：
#   --team   <TEAMID>     10 位团队 ID；--execute 时必填
#   --device <UDID|名称>  真机 UDID 或设备名；--execute 时必填
#   --bundle <BUNDLE_ID>  默认 com.companion.space.CompanionApp（与 CompanionApp/Info.plist 一致）
#   --dry-run             只打印（默认）
#   --execute             真正执行 archive -> export -> install
#
# 流程：xcodebuild archive -> xcodebuild -exportArchive（development）-> xcrun devicectl device install app。
# 产物默认放 $TMPDIR/companion-selfsign（可用 SELF_SIGN_BUILD_DIR 覆盖），不写进仓库。

set -e

DRY_RUN=1
TEAM=""
DEVICE=""
BUNDLE="com.companion.space.CompanionApp"

usage() {
    sed -n '2,22p' "$0"
}

die() {
    printf '错误: %s\n' "$1" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --execute) DRY_RUN=0; shift ;;
        --team)   TEAM="$2"; shift 2 ;;
        --device) DEVICE="$2"; shift 2 ;;
        --bundle) BUNDLE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1（--help 查看用法）" ;;
    esac
done

[ -n "$BUNDLE" ] || die "--bundle 不能为空"

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
[ -f "$ROOT/CompanionApp.xcodeproj/project.pbxproj" ] || die "不是 companion-ios 仓库根: $ROOT"

BUILD_DIR="$SELF_SIGN_BUILD_DIR"
if [ -z "$BUILD_DIR" ]; then
    TMPBASE="$TMPDIR"
    [ -n "$TMPBASE" ] || TMPBASE=/tmp
    BUILD_DIR="$TMPBASE/companion-selfsign"
fi
ARCHIVE_PATH="$BUILD_DIR/CompanionApp.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
APP_PATH="$EXPORT_DIR/CompanionApp.app"
OPTIONS_PLIST="$BUILD_DIR/ExportOptions.plist"

TEAM_DISPLAY="$TEAM"
[ -n "$TEAM_DISPLAY" ] || TEAM_DISPLAY="<TEAM_ID>"
DEVICE_DISPLAY="$DEVICE"
[ -n "$DEVICE_DISPLAY" ] || DEVICE_DISPLAY="<DEVICE_UDID_OR_NAME>"

if [ "$DRY_RUN" -eq 0 ]; then
    [ -n "$TEAM" ] || die "--execute 需要 --team <TEAMID>"
    [ -n "$DEVICE" ] || die "--execute 需要 --device <UDID或设备名>"
    command -v xcodebuild >/dev/null 2>&1 || die "找不到 xcodebuild（需要完整 Xcode，CommandLineTools 不够）"
    xcrun --find devicectl >/dev/null 2>&1 || die "找不到 xcrun devicectl（需要 Xcode 15 及以上）"
fi

run() {
    printf '+'
    for arg in "$@"; do
        printf ' %s' "$arg"
    done
    printf '\n'
    if [ "$DRY_RUN" -eq 0 ]; then
        "$@"
    fi
}

if [ "$DRY_RUN" -eq 1 ]; then
    MODE_TEXT='dry-run，只打印'
else
    MODE_TEXT='execute，将真正执行'
fi
printf '== 陪伴空间 iOS 自签分发（%s）==\n' "$MODE_TEXT"
printf '仓库: %s\n' "$ROOT"
printf 'bundle: %s\n' "$BUNDLE"
printf 'team: %s\n' "$TEAM_DISPLAY"
printf 'device: %s\n' "$DEVICE_DISPLAY"
printf '产物目录: %s\n\n' "$BUILD_DIR"

if [ "$DRY_RUN" -eq 1 ]; then
    printf '[0/3] 将创建产物目录\n+ mkdir -p %s\n\n' "$BUILD_DIR"
else
    mkdir -p "$BUILD_DIR"
fi

printf '[1/3] archive（Release / generic iOS，Xcode 自动签名 + 自动更新描述文件）\n'
run xcodebuild \
    -project "$ROOT/CompanionApp.xcodeproj" \
    -scheme CompanionApp \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -archivePath "$ARCHIVE_PATH" \
    -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$TEAM_DISPLAY" \
    archive

printf '\n[2/3] 导出 development 签名产物\n'
if [ "$DRY_RUN" -eq 1 ]; then
    printf '+ 写入 %s（method=development / signingStyle=automatic / teamID=%s / compileBitcode=false）\n' "$OPTIONS_PLIST" "$TEAM_DISPLAY"
else
    cat > "$OPTIONS_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>development</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>teamID</key>
    <string>$TEAM</string>
    <key>compileBitcode</key>
    <false/>
    <key>stripSwiftSymbols</key>
    <true/>
</dict>
</plist>
PLIST
fi
run xcodebuild \
    -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist "$OPTIONS_PLIST" \
    -allowProvisioningUpdates

# 导出产物形态随 Xcode 版本不同：Xcode 15/16 走 development 导出的是 .app 目录，
# Xcode 26+ 直接打包成 .ipa（2026-12-07 实测：Xcode 27.2 导出 CompanionApp.ipa）。
# 两种都要认，否则脚本会在「导出成功后」误报失败并把已签好的包丢掉。
INSTALL_PATH="$APP_PATH"
if [ "$DRY_RUN" -eq 0 ]; then
    if [ -f "$EXPORT_DIR/CompanionApp.ipa" ]; then
        INSTALL_PATH="$EXPORT_DIR/CompanionApp.ipa"
    elif [ -d "$APP_PATH" ]; then
        INSTALL_PATH="$APP_PATH"
    else
        die "导出后未找到 $EXPORT_DIR/CompanionApp.ipa 或 $APP_PATH（导出失败，见上面的 xcodebuild 输出）"
    fi
fi

printf '\n[3/3] 安装到已连接真机（devicectl）\n'
run xcrun devicectl device install app --device "$DEVICE_DISPLAY" "$INSTALL_PATH"

printf '\n== 常见失败 ==\n'
printf '  * 找不到设备: 手机解锁并点“信任这台电脑”，再运行 xcrun devicectl list devices 确认 UDID/名称。\n'
printf '  * 签名失败: 确认 Xcode > Settings > Accounts 已登录同一免费 Apple ID，且该设备已在 Xcode 里跑过一次。\n'
printf '  * 免费账号导出失败: 先在 Xcode 里对真机 Run 一次，让 Xcode 生成并缓存 profile，再重跑本脚本。\n'
printf '  * 安装被拒（设备未注册）: 免费个人团队需要在 Xcode 的 Signing & Capabilities 里注册该设备。\n'

printf '\n== 7 天到期重签（免费账号硬限制，不是本脚本的 bug）==\n'
printf '免费个人团队的 development 描述文件 7 天后过期，App 会无法启动。到期前：\n'
printf '  1. 手机用数据线连回这台 Mac（同一 Apple ID 已登录 Xcode）。\n'
printf '  2. 重新执行（覆盖安装，App 数据保留；通常不需要先卸载）：\n'
printf '     sh Scripts/selfsign.sh --team %s --device %s --bundle %s --execute\n' "$TEAM_DISPLAY" "$DEVICE_DISPLAY" "$BUNDLE"
printf '  3. 若提示 profile 失效，先在 Xcode > Settings > Accounts 让 Xcode 重新生成，再重跑。\n'
printf '  4. Ad Hoc（100 台/年、证书 1 年）与 TestFlight 需要付费 Apple Developer Program（$99/年）；\n'
printf '     免费账号没有这两条路径，本脚本只做 development 自签，不提供 Ad Hoc 打包。\n'

if [ "$DRY_RUN" -eq 1 ]; then
    printf '\n（dry-run 结束：未执行任何 xcodebuild / devicectl 命令）\n'
fi
