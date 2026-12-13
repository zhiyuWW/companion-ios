#!/usr/bin/env bash
# 本机 CommandLineTools（无 Xcode）的 SwiftPM 打包有两处缺陷，直接 `swift build` / `swift test`
# 会失败；本脚本打两个补丁后真跑这两个命令（不是替代实现）：
#
# 1) PackageDescription.private.swiftinterface 是旧的（iOS 上限 17），编译器会优先读它，
#    导致 manifest 里 .iOS(.v18) 报 "reference to member 'v18' cannot be resolved"。
#    补丁：把 .swiftinterface/.swiftdoc 复制到 .build/toolchain-fix（删掉 private 副本），
#    用 SWIFT_EXEC 包一层 swiftc，先 -I 这个目录。
# 2) CLT 的 Testing.framework 在 <CLT>/Library/Developer/Frameworks，
#    SwiftPM 却按 Xcode 布局去 <CLT>/Developer/Library/Frameworks 找，于是测试目标
#    报 "unable to resolve module dependency: 'Testing'"。补丁：显式 -F / -plugin-path / rpath。
#
# 用法：./Scripts/swift-test.sh [build|test|all]（默认 all）
set -euo pipefail
cd "$(dirname "$0")/.."
PKG=CompanionKit
CLT=/Library/Developer/CommandLineTools
SWIFTC="$CLT/usr/bin/swiftc"
FW="$CLT/Library/Developer/Frameworks"
INTEROP="$CLT/Library/Developer/usr/lib"
PLUGIN="$CLT/usr/lib/swift/host/plugins/testing"
PD="$CLT/usr/lib/swift/pm/ManifestAPI/PackageDescription.swiftmodule"
FIX="$PWD/$PKG/.build/toolchain-fix"

if [ ! -x "$SWIFTC" ] || [ ! -d "$PD" ]; then
  echo "未找到 CommandLineTools 工具链：$CLT" >&2
  exit 1
fi

mkdir -p "$FIX/PackageDescription.swiftmodule"
cp "$PD"/*.swiftinterface "$PD"/*.swiftdoc "$FIX/PackageDescription.swiftmodule/"
rm -f "$FIX/PackageDescription.swiftmodule"/*.private.swiftinterface

cat > "$FIX/swiftc" <<EOF
#!/bin/bash
exec "$SWIFTC" -I "$FIX" "\$@"
EOF
chmod +x "$FIX/swiftc"

EXTRA=(
  -Xswiftc -F -Xswiftc "$FW"
  -Xswiftc -plugin-path -Xswiftc "$PLUGIN"
  -Xlinker -rpath -Xlinker "$INTEROP"
  -Xlinker -rpath -Xlinker "$FW"
)

run_build() {
  echo "== swift build --package-path $PKG =="
  SWIFT_EXEC="$FIX/swiftc" swift build --package-path "$PKG" "${EXTRA[@]}"
}

run_test() {
  echo "== swift test --package-path $PKG =="
  SWIFT_EXEC="$FIX/swiftc" swift test --package-path "$PKG" "${EXTRA[@]}" "$@"
}

case "${1:-all}" in
  build) run_build ;;
  test) shift; run_test "$@" ;;
  all) run_build; run_test ;;
  *) echo "用法: $0 [build|test|all]" >&2; exit 2 ;;
esac
