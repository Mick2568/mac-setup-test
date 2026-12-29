#!/bin/bash
# 把 mac-setup/src/*.sh 合成單一 mac-setup/dist/twmac-mac-setup.sh（LF）。
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SRC="$HERE/src"
OUT_DIR="$HERE/dist"
OUT="$OUT_DIR/twmac-mac-setup.sh"

die() { echo "打包失败：$*" >&2; exit 1; }

[ -d "$SRC" ] || die "找不到 $SRC"
mkdir -p "$OUT_DIR" || die "无法建立 $OUT_DIR"
tmp="$OUT.tmp.$$"
trap 'rm -f "$tmp"' EXIT

{
    for f in "$SRC"/*.sh; do
        [ -f "$f" ] || die "找不到来源文件"
        printf '# ===== %s =====\n' "$(basename "$f")"
        tr -d '\r' < "$f"
        printf '\n'
    done
} > "$tmp" || exit 1

tr -d '\r' < "$tmp" | cmp -s - "$tmp" || die "合成档含 CR，不是 LF"
bash -n "$tmp" || die "合成档语法检查没通过"
chmod 755 "$tmp"
mv -f "$tmp" "$OUT" || die "无法写入 $OUT"
trap - EXIT
echo "已产出 ${OUT}（$(wc -c < "$OUT" | tr -d ' ') 字节）"
