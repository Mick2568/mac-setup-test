#!/bin/bash
# 只在 GitHub 的 Mac 測試機：把真的彈出視窗拍下來，確認中文與按鈕正常。用法：dialog-shots.sh <輸出資料夾>
[ "${GITHUB_ACTIONS:-}" = true ] && [ "$(uname -s)" = Darwin ] || { echo "只允许在 GitHub 的 Mac 测试机执行"; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$1"; mkdir -p "$OUT"
MAC_SETUP_TEST=1 . "$HERE/dist/twmac-mac-setup.sh"
MS_WORK=$(mktemp -d)
shot() { # 名稱 指令…
    local name="$1" pid
    shift
    "$@" > "$OUT/$name.txt" 2>&1 &
    pid=$!
    sleep 5
    screencapture -x "$OUT/$name.png" || echo "截圖失敗：$name"
    pkill -x osascript
    wait "$pid" 2>/dev/null
}
shot 1-existing ms_dialog_two '这台 Mac 已经装过 Clash。要不要帮你检查 DNS 有没有泄露？不会动你原来的设置。' '帮我检查' '先不用' '先不用' '帮我检查'
shot 2-paste ms_dialog_input_hidden '线路没有领到。请把客服发给你的订阅网址粘贴在下面。'
# 密碼視窗：清掉免密碼快取後走真正的詢問流程；不輸入任何密碼
sudo() { if [ "$1" = -n ]; then return 1; elif [ "$1" = -A ]; then "$SUDO_ASKPASS" >/dev/null; return 1; else command sudo "$@"; fi; }
shot 3-password ms_admin_ensure install
ls -l "$OUT"
