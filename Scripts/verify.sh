#!/usr/bin/env bash
# 兜底验证：不经过 SwiftPM，用 swiftc 分两步编 CompanionKit 模块 + ContractChecks 并运行。
# 首选请用 Scripts/swift-test.sh（已修补本机 CommandLineTools 的 SwiftPM 打包缺陷，真跑 swift build/test）。
# 用法：./Scripts/verify.sh
set -euo pipefail
cd "$(dirname "$0")/../CompanionKit"
OUT=.build/manual
mkdir -p "$OUT"
echo "== swiftc build CompanionKit module =="
swiftc -swift-version 6 -emit-module -emit-library -module-name CompanionKit \
  -emit-module-path "$OUT/CompanionKit.swiftmodule" \
  Sources/CompanionKit/*.swift \
  -o "$OUT/libCompanionKit.dylib"
echo "== swiftc build ContractChecks =="
swiftc -swift-version 6 -parse-as-library -I "$OUT" -L "$OUT" -lCompanionKit \
  -Xlinker -rpath -Xlinker "$PWD/$OUT" \
  Sources/ContractChecks/ContractChecks.swift \
  -o "$OUT/contract-checks"
echo "== run ContractChecks =="
"$OUT/contract-checks"
