#!/bin/bash
# Mac 一鍵安裝 live test：只在 GitHub Actions 的 Mac 測試機跑，一般電腦與出租 Mac 不准連。
# 用法：bash mac-setup/live-test.sh [mac-setup/dist/twmac-mac-setup.sh]
set -u

if [ "${GITHUB_ACTIONS:-}" != "true" ]; then
    echo "只允许在 GitHub Actions 的 Mac 测试机执行（GITHUB_ACTIONS=true）。"
    exit 1
fi
if [ "$(uname -s)" != Darwin ]; then
    echo "这个测试只在 macOS 执行。"
    exit 1
fi

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
ENGINE="${1:-$HERE/dist/twmac-mac-setup.sh}"
[ -f "$ENGINE" ] || { echo "找不到脚本：$ENGINE"; exit 1; }
case "$ENGINE" in /*) ;; *) ENGINE="$(cd "$(dirname "$ENGINE")" && pwd)/$(basename "$ENGINE")" ;; esac

for c in python3 curl shasum scutil networksetup dscacheutil osascript; do
    command -v "$c" >/dev/null 2>&1 || { echo "缺少系统工具：${c}，没有执行任何测试。"; exit 1; }
done
if ! sudo -n true >/dev/null 2>&1; then
    echo "测试机需要免密码 sudo，没有执行任何测试。"
    exit 1
fi

TMP=$(mktemp -d /tmp/twmac-mac-setup-live.XXXXXX) || exit 1
mkdir -p "$TMP/copies" "$TMP/fakebin" "$TMP/simscutil" "$TMP/fake-sudo-bin" "$TMP/fixture"
GOOD_CODE="ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
CFG="$HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
APP="/Applications/Clash Verge.app"
SVC_PLIST="/Library/LaunchDaemons/io.github.clash-verge-rev.clash-verge-rev.service.plist"
GUARD_FILE="$ROOT/worker/downloads/twmac-netguard-mac.bash"
GUARD_SHA="a8133c44d40248096a809cc7acd9b1cf3b9409f802de7ed2db94b785a65f46cb"
ORIGIN_PID=""; NODE_PID=""; VPN_PID=""
PASS=0; FAIL=0

ok() { PASS=$((PASS + 1)); echo "PASS $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { # 名稱 實際 預期
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（实际：$2 预期：$3）"; fi
}
hasf() { # 名稱 檔案 樣式
    if grep -qE -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1（$2 找不到 $3）"; fi
}
hasnotf() {
    if grep -qE -- "$3" "$2" 2>/dev/null; then bad "$1（$2 不該出現 $3）"; else ok "$1"; fi
}

finish() { # 印出結果；有失敗就附上畫面（測試資料全是假的）
    local f
    if [ "$FAIL" -gt 0 ]; then
        for f in "$TMP"/*.log; do
            echo "----- ${f##*/}"
            tr '\r' '\n' < "$f" | tail -n 150
        done
    fi
    echo
    echo "PASS $PASS / FAIL $FAIL"
}

watch_clash() { # 安裝失敗會自動收掉，所以邊裝邊記 Clash 的狀態
    local n=0
    while [ "$n" -lt 14 ]; do
        sleep 10
        n=$((n + 1))
        echo "=== $((n * 10)) 秒"
        pgrep -lf 'clash-verge|verge-mihomo' | cut -c1-160
        ifconfig | grep -B4 'inet 198\.' | grep -E '^utun|inet '
        scutil --dns | grep -E 'nameserver|if_index' | head -n 4
        ls "$CFG" "$CFG/profiles" 2>/dev/null | tr '\n' ' '; echo
        find "$CFG/logs" -type f 2>/dev/null | while IFS= read -r f; do echo "# ${f##*/}"; tail -n 12 "$f"; done
    done
}

primary_service_name() {
    local id
    id=$(printf 'show State:/Network/Global/IPv4\nquit\n' | scutil 2>/dev/null | sed -n 's/^[[:space:]]*PrimaryService[[:space:]]*:[[:space:]]*//p' | head -n 1)
    [ -n "$id" ] || return 1
    printf 'show Setup:/Network/Service/%s\nquit\n' "$id" | scutil 2>/dev/null | sed -n 's/^[[:space:]]*UserDefinedName[[:space:]]*:[[:space:]]*//p' | head -n 1
}

primary_dns() {
    local svc
    svc=$(primary_service_name) || return 1
    networksetup -getdnsservers "$svc" 2>/dev/null
}

user_can_read() { # 一般使用者（非 root）讀得到
    [ -r "$1" ]
}

flush_dns() {
    sudo dscacheutil -flushcache >/dev/null 2>&1 || true
    sudo killall -HUP mDNSResponder >/dev/null 2>&1 || true
    sleep 1
}

network_ok() {
    curl --noproxy '*' -fsS --max-time 10 -o /dev/null 'https://www.apple.com/library/test/success.html' 2>/dev/null && return 0
    curl --noproxy '*' -fsS --max-time 10 -o /dev/null 'https://github.com' 2>/dev/null && return 0
    return 1
}

tun_present() {
    ifconfig 2>/dev/null | awk '
        /^[a-z0-9]+: / { name = $1; sub(/:$/, "", name) }
        /^[ \t]+inet 198\.(18|19)\./ { if (name ~ /^utun[0-9]+$/) found = 1 }
        END { exit (found ? 0 : 1) }'
}

query_fakeip() {
    local i=0 out
    while [ "$i" -lt 5 ]; do
        out=$(dscacheutil -q host -a name "live-$RANDOM-$RANDOM.example.com" 2>/dev/null)
        if printf '%s\n' "$out" | grep -qE '^[[:space:]]*ip_address: 198\.18\.'; then return 0; fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

guard_protected() {
    grep -q '^state=protected-' '/Library/Application Support/TWMAC NetGuard/app/status' 2>/dev/null
}

temp_leftovers() {
    ls -d /tmp/twmac-mac-setup.* 2>/dev/null | wc -l | tr -d ' '
}

live_cleanup_all() {
    osascript -e 'tell application "Clash Verge" to quit' >/dev/null 2>&1 || true
    sleep 1
    sudo pkill -x clash-verge >/dev/null 2>&1 || true
    if [ -f "/Library/Application Support/TWMAC NetGuard/netguard-mac.sh" ]; then
        sudo /bin/bash "/Library/Application Support/TWMAC NetGuard/netguard-mac.sh" restore >/dev/null 2>&1 || true
        sudo /bin/bash "/Library/Application Support/TWMAC NetGuard/netguard-mac.sh" uninstall >/dev/null 2>&1 || true
    fi
    local un
    un=$(sudo find "$APP/Contents" -name clash-verge-service-uninstall -type f 2>/dev/null | head -n 1)
    if [ -n "$un" ]; then sudo "$un" >/dev/null 2>&1 || true; fi
    sudo launchctl bootout "system/io.github.clash-verge-rev.clash-verge-rev.service" >/dev/null 2>&1 || true
    sudo rm -f "$SVC_PLIST"
    sudo rm -rf "/Library/PrivilegedHelperTools/io.github.clash-verge-rev.clash-verge-rev.service.bundle"
    sudo rm -rf "/Library/Application Support/clash-verge-service"
    sudo rm -rf "$APP"
    sudo rm -rf "/Library/Application Support/TWMac Setup"
    local svc
    svc=$(primary_service_name 2>/dev/null)
    if [ -n "$svc" ]; then sudo networksetup -setdnsservers "$svc" Empty >/dev/null 2>&1 || true; fi
    flush_dns
    rm -rf "$CFG"
    rm -f "$HOME/Library/LaunchAgents/io.github.clash-verge-rev.clash-verge-rev.plist"
    rm -f "$HOME/Library/Logs/TWMacMacSetup.log"
    rm -rf /tmp/twmac-mac-setup.* 2>/dev/null || true
    return 0
}

cleanup() {
    trap - EXIT INT TERM HUP
    [ -n "$ORIGIN_PID" ] && kill "$ORIGIN_PID" 2>/dev/null || true
    [ -n "$NODE_PID" ] && kill "$NODE_PID" 2>/dev/null || true
    [ -n "$VPN_PID" ] && kill "$VPN_PID" 2>/dev/null || true
    live_cleanup_all
    [ -n "${TMP:-}" ] && rm -rf "$TMP"
}
trap 'rc=$?; cleanup; exit "$rc"' EXIT
trap 'exit 130' INT TERM HUP

wait_file() { # 檔案 最多秒
    local i=0
    while [ "$i" -lt "${2:-50}" ]; do
        [ -f "$1" ] && return 0
        sleep 0.1
        i=$((i + 1))
    done
    return 1
}

queue_answers() {
    : > "$TMP/osa_queue"
    local a
    for a in "$@"; do printf '%s\n' "$a" >> "$TMP/osa_queue"; done
}

run_copy() { # 副本名 log 檔 [參數…]
    local name="$1" log="$2"
    shift 2
    (
        LIVE_FAKE_PATH="${RUN_PATH_PREFIX:+$RUN_PATH_PREFIX:}$TMP/fakebin" \
        FAKE_OSA_QUEUE="$TMP/osa_queue" \
        FAKE_SCUTIL_DNS_FILE="${FAKE_SCUTIL_DNS_FILE:-}" \
        bash "$TMP/copies/$name.sh" "$@"
    ) > "$log" 2>&1
}

# ---------- 假指令：對話框自動回答、可模擬 scutil --dns、假 sudo 取消 ----------
cat > "$TMP/fakebin/osascript" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "-e" ]; then exec /usr/bin/osascript "$@"; fi
script=""
for a in "$@"; do
    case "$a" in -*) ;; *) script="$a"; break ;; esac
done
if [ -n "$script" ] && [ -f "$script" ] && grep -q 'display dialog' "$script" 2>/dev/null; then
    ans="__CANCEL__"
    q="${FAKE_OSA_QUEUE:-}"
    if [ -n "$q" ] && [ -s "$q" ]; then
        ans=$(sed -n '1p' "$q")
        tail -n +2 "$q" > "$q.tmp" 2>/dev/null || : > "$q.tmp"
        mv -f "$q.tmp" "$q"
    fi
    printf '%s\n' "$ans"
    exit 0
fi
exec /usr/bin/osascript "$@"
EOF
cat > "$TMP/simscutil/scutil" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "--dns" ] && [ -n "${FAKE_SCUTIL_DNS_FILE:-}" ] && [ -f "$FAKE_SCUTIL_DNS_FILE" ]; then
    cat "$FAKE_SCUTIL_DNS_FILE"
    exit 0
fi
exec /usr/sbin/scutil "$@"
EOF
cat > "$TMP/fake-sudo-bin/sudo" <<'EOF'
#!/bin/bash
# 沒有快取的密碼；要密碼時照真的 sudo 去叫密碼視窗（視窗替身會按取消）
if [ "${1:-}" = "-A" ]; then "$SUDO_ASKPASS" >/dev/null; fi
exit 1
EOF
chmod +x "$TMP/fakebin/osascript" "$TMP/simscutil/scutil" "$TMP/fake-sudo-bin/sudo"

DNS_VPN="resolver #1
  nameserver[0] : 114.114.114.114
  if_index : 14 (en0)
resolver #2
  nameserver[0] : 10.9.9.1
  if_index : 26 (utun5)"
DNS_TAILSCALE="resolver #1
  nameserver[0] : 114.114.114.114
  if_index : 14 (en0)
resolver #2
  domain   : ts.net
  nameserver[0] : 100.100.100.100
  if_index : 25 (utun4)"

make_copy() { # 名稱 main|bad|unreach
    local name="$1" variant="$2" out="$TMP/copies/$1.sh"
    local base="http://127.0.0.1:$ORIGIN_PORT" ghbase="http://127.0.0.1:$ORIGIN_PORT/gh"
    local hkbase="http://127.0.0.1:$ORIGIN_PORT/hk"
    case "$variant" in
        bad) base="http://127.0.0.1:$ORIGIN_PORT/bad" ;;
        unreach)
            base="http://127.0.0.1:$CLOSED_PORT"
            ghbase="$base/gh"
            hkbase="$base/hk"
            ;;
    esac
    # 正式碼會重設 PATH；只在測試副本把替身目錄接在前面。
    sed -e 's|^    PATH="/usr/bin:/bin:/usr/sbin:/sbin"$|    PATH="$LIVE_FAKE_PATH:/usr/bin:/bin:/usr/sbin:/sbin"|' \
        -e "s|^MS_BASE=.*|MS_BASE=\"$base\"|" \
        -e "s|^MS_CLAIM_URL=.*|MS_CLAIM_URL=\"http://127.0.0.1:$ORIGIN_PORT/setup/claim\"|" \
        -e "s|^MS_WHERE_URL=.*|MS_WHERE_URL=\"http://where.twmac.test/setup/where\"|" \
        -e "s|^MS_GUARD_URL=.*|MS_GUARD_URL=\"http://127.0.0.1:$ORIGIN_PORT/download/twmac-netguard-mac.bash\"|" \
        -e "s|^MS_CHECK_URL=.*|MS_CHECK_URL=\"http://127.0.0.1:$ORIGIN_PORT/check\"|" \
        -e "s|^MS_HK_BASE=.*|MS_HK_BASE=\"$hkbase\"|" \
        -e "s|^MS_GH_BASE=.*|MS_GH_BASE=\"$ghbase\"|" \
        -e "s|^MS_SUB_PREFIX=.*|MS_SUB_PREFIX=\"http://127.0.0.1:$ORIGIN_PORT/s/\"|" \
        -e "s|^MS_CLASH_VERSION=.*|MS_CLASH_VERSION=\"$CLASH_VER\"|" \
        -e "s|^MS_DMG_\(ARM\)=.*|MS_DMG_\1=\"$DMG_NAME\"|" -e "s|^MS_DMG_\(X64\)=.*|MS_DMG_\1=\"$DMG_NAME\"|" \
        -e "s|^MS_DMG_\([A-Z0-9]*\)_SHA=.*|MS_DMG_\1_SHA=\"$DMG_SHA\"|" \
        -e "s|^MS_DMG_\([A-Z0-9]*\)_SIZE=.*|MS_DMG_\1_SIZE=$DMG_SIZE|" \
        "$ENGINE" > "$out" || return 1
    grep -qF 'PATH="$LIVE_FAKE_PATH:' "$out" || return 1
    if grep -q '^MS_HK_BASE="__HK_BASE__"$' "$out" || grep -q '^MS_BASE="https://my.twmac.cc"' "$out" ||
        grep -q '^MS_SUB_PREFIX="https://sub' "$out"; then
        return 1
    fi
    chmod 755 "$out"
}

config_hashes() {
    local f
    for f in verge.yaml config.yaml clash-verge.yaml profiles.yaml; do
        if [ -f "$CFG/$f" ]; then shasum -a 256 "$CFG/$f" | awk '{print $1}'; else echo missing; fi
    done | tr '\n' ' '
}

echo "测试机：$(uname -m)，$(sw_vers -productVersion 2>/dev/null)，使用者 $(id -un)"
live_cleanup_all

# ---------- 準備：下載一次官方 DMG 當假來源、開假節點與假伺服器 ----------
CLASH_VER="${LIVE_CLASH_VERSION:-2.6.0}"
case "$CLASH_VER-$(uname -m)" in
    2.5.10-arm64) DMG_ARCH=aarch64; DMG_SHA="40d4a7da4543d75f573a5cfcc31543b0b4bf7e02caa122a9ca50654859585839"; DMG_SIZE=80769307 ;;
    2.5.10-x86_64) DMG_ARCH=x64; DMG_SHA="b1d6938680f3e411b5961e56591faaa92c95e9676f54ebfdfa98b7eab374023e"; DMG_SIZE=86532364 ;;
    2.6.0-arm64) DMG_ARCH=aarch64; DMG_SHA="e0360833025103b036bd9b2f3480290f977046139e97f82926602da943c13bd4"; DMG_SIZE=81234346 ;;
    2.6.0-x86_64) DMG_ARCH=x64; DMG_SHA="bae56dc12ee370f5ed1871fe84dc9fba0a77b13edf75aaf367f0b9811baf57b5"; DMG_SIZE=87024181 ;;
    *) echo "不支持的版本或架构：$CLASH_VER $(uname -m)"; exit 1 ;;
esac
DMG_NAME="Clash.Verge_${CLASH_VER}_$DMG_ARCH.dmg"
WANT_DNS="114.114.114.114"
[ "$CLASH_VER" = 2.6.0 ] && WANT_DNS="114.114.114.114 223.5.5.5 1.1.1.1"
echo "Clash 版本：$CLASH_VER"
FIXTURE="$TMP/fixture/$DMG_NAME"
curl --noproxy '*' -fL --retry 3 --connect-timeout 15 --max-time 600 \
    -o "$FIXTURE" "https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v$CLASH_VER/$DMG_NAME" \
    >/dev/null 2>&1 || { echo "下載官方 DMG 失敗，無法測試。"; exit 1; }
if [ "$(shasum -a 256 "$FIXTURE" | awk '{print $1}')" != "$DMG_SHA" ] ||
    [ "$(wc -c < "$FIXTURE" | tr -d ' ')" != "$DMG_SIZE" ]; then
    echo "官方 DMG 指紋或大小不符。"
    exit 1
fi

IFACE=$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')
PHYS_IP=""
[ -n "$IFACE" ] && PHYS_IP=$(ipconfig getifaddr "$IFACE" 2>/dev/null || true)
if [ -z "$PHYS_IP" ]; then
    PHYS_IP=$(ifconfig 2>/dev/null | awk '
        /^en[0-9]+:/ { name = $1; sub(/:$/, "", name) }
        /^[ \t]+inet / && name != "" && ip == "" { ip = $2 }
        END { print ip }')
fi
if [ -z "$PHYS_IP" ]; then echo "找不到實體網卡位址，無法建立假節點。"; exit 1; fi
echo "實體網卡位址：$PHYS_IP"

python3 "$HERE/live-server.py" node "$PHYS_IP" "$TMP/node.port" "$TMP/node.hits" >"$TMP/node.log" 2>&1 &
NODE_PID=$!
wait_file "$TMP/node.port" 600 || { echo "假節點沒有啟動：$(cat "$TMP/node.log")"; exit 1; }
NODE_PORT=$(cat "$TMP/node.port")
python3 "$HERE/live-server.py" origin "$TMP/origin.port" "$FIXTURE" "$GUARD_FILE" "$PHYS_IP" "$NODE_PORT" "$DMG_NAME" >"$TMP/origin.log" 2>&1 &
ORIGIN_PID=$!
wait_file "$TMP/origin.port" 600 || { echo "假伺服器沒有啟動：$(cat "$TMP/origin.log")"; exit 1; }
ORIGIN_PORT=$(cat "$TMP/origin.port")
health=$(curl --noproxy '*' -fsS --max-time 5 "http://127.0.0.1:$ORIGIN_PORT/health" 2>/dev/null)
check "假伺服器健康" "$health" "ok"
CLOSED_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
RUN_PATH_PREFIX=""; FAKE_SCUTIL_DNS_FILE=""

make_copy main main && ok "建立主測試副本" || bad "建立主測試副本"
make_copy bad bad && ok "建立壞檔測試副本" || bad "建立壞檔測試副本"
make_copy unreach unreach && ok "建立連不上測試副本" || bad "建立連不上測試副本"

SVC=$(primary_service_name)
[ -n "$SVC" ] || { echo "找不到主要網路服務，無法測試。"; exit 1; }
echo "主要網路服務：$SVC"

# ---------- 1. 乾淨狀態完整安裝 ----------
queue_answers
watch_clash > "$TMP/watch.log" 2>&1 &
WATCH_PID=$!
run_copy main "$TMP/main.log" "$GOOD_CODE"
RC=$?
kill "$WATCH_PID" 2>/dev/null || true
check "1.1 乾淨安裝結束碼 0" "$RC" "0"
hasf "1.2 顯示裝好了" "$TMP/main.log" '装好了'
hasf "1.3 顯示斷網守護保護中" "$TMP/main.log" '断网守护保护中'
hasf "1.4 顯示已連上台灣" "$TMP/main.log" '已经连上台湾'
hasf "1.5 顯示 DNS 沒有洩露" "$TMP/main.log" 'DNS 没有泄露'
check "1.6 App 裝到應用程式" "1" "$([ -d "$APP" ] && echo 1 || echo 0)"
check "1.6b App 執行檔存在" "1" "$([ -x "$APP/Contents/MacOS/clash-verge" ] && echo 1 || echo 0)"
check "1.7 Clash 背景服務 plist 存在" "1" "$([ -f "$SVC_PLIST" ] && echo 1 || echo 0)"
check "1.8 開機自啟 LaunchAgent 存在" "1" "$([ -f "$HOME/Library/LaunchAgents/io.github.clash-verge-rev.clash-verge-rev.plist" ] && echo 1 || echo 0)"
hasf "1.9 verge 虛擬網卡開" "$CFG/verge.yaml" '^enable_tun_mode: true$'
hasf "1.10 verge 開機自啟開" "$CFG/verge.yaml" '^enable_auto_launch: true$'
hasf "1.11 verge 自動檢查更新關" "$CFG/verge.yaml" '^auto_check_update: false$'
hasf "1.12 verge DNS 覆寫關" "$CFG/verge.yaml" '^enable_dns_settings: false$'
hasf "1.13 clash IPv6 關" "$CFG/config.yaml" '^ipv6: false$'
hasf "1.14 clash 嚴格路由開" "$CFG/config.yaml" '^  strict-route: true$'
if tun_present; then ok "1.15 虛擬網卡出現"; else bad "1.15 虛擬網卡出現"; fi
if query_fakeip; then ok "1.16 實測查詢拿到 198.18 網段"; else bad "1.16 實測查詢拿到 198.18 網段"; fi
if guard_protected; then ok "1.17 守護保護中"; else bad "1.17 守護保護中"; fi
check "1.18 守護檔案指紋不變" "$GUARD_SHA" "$(shasum -a 256 '/Library/Application Support/TWMAC NetGuard/netguard-mac.sh' 2>/dev/null | awk '{print $1}')"
if user_can_read "$APP/Contents/MacOS/clash-verge" && user_can_read "$APP/Contents/MacOS/verge-mihomo" &&
    user_can_read '/Library/Application Support/TWMAC NetGuard/netguard-mac.sh' &&
    user_can_read '/Applications/TWMac 断网守护.app/Contents/MacOS/app-main.sh'; then
    ok "1.18b 一般使用者读得到守护 App 与 Clash 里的档案"
else
    bad "1.18b 一般使用者读得到守护 App 与 Clash 里的档案"
fi
check "1.19 主要網路 DNS 是佔位值" "$WANT_DNS" "$(primary_dns | tr -d '\r' | tr '\n' ' ' | sed 's/ $//')"
hits=$(grep -c '^tw$' "$TMP/node.hits" 2>/dev/null || true)
check "1.20b where 檢查走假節點" "1" "$([ "${hits:-0}" -ge 1 ] && echo 1 || echo 0)"
hasf "1.21 紀錄檔有 install.ok" "$HOME/Library/Logs/TWMacMacSetup.log" 'install\.ok$'
check "1.22 紀錄檔只有本人可讀" "600" "$(stat -f '%Lp' "$HOME/Library/Logs/TWMacMacSetup.log" 2>/dev/null)"
hasnotf "1.23 紀錄檔沒有代碼、網址、IP" "$HOME/Library/Logs/TWMacMacSetup.log" "$GOOD_CODE|sub\.stonebridgecargo|://|114\.114|198\.18"
check "1.24 暫存已清乾淨" "0" "$(temp_leftovers)"

if [ "$RC" -ne 0 ]; then finish; exit 1; fi # 裝不起來，後面都不用測

# ---------- 2. 重現 12-29：刪掉 114，檢查會報漏；修復後變好（守護開著） ----------
sudo networksetup -setdnsservers "$SVC" Empty >/dev/null 2>&1 || true
flush_dns
queue_answers
run_copy main "$TMP/repair-114.log"
RC=$?
check "2.1 12-29 修復結束碼 0" "$RC" "0"
if [ "$CLASH_VER" = 2.6.0 ]; then # 2.6.0 會自己把被刪掉的 DNS 補回來，檢查時已經正常
    hasf "2.2 2.6.0 自己補回 DNS，檢查正常" "$TMP/repair-114.log" 'DNS 没有泄露'
else
    hasf "2.2 修復前報 DNS 設定被改掉" "$TMP/repair-114.log" '✗ 这台 Mac 的 DNS 设置被改掉了'
    hasf "2.3 修復顯示 DNS 設定改回來" "$TMP/repair-114.log" 'DNS 设置改回来了'
    hasf "2.4 修復後顯示修好了" "$TMP/repair-114.log" '修好了，DNS 没有泄露'
fi
check "2.5 DNS 已填回佔位值" "$WANT_DNS" "$(primary_dns | tr -d '\r' | tr '\n' ' ' | sed 's/ $//')"
if query_fakeip; then ok "2.6 修復後實測查詢拿到 198.18"; else bad "2.6 修復後實測查詢拿到 198.18"; fi
if guard_protected; then ok "2.7 修復後守護仍保護中"; else bad "2.7 修復後守護仍保護中"; fi

# ---------- 3. 模擬別的程式搶 DNS ----------
printf '%s\n' "$DNS_VPN" > "$TMP/vpn-dns.txt"
cp /bin/sleep "$TMP/fake-openvpn"
chmod +x "$TMP/fake-openvpn"
"$TMP/fake-openvpn" 300 >/dev/null 2>&1 &
VPN_PID=$!
sleep 0.5
queue_answers
RUN_PATH_PREFIX="$TMP/simscutil" FAKE_SCUTIL_DNS_FILE="$TMP/vpn-dns.txt" run_copy main "$TMP/repair-vpn.log"
RC=$?
check "3.1 其他 VPN 修復不會成功（不代關）" "1" "$([ "$RC" -ne 0 ] && echo 1 || echo 0)"
hasf "3.2 說出其他 VPN 名稱" "$TMP/repair-vpn.log" 'OpenVPN 占用了 DNS'
hasf "3.3 請客人自己關掉" "$TMP/repair-vpn.log" '请先关掉OpenVPN'
hasf "3.4 結論還差一步" "$TMP/repair-vpn.log" '还差一步'
if kill -0 "$VPN_PID" 2>/dev/null; then ok "3.5 沒有替客人關掉 VPN"; else bad "3.5 沒有替客人關掉 VPN"; fi
has_vpn_summary=$(grep -c '6 占用 DNS 的程序：其他 VPN' "$TMP/repair-vpn.log" 2>/dev/null || true)
clip_vpn=$(pbpaste 2>/dev/null | grep -c '6 占用 DNS 的程序：其他 VPN' || true)
check "3.6 剪貼簿摘要寫其他 VPN" "1" "$([ "${has_vpn_summary:-0}" -ge 1 ] || [ "${clip_vpn:-0}" -ge 1 ] && echo 1 || echo 0)"
hasnotf "3.7 畫面不印 IP" "$TMP/repair-vpn.log" '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'
kill "$VPN_PID" 2>/dev/null || true
VPN_PID=""
RUN_PATH_PREFIX=""; FAKE_SCUTIL_DNS_FILE=""

printf '%s\n' "$DNS_TAILSCALE" > "$TMP/tailscale-dns.txt"
queue_answers "先不要"
RUN_PATH_PREFIX="$TMP/simscutil" FAKE_SCUTIL_DNS_FILE="$TMP/tailscale-dns.txt" run_copy main "$TMP/repair-tailscale.log"
RC=$?
check "3.8 Tailscale 按先不要不會成功" "1" "$([ "$RC" -ne 0 ] && echo 1 || echo 0)"
hasf "3.9 說出 Tailscale 占用 DNS" "$TMP/repair-tailscale.log" '✗ Tailscale 占用了 DNS'
hasf "3.10 先不要就跳過" "$TMP/repair-tailscale.log" '你选了先不改 Tailscale'
hasf "3.11 沒修好請找客服" "$TMP/repair-tailscale.log" '还没修好，请找客服'
if guard_protected; then ok "3.12 守護仍保護中"; else bad "3.12 守護仍保護中"; fi
RUN_PATH_PREFIX=""; FAKE_SCUTIL_DNS_FILE=""

# ---------- 4. 守護開著時刪掉 114，再修復成功 ----------
sudo networksetup -setdnsservers "$SVC" Empty >/dev/null 2>&1 || true
flush_dns
queue_answers
run_copy main "$TMP/repair-guard.log"
RC=$?
check "4.1 守護開著時修復結束碼 0" "$RC" "0"
if [ "$CLASH_VER" = 2.6.0 ]; then want='DNS 没有泄露'; else want='修好了，DNS 没有泄露'; fi
hasf "4.2 修復成功結論" "$TMP/repair-guard.log" "$want"
check "4.3 DNS 填回佔位值" "$WANT_DNS" "$(primary_dns | tr -d '\r' | tr '\n' ' ' | sed 's/ $//')"
if query_fakeip; then ok "4.4 修復後查詢拿到 198.18"; else bad "4.4 修復後查詢拿到 198.18"; fi
if guard_protected; then ok "4.5 守護仍保護中、沒有被關"; else bad "4.5 守護仍保護中、沒有被關"; fi

# ---------- 5. 已有 Clash：設定檔指紋前後相同 ----------
BEFORE_HASH=$(config_hashes)
queue_answers "先不用"
run_copy main "$TMP/existing-skip.log" "$GOOD_CODE"
RC=$?
check "5.1 已有 Clash 選先不用結束碼 0" "$RC" "0"
hasf "5.2 顯示已經裝過 Clash" "$TMP/existing-skip.log" '这台 Mac 已经装过 Clash'
hasf "5.3 顯示什麼都沒有改" "$TMP/existing-skip.log" '什么都没有改'
check "5.4 已有 Clash 指紋前後相同" "$BEFORE_HASH" "$(config_hashes)"
queue_answers "帮我检查"
run_copy main "$TMP/existing-check.log" "$GOOD_CODE"
RC=$?
check "5.5 已有 Clash 選幫我檢查結束碼 0" "$RC" "0"
hasf "5.6 改跑檢查並修復" "$TMP/existing-check.log" 'TWMac 检查并修复 DNS'
check "5.7 檢查沒有改設定" "$BEFORE_HASH" "$(config_hashes)"

# ---------- 6. 恢復 DNS 子指令 ----------
queue_answers "退出 Clash 并恢复"
run_copy main "$TMP/restore.log" restore-dns
RC=$?
check "6.1 恢復 DNS 結束碼 0" "$RC" "0"
hasf "6.2 顯示恢復好了" "$TMP/restore.log" '恢复好了'
hasf "6.3 顯示改回自動取得" "$TMP/restore.log" 'DNS 已经改回自动获取'
if pgrep -x clash-verge >/dev/null 2>&1; then bad "6.4 Clash 已退出"; else ok "6.4 Clash 已退出"; fi
if primary_dns | grep -q "There aren't any DNS Servers set on"; then ok "6.5 DNS 已改回自動取得"; else bad "6.5 DNS 已改回自動取得（$(primary_dns)）"; fi
sleep 2
if network_ok; then ok "6.5b 恢復 DNS 後網路可用"; else bad "6.5b 恢復 DNS 後網路可用"; fi
if guard_protected; then bad "6.5c 不再用 Clash 後守護保護已停"; else ok "6.5c 不再用 Clash 後守護保護已停"; fi

live_cleanup_all
check "6.6 清理後 App 不在" "0" "$([ -e "$APP" ] && echo 1 || echo 0)"
check "6.7 清理後守護不在" "0" "$([ -e '/Library/Application Support/TWMAC NetGuard/netguard-mac.sh' ] && echo 1 || echo 0)"
if network_ok; then ok "6.8 清理後網路可用"; else bad "6.8 清理後網路可用"; fi

# ---------- 7. 失敗情境：各走一次，網路都還能用 ----------
queue_answers "__CANCEL__"
run_copy main "$TMP/wrong-code.log" "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
RC=$?
check "7.1 代碼錯要失敗" "1" "$([ "$RC" -ne 0 ] && echo 1 || echo 0)"
hasf "7.2 代碼錯顯示線路沒領到" "$TMP/wrong-code.log" '线路没有领到'
check "7.3 代碼錯沒有裝 Clash" "0" "$([ -e "$APP" ] && echo 1 || echo 0)"
check "7.4 代碼錯暫存清乾淨" "0" "$(temp_leftovers)"
if network_ok; then ok "7.5 代碼錯後網路可用"; else bad "7.5 代碼錯後網路可用"; fi

queue_answers
run_copy bad "$TMP/badfile.log" "$GOOD_CODE"
RC=$?
check "7.6 下載壞檔要失敗" "1" "$([ "$RC" -ne 0 ] && echo 1 || echo 0)"
hasf "7.7 壞檔顯示下載檔案不完整" "$TMP/badfile.log" '下载的文件不完整'
hasf "7.8 壞檔說為了安全不安裝" "$TMP/badfile.log" '为了安全，没有安装这个文件'
check "7.9 壞檔沒有裝 Clash" "0" "$([ -e "$APP" ] && echo 1 || echo 0)"
check "7.10 壞檔暫存清乾淨" "0" "$(temp_leftovers)"
if network_ok; then ok "7.11 壞檔後網路可用"; else bad "7.11 壞檔後網路可用"; fi

queue_answers
run_copy unreach "$TMP/unreach.log" "$GOOD_CODE"
RC=$?
check "7.12 連不上要失敗" "1" "$([ "$RC" -ne 0 ] && echo 1 || echo 0)"
hasf "7.13 連不上顯示下載不了" "$TMP/unreach.log" '3/7 下载不了'
hasf "7.14 連不上顯示三條路線都連不上" "$TMP/unreach.log" '三条下载路线都连不上'
check "7.15 連不上沒有裝 Clash" "0" "$([ -e "$APP" ] && echo 1 || echo 0)"
check "7.16 連不上暫存清乾淨" "0" "$(temp_leftovers)"
if network_ok; then ok "7.17 連不上後網路可用"; else bad "7.17 連不上後網路可用"; fi

queue_answers
RUN_PATH_PREFIX="$TMP/fake-sudo-bin" run_copy main "$TMP/cancel-password.log" "$GOOD_CODE"
RC=$?
check "7.18 密碼取消要失敗" "1" "$([ "$RC" -ne 0 ] && echo 1 || echo 0)"
hasf "7.19 密碼取消停在第 4 步" "$TMP/cancel-password.log" '4/7 没有输入密码'
hasf "7.20 密碼取消結論" "$TMP/cancel-password.log" '什么都没有装'
check "7.21 密碼取消沒有裝 Clash" "0" "$([ -e "$APP" ] && echo 1 || echo 0)"
check "7.22 密碼取消沒有殘留 DMG 掛載" "0" "$(hdiutil info 2>/dev/null | grep -c "$FIXTURE")"
check "7.23 密碼取消暫存清乾淨" "0" "$(temp_leftovers)"
if network_ok; then ok "7.24 密碼取消後網路可用"; else bad "7.24 密碼取消後網路可用"; fi
RUN_PATH_PREFIX=""

finish
[ "$FAIL" -eq 0 ]
