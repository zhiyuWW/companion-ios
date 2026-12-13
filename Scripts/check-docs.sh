#!/bin/sh
# check-docs.sh — 文档自检（只读，零依赖）。被 AGENTS.md / docs/08-testing.md §4 引用。
#
# 检查项：
#   1) docs/*.md 与根 AGENTS.md 的 YAML frontmatter 含 title/status/owner/last_reviewed/related；
#   2) frontmatter related 与正文 markdown 相对链接指向的本地文件存在；
#      忽略 http(s)/mailto/锚点/绝对路径/围栏代码块；
#   3) docs/spec/** 未被改动（提示性：有 git HEAD 时用 git status 判定；无 HEAD 时 WARN 降级）；
#   4) 输出 ERROR: / WARN: 汇总；有 ERROR 时退出码 1，否则 0。
#
# 用法：sh Scripts/check-docs.sh   （或 ./Scripts/check-docs.sh）

cd "$(dirname "$0")/.." || exit 2

ERRORS=0
WARNINGS=0
TMP_RELATED="/tmp/check-docs-related.$$"
TMP_LINKS="/tmp/check-docs-links.$$"
trap 'rm -f "$TMP_RELATED" "$TMP_LINKS"' EXIT

error() { ERRORS=$((ERRORS + 1)); printf 'ERROR: %s\n' "$1"; }
warn()  { WARNINGS=$((WARNINGS + 1)); printf 'WARN: %s\n' "$1"; }

# 提取 frontmatter（第 2 行到第二个 --- 之前）；失败返回非零。
frontmatter() {
  end=$(awk 'NR > 1 && /^---$/ { print NR; exit }' "$1")
  [ -z "$end" ] && return 1
  sed -n "2,$((end - 1))p" "$1"
}

: > "$TMP_RELATED"
: > "$TMP_LINKS"

for file in docs/*.md AGENTS.md; do
  [ -f "$file" ] || continue
  dir=$(dirname "$file")
  if [ "$(sed -n '1p' "$file")" != "---" ]; then
    error "$file: 缺少 YAML frontmatter（第 1 行不是 ---）"
    continue
  fi
  fm=$(frontmatter "$file") || { error "$file: frontmatter 未闭合（缺第二个 ---）"; continue; }
  for key in title status owner last_reviewed related; do
    printf '%s\n' "$fm" | grep -qE "^$key:" || error "$file: frontmatter 缺少 $key"
  done
  # related 列表（只在本文件的 frontmatter 段内取 "- " 行）
  printf '%s\n' "$fm" | sed -n '/^related:/,/^[^[:space:]]/p' | grep -E '^[[:space:]]*-[[:space:]]+' | sed -E 's/^[[:space:]]*-[[:space:]]+//' >> "$TMP_RELATED"
  # 正文相对链接：跳过围栏代码块
  awk '
    /^[[:space:]]*```/ { fence = !fence; next }
    fence { next }
    {
      line = $0
      while (match(line, /\]\([^)]+\)/)) {
        target = substr(line, RSTART + 2, RLENGTH - 3)
        line = substr(line, RSTART + RLENGTH)
        if (target ~ /^[a-z]+:/ || target ~ /^#/ || target ~ /^\//) continue
        sub(/#.*$/, "", target)
        if (target != "") print target
      }
    }
  ' "$file" | sed "s|^|$file\t|" >> "$TMP_LINKS"
done

# related 检查（记录里只有相对路径，按所属文件目录解析需要再扫一遍）
for file in docs/*.md AGENTS.md; do
  [ -f "$file" ] || continue
  dir=$(dirname "$file")
  if [ "$(sed -n '1p' "$file")" != "---" ]; then continue; fi
  fm=$(frontmatter "$file" 2>/dev/null) || continue
  printf '%s\n' "$fm" | sed -n '/^related:/,/^[^[:space:]]/p' | grep -E '^[[:space:]]*-[[:space:]]+' | sed -E 's/^[[:space:]]*-[[:space:]]+//' > "$TMP_RELATED"
  while IFS= read -r rel; do
    [ -z "$rel" ] && continue
    case "$rel" in
      http://*|https://*|mailto:*|"#") continue ;;
    esac
    [ -e "$dir/$rel" ] || error "$file: related 指向不存在的文件: $rel"
  done < "$TMP_RELATED"
done

# 正文链接检查
while IFS='	' read -r file target; do
  [ -z "$file" ] && continue
  [ -e "$(dirname "$file")/$target" ] || error "$file: 相对链接指向不存在的文件: $target"
done < "$TMP_LINKS"

# docs/spec 只读检查
if git rev-parse --verify HEAD >/dev/null 2>&1; then
  changes=$(git status --porcelain -- docs/spec 2>/dev/null)
  if [ -n "$changes" ]; then
    printf '%s\n' "$changes" | while IFS= read -r line; do
      printf 'ERROR: docs/spec 被改动（快照只读，违反 R3）: %s\n' "$line"
    done
    ERRORS=$((ERRORS + 1))
  fi
else
  warn "无 git HEAD（零 commit），docs/spec 只读检查降级为 WARN；建首个提交后自动判定"
fi

printf '\n汇总: %d ERROR / %d WARN\n' "$ERRORS" "$WARNINGS"
[ "$ERRORS" -gt 0 ] && exit 1
exit 0
