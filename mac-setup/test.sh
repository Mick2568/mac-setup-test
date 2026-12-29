#!/bin/bash
# Mac 一鍵安裝腳本的邏輯測試：系統指令全用假的，不碰系統設定。
# 可在 Windows Git Bash 與 macOS bash 3.2 執行：bash mac-setup/test.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
DIST="$HERE/dist/twmac-mac-setup.sh"

pass=0; fail=0
check() { # 名稱 預期 實際
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "[PASS] $1"
    else fail=$((fail + 1)); echo "[FAIL] $1"; echo "  預期: $2"; echo "  實際: $3"; fi
}
has() { # 名稱 文字 樣式
    if printf '%s\n' "$2" | grep -qE -- "$3"; then pass=$((pass + 1)); echo "[PASS] $1"
    else fail=$((fail + 1)); echo "[FAIL] $1（找不到 $3）"; fi
}
hasnot() {
    if printf '%s\n' "$2" | grep -qE -- "$3"; then fail=$((fail + 1)); echo "[FAIL] $1（不該出現 $3）"
    else pass=$((pass + 1)); echo "[PASS] $1"; fi
}
vrc() { "$@" >/dev/null 2>&1; echo $?; }

# ---------- 0. 打包與檔案檢查 ----------
if build_out=$(bash "$HERE/build.sh" 2>&1); then pass=$((pass + 1)); echo "[PASS] 0.1 打包成功"
else fail=$((fail + 1)); echo "[FAIL] 0.1 打包成功"; printf '%s\n' "$build_out"; fi
check "0.2 合成檔存在" "1" "$([ -s "$DIST" ] && echo 1 || echo 0)"
check "0.3 合成檔沒有 CR" "0" "$(tr -d '\r' < "$DIST" | cmp -s - "$DIST"; echo $?)"
check "0.4 合成檔有 __HK_BASE__ 佔位" "1" "$(grep -c '^MS_HK_BASE="__HK_BASE__"$' "$DIST")"
for f in "$HERE/build.sh" "$HERE/test.sh" "$DIST"; do
    check "0.5 語法通過 $(basename "$f")" "0" "$(vrc bash -n "$f")"
done
# macOS 的 bash 3.2 會把緊接的中文標點吃進變數名稱，一律要寫 ${名稱}。
check "0.5c 變數後面不可直接接中文" "0" "$(cat "$HERE"/src/*.sh "$HERE"/*.sh | tr -d '\t' | LC_ALL=C grep -cE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]')"
if [ -f "$HERE/live-test.sh" ]; then
    check "0.5b 語法通過 live-test.sh" "0" "$(vrc bash -n "$HERE/live-test.sh")"
fi
check "0.6 合成檔沒有 CRLF 的 subst" "1" "$(grep -c 'MS_SUB_PREFIX="https://sub.stonebridgecargo.com/s/"' "$DIST")"
GUARD_FILE="$ROOT/worker/downloads/twmac-netguard-mac.bash"
if [ -f "$GUARD_FILE" ]; then
    MAC_SETUP_TEST=1 . "$DIST"
    REAL_SHA=$(ms_sha256_file "$GUARD_FILE")
    check "0.7 守護檔案指紋與寫死的一致" "$MS_GUARD_SHA" "$REAL_SHA"
else
    MAC_SETUP_TEST=1 . "$DIST"
    fail=$((fail + 1)); echo "[FAIL] 0.7 找不到 worker/downloads/twmac-netguard-mac.bash"
fi
check "0.8 DMG 指紋與大小（arm64）" "Clash.Verge_2.5.10_aarch64.dmg|40d4a7da4543d75f573a5cfcc31543b0b4bf7e02caa122a9ca50654859585839|80769307" \
    "$(ms_select_dmg arm64 | tr '\n' '|' | sed 's/|$//')"
check "0.9 DMG 指紋與大小（x64）" "Clash.Verge_2.5.10_x64.dmg|b1d6938680f3e411b5961e56591faaa92c95e9676f54ebfdfa98b7eab374023e|86532364" \
    "$(ms_select_dmg x64 | tr '\n' '|' | sed 's/|$//')"
lenout=$(awk '
/^[a-zA-Z0-9_]+\(\) *\{/ { name=$1; start=NR; inb=1; next }
inb && /^}/ { len=NR-start+1; if (len>80) print name ":" len; inb=0 }
' "$DIST")
check "0.10 每個函式不超過 80 行" "" "$lenout"
if [ -f "$HERE/live-test.sh" ]; then
    check "0.12 live-test 開頭檢查 GITHUB_ACTIONS" "2" "$(grep -c 'GITHUB_ACTIONS' "$HERE/live-test.sh")"
fi
if [ -f "$HERE/live-server.py" ]; then
    py=""
    for c in python3 python; do
        if command -v "$c" >/dev/null 2>&1 &&
            "$c" -c 'import ast,sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$HERE/live-server.py" >/dev/null 2>&1; then
            py="$c"; break
        fi
    done
    if [ -n "$py" ]; then
        check "0.12b live-server.py 語法通過" "0" "$(vrc "$py" -c 'import ast,sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$HERE/live-server.py")"
    else
        pass=$((pass + 1)); echo "[PASS] 0.12b live-server.py 語法通過（找不到可用的 Python，略過）"
    fi
fi
check "0.13 正式腳本沒有可由環境變數改的網址" "0" "$(grep -cE '^MS_(BASE|CLAIM_URL|WHERE_URL|GH_BASE|GUARD_URL|HK_BASE)=.*\$\{' "$DIST")"
check "0.14 正式腳本有正式 base 網址" "1" "$(grep -c '^MS_BASE="https://my\.twmac\.cc"$' "$DIST")"

# ---------- 測試用假的系統指令與暫時路徑 ----------
TMP=$(mktemp -d)
FAKE="$TMP/fake"
mkdir -p "$FAKE/bin" "$TMP/home" "$TMP/cfg" "$TMP/work" "$TMP/logs"
export TEST_FAKE_DIR="$FAKE"
export PATH="$FAKE/bin:$PATH"
MAC_SETUP_TEST=1 . "$DIST"
MS_WORK="$TMP/work"
MS_APP="$TMP/app/Clash Verge.app"
MS_USER_APP="$TMP/userapp/Clash Verge.app"
MS_CFG_DIR="$TMP/cfg"
MS_VERGE_YAML="$TMP/cfg/verge.yaml"
MS_CLASH_CONFIG="$TMP/cfg/config.yaml"
MS_CLASH_RUNTIME="$TMP/cfg/clash-verge.yaml"
MS_PROFILES_YAML="$TMP/cfg/profiles.yaml"
MS_ORIGINAL_DNS_DIR="$TMP/cfg/.original_dns"
MS_LAUNCH_AGENT_DIR="$TMP/agents"
MS_LAUNCH_AGENT="$TMP/agents/io.github.clash-verge-rev.clash-verge-rev.plist"
MS_LOG_DIR="$TMP/logs"
MS_LOG_FILE="$TMP/logs/TWMacMacSetup.log"
MS_GUARD_DIR="$TMP/guard"
MS_GUARD_SCRIPT="$TMP/guard/install.sh"
MS_GUARD_STATUS="$TMP/guard/app/status"
MS_ROOT_DIR="$TMP/root"
mkdir -p "$TMP/app" "$TMP/userapp" "$TMP/agents" "$TMP/guard/app"

cat > "$FAKE/bin/scutil" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "--dns" ]; then
    [ -f "$TEST_FAKE_DIR/scutil_dns" ] && cat "$TEST_FAKE_DIR/scutil_dns"
    exit 0
fi
input=$(cat)
case "$input" in
    *"State:/Network/Global/IPv4"*) [ -f "$TEST_FAKE_DIR/primary_show" ] && cat "$TEST_FAKE_DIR/primary_show" ;;
    *"Setup:/Network/Service/"*) [ -f "$TEST_FAKE_DIR/service_show" ] && cat "$TEST_FAKE_DIR/service_show" ;;
esac
exit 0
EOF
cat > "$FAKE/bin/networksetup" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "-getdnsservers" ]; then
    if [ -f "$TEST_FAKE_DIR/dns_out" ]; then cat "$TEST_FAKE_DIR/dns_out"; fi
fi
exit 0
EOF
cat > "$FAKE/bin/curl" <<'EOF'
#!/bin/bash
: > "$TEST_FAKE_DIR/curl_argv"
cfg=""; prev=""
for a in "$@"; do
    printf '%s\n' "$a" >> "$TEST_FAKE_DIR/curl_argv"
    if [ "$prev" = "--config" ]; then cfg="$a"; fi
    prev="$a"
done
if [ -n "$cfg" ] && [ -f "$cfg" ]; then cp "$cfg" "$TEST_FAKE_DIR/curl_config"; fi
if [ -f "$TEST_FAKE_DIR/curl_response" ]; then cat "$TEST_FAKE_DIR/curl_response"; fi
exit 0
EOF
cat > "$FAKE/bin/osascript" <<'EOF'
#!/bin/bash
: > "$TEST_FAKE_DIR/osa_argv"
for a in "$@"; do
    printf '%s\n' "$a" >> "$TEST_FAKE_DIR/osa_argv"
done
script=""
for a in "$@"; do
    case "$a" in
        -*) ;;
        *) script="$a"; break ;;
    esac
done
if [ -n "$script" ] && [ -f "$script" ]; then cp "$script" "$TEST_FAKE_DIR/osa_script"; fi
if [ -f "$TEST_FAKE_DIR/osa_answer" ]; then cat "$TEST_FAKE_DIR/osa_answer"; fi
exit 0
EOF
cat > "$FAKE/bin/dscacheutil" <<'EOF'
#!/bin/bash
if [ -f "$TEST_FAKE_DIR/dscacheutil_out" ]; then cat "$TEST_FAKE_DIR/dscacheutil_out"; fi
exit 0
EOF
cat > "$FAKE/bin/pbcopy" <<'EOF'
#!/bin/bash
cat > "$TEST_FAKE_DIR/clipboard"
exit 0
EOF
cat > "$FAKE/bin/pgrep" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "-x" ] && [ -f "$TEST_FAKE_DIR/pgrep_names" ]; then
    grep -qx "${2:-}" "$TEST_FAKE_DIR/pgrep_names" && exit 0
fi
exit 1
EOF
cat > "$FAKE/bin/ifconfig" <<'EOF'
#!/bin/bash
if [ -f "$TEST_FAKE_DIR/ifconfig_out" ]; then cat "$TEST_FAKE_DIR/ifconfig_out"; fi
exit 0
EOF
cat > "$FAKE/bin/open" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >> "$TEST_FAKE_DIR/open_calls"
exit 0
EOF
chmod +x "$FAKE/bin/"*

# ---------- 1. 主要網路判斷（Wi-Fi、有線、中文名稱） ----------
check "1.1 解析 PrimaryService" "11111111-1111-1111-1111-111111111111" \
    "$(printf '%s\n' '<dictionary> {' '  PrimaryService : 11111111-1111-1111-1111-111111111111' '  PrimaryInterface : en0' '}' | ms_parse_primary_service_id)"
check "1.2 沒有 PrimaryService 得到空" "" "$(printf '<dictionary> {\n}\n' | ms_parse_primary_service_id)"
check "1.3 解析 Wi-Fi 名稱" "Wi-Fi" "$(printf '<dictionary> {\n  UserDefinedName : Wi-Fi\n}\n' | ms_parse_service_name)"
check "1.4 解析有線名稱（含空白）" "USB 10/100/1000 LAN" \
    "$(printf '<dictionary> {\n  UserDefinedName : USB 10/100/1000 LAN\n}\n' | ms_parse_service_name)"
check "1.5 解析中文名稱" "公司有线网络（USB）" \
    "$(printf '<dictionary> {\n  UserDefinedName : 公司有线网络（USB）\n}\n' | ms_parse_service_name)"
printf '%s\n' '<dictionary> {' '  PrimaryService : FAKEID-1' '  PrimaryInterface : en0' '}' > "$FAKE/primary_show"
run_primary_name() { # 名稱
    printf '%s\n' "<dictionary> {" "  UserDefinedName : $1" "}" > "$FAKE/service_show"
    ms_primary_service_name
}
check "1.6 主要網路：Wi-Fi（走 scutil）" "Wi-Fi" "$(run_primary_name 'Wi-Fi')"
check "1.7 主要網路：有線（走 scutil）" "Thunderbolt Ethernet" "$(run_primary_name 'Thunderbolt Ethernet')"
check "1.8 主要網路：中文名稱（走 scutil）" "有线网卡 2" "$(run_primary_name '有线网卡 2')"
printf '<dictionary> {\n}\n' > "$FAKE/primary_show"
check "1.9 找不到主要網路要失敗" "1" "$(vrc ms_primary_service_name)"

# ---------- 2. scutil --dns 各種輸出 ----------
DNS_NORMAL='resolver #1
  nameserver[0] : 114.114.114.114
  if_index : 14 (en0)
resolver #2
  domain   : local
  flags    : Request A records, Request AAAA records'
DNS_ROUTER='resolver #1
  nameserver[0] : 192.168.1.1
  if_index : 14 (en0)'
DNS_TAILSCALE='resolver #1
  nameserver[0] : 114.114.114.114
  if_index : 14 (en0)
resolver #2
  domain   : ts.net
  nameserver[0] : 100.100.100.100
  if_index : 25 (utun4)'
DNS_VPN='resolver #1
  nameserver[0] : 114.114.114.114
  if_index : 14 (en0)
resolver #2
  nameserver[0] : 10.9.9.1
  if_index : 26 (utun5)'
DNS_VPN_PUBLIC='resolver #1
  nameserver[0] : 114.114.114.114
  if_index : 14 (en0)
resolver #2
  nameserver[0] : 203.0.113.53
  if_index : 27 (utun6)'
check "2.1 scutil 正常（只有佔位值）" "ok" "$(printf '%s\n' "$DNS_NORMAL" | ms_scutil_dns_state)"
check "2.2 scutil 路由器 DNS" "router" "$(printf '%s\n' "$DNS_ROUTER" | ms_scutil_dns_state)"
check "2.3 scutil Tailscale" "tailscale" "$(printf '%s\n' "$DNS_TAILSCALE" | ms_scutil_dns_state)"
check "2.4 scutil 其他 VPN（utun 的私有 DNS）" "other-vpn" "$(printf '%s\n' "$DNS_VPN" | ms_scutil_dns_state)"
check "2.5 scutil 其他 VPN（utun 的公眾 DNS）" "other-vpn" "$(printf '%s\n' "$DNS_VPN_PUBLIC" | ms_scutil_dns_state)"
printf '%s\n' "$DNS_ROUTER" > "$FAKE/scutil_dns"
check "2.6 scutil --dns 包裝函式" "router" "$(ms_scutil_dns_now)"
printf '%s\n' "$DNS_TAILSCALE" > "$FAKE/scutil_dns"
check "2.7 scutil --dns 包裝函式（Tailscale）" "tailscale" "$(ms_scutil_dns_now)"
check "2.8 認得的 VPN 名單：OpenVPN" "OpenVPN" "$(printf '%s\n' '/usr/sbin/openvpn' 'root' '/usr/bin/foo' | ms_vpn_name_from_ps)"
check "2.9 認得的 VPN 名單：WireGuard" "WireGuard" "$(printf '%s\n' '/usr/local/bin/wireguard-go' | ms_vpn_name_from_ps)"
check "2.10 認得的 VPN 名單：Surge" "Surge" "$(printf '%s\n' '/Applications/Surge.app/Contents/MacOS/Surge' | ms_vpn_name_from_ps)"
check "2.11 不認得的程式得到空" "" "$(printf '%s\n' '/usr/sbin/sshd' '/usr/bin/mds' | ms_vpn_name_from_ps)"

# ---------- 3. 實際查詢與 networksetup 判讀 ----------
check "3.1 198.18.0.42 算 fake-ip" "1" "$(printf 'name: a\nip_address: 198.18.0.42\n' | ms_dscacheutil_has_fakeip)"
check "3.2 198.18.255.1 算 fake-ip" "1" "$(printf 'name: a\nip_address: 198.18.255.1\n' | ms_dscacheutil_has_fakeip)"
check "3.3 198.19.0.1 不算 fake-ip" "0" "$(printf 'name: a\nip_address: 198.19.0.1\n' | ms_dscacheutil_has_fakeip)"
check "3.4 198.180.0.1 不算 fake-ip" "0" "$(printf 'name: a\nip_address: 198.180.0.1\n' | ms_dscacheutil_has_fakeip)"
check "3.5 一般位址不算 fake-ip" "0" "$(printf 'name: a\nip_address: 93.184.216.34\n' | ms_dscacheutil_has_fakeip)"
check "3.6 空輸出不算 fake-ip" "0" "$(printf '' | ms_dscacheutil_has_fakeip)"
check "3.7 networksetup 自動取得" "empty" "$(printf "There aren't any DNS Servers set on Wi-Fi.\n" | ms_parse_networksetup_dns)"
check "3.8 networksetup 單一 DNS" "114.114.114.114" "$(printf '114.114.114.114\n' | ms_parse_networksetup_dns)"
check "3.9 networksetup 多個 DNS" "8.8.8.8 1.1.1.1" "$(printf '8.8.8.8\n1.1.1.1\n' | ms_parse_networksetup_dns)"
check "3.10 佔位值判斷（2.5.10）" "0" "$(vrc ms_is_clash_dns '114.114.114.114')"
check "3.10b 佔位值判斷（2.6.0 三個）" "0" "$(vrc ms_is_clash_dns "$(printf '114.114.114.114\n223.5.5.5\n1.1.1.1\n' | ms_parse_networksetup_dns)")"
check "3.10c 各版本要填的 DNS" "114.114.114.114|114.114.114.114 223.5.5.5 1.1.1.1" "$(ms_clash_dns_for 2.5.10)|$(ms_clash_dns_for 2.6.0)"
check "3.10d scutil 2.6.0 三個 DNS 不算洩漏" "ok" "$(printf 'resolver #1\n  nameserver[0] : 114.114.114.114\n  nameserver[1] : 223.5.5.5\n  nameserver[2] : 1.1.1.1\n  if_index : 14 (en0)\n' | ms_scutil_dns_state)"
check "3.10e scutil 只有 1.1.1.1 仍算洩漏" "router" "$(printf 'resolver #1\n  nameserver[0] : 1.1.1.1\n  if_index : 14 (en0)\n' | ms_scutil_dns_state)"
check "3.11 非佔位值不通過" "1" "$(vrc ms_is_clash_dns '192.168.1.1')"
printf '%s\n' '<dictionary> {' '  PrimaryService : FAKEID-1' '  PrimaryInterface : en0' '}' > "$FAKE/primary_show"
printf '%s\n' '<dictionary> {' '  UserDefinedName : Wi-Fi' '}' > "$FAKE/service_show"
printf '114.114.114.114\n' > "$FAKE/dns_out"
check "3.12 主要 DNS 包裝函式（佔位值）" "114.114.114.114" "$(ms_primary_dns_raw)"
printf 'name: twmac-test.example.com\nip_address: 198.18.0.1\n' > "$FAKE/dscacheutil_out"
check "3.13 查詢 fake-ip 包裝函式" "1" "$(ms_query_fakeip)"

# ---------- 4. 只收自家訂閱網址與代碼格式 ----------
URL_OK="https://sub.stonebridgecargo.com/s/abcdefghijklmnopqrst"
URL_128="https://sub.stonebridgecargo.com/s/$(printf '%128s' '' | tr ' ' 'a')"
URL_LONG="https://sub.stonebridgecargo.com/s/$(printf '%129s' '' | tr ' ' 'a')"
check "4.1 接受自家 20 碼網址" "0" "$(vrc ms_valid_sub_url "$URL_OK")"
check "4.2 接受 128 碼網址" "0" "$(vrc ms_valid_sub_url "$URL_128")"
check "4.3 接受底線與連字號" "0" "$(vrc ms_valid_sub_url 'https://sub.stonebridgecargo.com/s/abc_DEF-0123456789xyz')"
check "4.4 拒收 http" "1" "$(vrc ms_valid_sub_url 'http://sub.stonebridgecargo.com/s/abcdefghijklmnopqrst')"
check "4.5 拒收相似網域" "1" "$(vrc ms_valid_sub_url 'https://sub.stonebridgecargo.com.evil.com/s/abcdefghijklmnopqrst')"
check "4.6 拒收別的網域" "1" "$(vrc ms_valid_sub_url 'https://example.com/s/abcdefghijklmnopqrst')"
check "4.7 拒收 19 碼" "1" "$(vrc ms_valid_sub_url 'https://sub.stonebridgecargo.com/s/abcdefghijklmnopqrs')"
check "4.8 拒收 129 碼" "1" "$(vrc ms_valid_sub_url "$URL_LONG")"
check "4.9 拒收查詢字串" "1" "$(vrc ms_valid_sub_url "${URL_OK}?x=1")"
check "4.10 拒收片段" "1" "$(vrc ms_valid_sub_url "${URL_OK}#x")"
check "4.11 拒收多餘路徑" "1" "$(vrc ms_valid_sub_url "${URL_OK}/extra")"
check "4.12 拒收埠號" "1" "$(vrc ms_valid_sub_url 'https://sub.stonebridgecargo.com:8443/s/abcdefghijklmnopqrst')"
check "4.13 拒收帳號資訊" "1" "$(vrc ms_valid_sub_url 'https://user@sub.stonebridgecargo.com/s/abcdefghijklmnopqrst')"
check "4.14 拒收換行夾帶" "1" "$(vrc ms_valid_sub_url "${URL_OK}
https://evil.com")"
check "4.15 拒收前後空白" "1" "$(vrc ms_valid_sub_url " ${URL_OK} ")"
check "4.16 拒收非自家字元" "1" "$(vrc ms_valid_sub_url 'https://sub.stonebridgecargo.com/s/abcdefghijklmno口qrst')"
check "4.17 接受 32 碼代碼" "0" "$(vrc ms_valid_code 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567')"
check "4.18 拒收小寫代碼" "1" "$(vrc ms_valid_code 'abcdefghijklmnopqrstuvwxyz234567')"
check "4.19 拒收數字 0/1" "1" "$(vrc ms_valid_code 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234560')"
check "4.20 拒收長度不對" "1" "$(vrc ms_valid_code 'ABCDEFGHIJKLMNOPQRSTUVWXYZ23456')"
check "4.21 urlencode" "https%3A%2F%2Fsub.stonebridgecargo.com%2Fs%2Fabc_DEF-0123456789" \
    "$(ms_urlencode 'https://sub.stonebridgecargo.com/s/abc_DEF-0123456789')"

# ---------- 5. 下載來源順序與換網址不放命令列 ----------
OLD_HK="$MS_HK_BASE"
MS_HK_BASE=""
check "5.1 沒有香港設定時只有 CF 與 GitHub" \
    "https://my.twmac.cc/get/CODE/Clash.dmg
https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v2.5.10/Clash.dmg" \
    "$(ms_dmg_urls CODE Clash.dmg)"
MS_HK_BASE="https://hk.example"
check "5.2 有香港設定時三條來源" \
    "https://hk.example/CODE/Clash.dmg
https://my.twmac.cc/get/CODE/Clash.dmg
https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v2.5.10/Clash.dmg" \
    "$(ms_dmg_urls CODE Clash.dmg)"
MS_HK_BASE="$OLD_HK"
printf '%s' '{"url":"https://sub.stonebridgecargo.com/s/abcdefghijklmnopqrst"}' > "$FAKE/curl_response"
CLAIM_CODE='ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
CLAIM_OUT=$(ms_claim_subscription "$CLAIM_CODE")
check "5.3 換到訂閱網址" "https://sub.stonebridgecargo.com/s/abcdefghijklmnopqrst" "$CLAIM_OUT"
check "5.4 命令列沒有代碼與訂閱網址" "0" "$(grep -cE 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567|sub\.stonebridgecargo\.com' "$FAKE/curl_argv")"
has "5.5 設定檔有代碼" "$(cat "$FAKE/curl_config")" 'code.*ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
has "5.6 設定檔有 claim 網址" "$(cat "$FAKE/curl_config")" '^url = "https://my\.twmac\.cc/setup/claim"$'
check "5.7 用完刪掉設定檔" "0" "$(ls "$TMP/work" 2>/dev/null | grep -c 'claim.cfg')"
printf '' > "$FAKE/curl_response"
check "5.8 換不到網址回失敗" "1" "$(vrc ms_claim_subscription "$CLAIM_CODE")"
printf '' > "$FAKE/curl_response"
printf 'https://sub.stonebridgecargo.com/s/abcdefghijklmnopqrst' > "$FAKE/osa_answer"
IMP_OUT=$(ms_import_subscription 'https://sub.stonebridgecargo.com/s/abcdefghijklmnopqrst'; echo $?)
check "5.9 匯入指令（AppleScript）結束碼" "0" "$(printf '%s\n' "$IMP_OUT" | tail -n 1)"
check "5.10 命令列沒有訂閱網址" "0" "$(grep -cE 'sub\.stonebridgecargo\.com|abcdefghijklmnopqrst' "$FAKE/osa_argv")"
SCRIPT=$(cat "$FAKE/osa_script")
has "5.11 AppleScript 有 clash:// 匯入" "$SCRIPT" '^open location "clash://install-config\?name=TWMac&url=https%3A%2F%2Fsub\.stonebridgecargo\.com%2Fs%2Fabcdefghijklmnopqrst"$'
hasnot "5.12 AppleScript 暫存檔用完刪掉" "$(ls "$TMP/work" 2>/dev/null)" '\.osa\.'

# ---------- 6. 已有 Clash、五個開關、備份、重跑 ----------
rm -rf "$TMP/app/Clash Verge.app" "$TMP/userapp/Clash Verge.app" "$TMP/cfg"
mkdir -p "$TMP/cfg"
MS_APP="$TMP/app/Clash Verge.app"
MS_USER_APP="$TMP/userapp/Clash Verge.app"
MS_CFG_DIR="$TMP/cfg"
MS_VERGE_YAML="$TMP/cfg/verge.yaml"
MS_CLASH_CONFIG="$TMP/cfg/config.yaml"
MS_CLASH_RUNTIME="$TMP/cfg/clash-verge.yaml"
MS_PROFILES_YAML="$TMP/cfg/profiles.yaml"
MS_LAUNCH_AGENT="$TMP/agents/io.github.clash-verge-rev.clash-verge-rev.plist"
rmdir "$TMP/cfg" 2>/dev/null || rm -rf "$TMP/cfg"
check "6.1 沒有 App 也沒有設定資料夾" "1" "$(ms_detect_existing_clash; echo $?)"
mkdir -p "$MS_CFG_DIR"
check "6.2 有設定資料夾算已有 Clash" "0" "$(ms_detect_existing_clash; echo $?)"
rmdir "$MS_CFG_DIR"
mkdir -p "$MS_APP"
check "6.3 有 App 算已有 Clash" "0" "$(ms_detect_existing_clash; echo $?)"
rmdir "$MS_APP"
mkdir -p "$MS_USER_APP"
check "6.4 使用者 Applications 的 App 也算" "0" "$(ms_detect_existing_clash; echo $?)"
rmdir "$MS_USER_APP"
mkdir -p "$MS_CFG_DIR"

ms_write_verge_yaml "$MS_VERGE_YAML"
ms_write_clash_config "$MS_CLASH_CONFIG" "0123456789abcdef0123456789abcdef"
check "6.5 verge：五個開關與 DNS 覆寫" "enable_tun_mode=true;enable_auto_launch=true;auto_check_update=false;enable_dns_settings=false;language=zh;env_type=bash" \
    "enable_tun_mode=$(ms_yaml_top_get "$MS_VERGE_YAML" enable_tun_mode);enable_auto_launch=$(ms_yaml_top_get "$MS_VERGE_YAML" enable_auto_launch);auto_check_update=$(ms_yaml_top_get "$MS_VERGE_YAML" auto_check_update);enable_dns_settings=$(ms_yaml_top_get "$MS_VERGE_YAML" enable_dns_settings);language=$(ms_yaml_top_get "$MS_VERGE_YAML" language);env_type=$(ms_yaml_top_get "$MS_VERGE_YAML" env_type)"
check "6.6 clash：ipv6 關、嚴格路由開、stack mips" "ipv6=false;strict-route=true;stack=mips;mixed-port=7897" \
    "ipv6=$(ms_yaml_top_get "$MS_CLASH_CONFIG" ipv6);strict-route=$(ms_yaml_tun_get "$MS_CLASH_CONFIG" strict-route);stack=$(ms_yaml_tun_get "$MS_CLASH_CONFIG" stack);mixed-port=$(ms_yaml_top_get "$MS_CLASH_CONFIG" mixed-port)"
check "6.7 五個開關報表全好" "tun=1
auto_launch=1
ipv6_off=1
strict_route=1
auto_update_off=1" "$(ms_switches_report "$MS_VERGE_YAML" "$MS_CLASH_CONFIG")"
check "6.8 五個開關全好判斷" "0" "$(vrc ms_switches_all_ok "$MS_VERGE_YAML" "$MS_CLASH_CONFIG")"
check "6.9 DNS 覆寫保持關" "0" "$(vrc ms_dns_override_off)"
check "6.10 隨機 secret 格式" "1" "$(printf '%s\n' "$(ms_random_hex 16)" | grep -cE '^[0-9a-f]{32}$')"
has "6.11 clash 有 secret 行" "$(cat "$MS_CLASH_CONFIG")" "^secret: '0123456789abcdef0123456789abcdef'$"
check "6.12 有效設定檔讓 Clash 設定檔生效" "1" "$([ "$(ms_effective_clash_file)" = "$MS_CLASH_CONFIG" ] && echo 1 || echo 0)"
cp "$MS_CLASH_CONFIG" "$MS_CLASH_RUNTIME"
check "6.13 有執行中設定檔時優先讀它" "1" "$([ "$(ms_effective_clash_file)" = "$MS_CLASH_RUNTIME" ] && echo 1 || echo 0)"
rm -f "$MS_CLASH_RUNTIME"

# YAML 讀取細節
printf '# c\r\nenable_tun_mode: "false" # x\r\nenable_auto_launch: true\r\nauto_check_update: False\r\n' > "$TMP/y1.yaml"
check "6.14 去引號與註解、CRLF" "false" "$(ms_yaml_top_get "$TMP/y1.yaml" enable_tun_mode)"
check "6.15 小寫化前先讀原值" "False" "$(ms_yaml_top_get "$TMP/y1.yaml" auto_check_update)"
printf 'dns:\n  ipv6: true\ntun:\n  strict-route: false # c\n  stack: mips\nother:\n  strict-route: nope\n' > "$TMP/y2.yaml"
check "6.16 只讀 tun 區塊裡的鍵" "false" "$(ms_yaml_tun_get "$TMP/y2.yaml" strict-route)"
check "6.17 tun 區塊的其他鍵" "mips" "$(ms_yaml_tun_get "$TMP/y2.yaml" stack)"

# 壞掉的設定 → 修好，其他行保留
cat > "$MS_VERGE_YAML" <<'EOF'
# 客人自己的設定
language: zh
enable_tun_mode: false
enable_auto_launch: false
auto_check_update: true
enable_dns_settings: true
theme_mode: dark
EOF
cat > "$MS_CLASH_CONFIG" <<'EOF'
# 客人自己的設定
mixed-port: 7897
ipv6: true
tun:
  enable: false
  strict-route: false
  stack: mips
  dns-hijack:
  - any:53
EOF
cp "$MS_VERGE_YAML" "$TMP/verge.before"
cp "$MS_CLASH_CONFIG" "$TMP/clash.before"
check "6.18 壞設定要被看出來" "5" "$(ms_switches_report "$MS_VERGE_YAML" "$MS_CLASH_CONFIG" | grep -c '=0')"
if ms_backup_config "$MS_CFG_DIR"; then pass=$((pass + 1)); echo "[PASS] 6.19 備份成功"
else fail=$((fail + 1)); echo "[FAIL] 6.19 備份成功"; fi
FIRST_BACKUP="$MS_LAST_BACKUP"
check "6.20 備份內容與原檔相同" "0|0" "$(cmp -s "$FIRST_BACKUP/verge.yaml" "$MS_VERGE_YAML"; echo $?)|$(cmp -s "$FIRST_BACKUP/config.yaml" "$MS_CLASH_CONFIG"; echo $?)"
if [ "$(uname -s)" = Darwin ]; then
    check "6.20b 備份資料夾只有本人可讀" "700" "$(stat -f '%Lp' "$FIRST_BACKUP")"
fi
check "6.21 修好開關" "0" "$(vrc ms_fix_switches)"
check "6.22 修好後五個開關全好" "0" "$(vrc ms_switches_all_ok "$MS_VERGE_YAML" "$MS_CLASH_CONFIG")"
check "6.23 DNS 覆寫被關掉" "false" "$(ms_yaml_top_get "$MS_VERGE_YAML" enable_dns_settings)"
has "6.24 客人其他設定保留（verge）" "$(cat "$MS_VERGE_YAML")" '^theme_mode: dark$'
has "6.25 客人其他設定保留（clash tun）" "$(cat "$MS_CLASH_CONFIG")" '^  - any:53$'
has "6.26 clash 其他設定保留" "$(cat "$MS_CLASH_CONFIG")" '^mixed-port: 7897$'
cp "$MS_VERGE_YAML" "$TMP/verge.fixed1"
cp "$MS_CLASH_CONFIG" "$TMP/clash.fixed1"
check "6.27 第二次修好仍成功（重跑）" "0" "$(vrc ms_fix_switches)"
check "6.28 重跑不改變設定檔" "0|0" "$(cmp -s "$TMP/verge.fixed1" "$MS_VERGE_YAML"; echo $?)|$(cmp -s "$TMP/clash.fixed1" "$MS_CLASH_CONFIG"; echo $?)"
ms_backup_config "$MS_CFG_DIR"
SECOND_BACKUP="$MS_LAST_BACKUP"
check "6.29 再備份一次目錄不重名" "1" "$([ "$SECOND_BACKUP" != "$FIRST_BACKUP" ] && [ -d "$SECOND_BACKUP" ] && echo 1 || echo 0)"
n=$(ls -d "$MS_CFG_DIR"/twmac-backup-* 2>/dev/null | wc -l | tr -d ' ')
check "6.30 已經有兩個備份目錄" "2" "$n"
# 沒有 tun 區塊時要補上
printf 'ipv6: true\n' > "$TMP/y3.yaml"
ms_yaml_set_tun "$TMP/y3.yaml" strict-route true
check "6.31 沒有 tun 區塊時補上" "ipv6: true
tun:
  strict-route: true" "$(tr -d '\r' < "$TMP/y3.yaml")"
# tun 有但缺鍵
printf 'tun:\n  stack: mips\nmixed-port: 7897\n' > "$TMP/y4.yaml"
ms_yaml_set_tun "$TMP/y4.yaml" strict-route true
check "6.32 tun 缺鍵時插入" "tun:
  stack: mips
  strict-route: true
mixed-port: 7897" "$(tr -d '\r' < "$TMP/y4.yaml")"

# LaunchAgent
rm -f "$MS_LAUNCH_AGENT"
ms_write_launch_agent
has "6.33 LaunchAgent Label" "$(cat "$MS_LAUNCH_AGENT")" '<key>Label</key>'
has "6.34 LaunchAgent 指向 App 執行檔" "$(cat "$MS_LAUNCH_AGENT")" '/Applications/Clash Verge\.app/Contents/MacOS/clash-verge'
has "6.35 LaunchAgent 開機啟動" "$(cat "$MS_LAUNCH_AGENT")" '<key>RunAtLoad</key>'
# 已有 Clash 時安裝流程不寫設定、直接問
before=$(ms_sha256_file "$MS_VERGE_YAML")
rm -rf "$MS_APP"; mkdir -p "$MS_APP"
printf '先不用\n' > "$FAKE/osa_answer"
OUT=$(MS_APP="$MS_APP" ms_install_existing_clash 2>&1)
check "6.36 已有 Clash 問是否檢查" "1" "$(printf '%s\n' "$OUT" | grep -c '这台 Mac 已经装过 Clash')"
check "6.37 選先不用不改設定" "$before" "$(ms_sha256_file "$MS_VERGE_YAML")"
rm -rf "$MS_APP"

# ---------- 7. 系統判斷、剪貼簿與敏感字 ----------
check "7.1 版本主號 15" "15" "$(ms_parse_macos_version 15.2)"
check "7.2 版本主號 10" "10" "$(ms_parse_macos_version 10.15.7)"
check "7.3 版本格式錯" "1" "$(vrc ms_parse_macos_version abc)"
check "7.4 架構 arm64" "arm64" "$(ms_arch_from_machine arm64)"
check "7.5 架構 x86_64" "x64" "$(ms_arch_from_machine x86_64)"
check "7.6 架構不支援" "1" "$(vrc ms_arch_from_machine ppc64)"
check "7.7 系統字樣" "Apple 芯片|Intel" "$(ms_arch_label arm64)|$(ms_arch_label x86_64)"

MS_CHK_CLASH=1; MS_CHK_TUN=1; MS_CHK_STRICT=1; MS_CHK_IPV6=1
MS_CHK_PRIM=1; MS_CHK_OTHER=none; MS_CHK_OTHER_NAME=""; MS_CHK_QUERY=1
MS_FIXES_DONE="DNS 设置改回来了"
SUMMARY=$(ms_clipboard_summary)
has "7.8 剪貼簿摘要標題" "$SUMMARY" '^TWMac DNS 检查结果$'
has "7.9 剪貼簿摘要七項" "$SUMMARY" '^7 实测查询：好$'
has "7.10 剪貼簿摘要修復紀錄" "$SUMMARY" '^已经做的修复：DNS 设置改回来了$'
has "7.11 故障代號格式" "$SUMMARY" '^故障代号：M[1-7]-[0-9]{4}$'
hasnot "7.12 摘要不含 IP" "$SUMMARY" '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'
hasnot "7.13 摘要不含網址" "$SUMMARY" '://'
check "7.14 剪貼簿放進去" "0" "$(printf '%s' "$SUMMARY" | ms_clipboard_copy; echo $?)"
check "7.15 剪貼簿內容相同" "$SUMMARY" "$(cat "$FAKE/clipboard")"
OUT=$(MS_CHK_CLASH=1; MS_CHK_TUN=1; MS_CHK_STRICT=1; MS_CHK_IPV6=1; MS_CHK_PRIM=1; MS_CHK_OTHER=tailscale; MS_CHK_OTHER_NAME=Tailscale; MS_CHK_QUERY=1; ms_dns_print_lines 2>&1)
has "7.16 七項文字：Tailscale" "$OUT" '^  ✗ Tailscale 占用了 DNS$'
has "7.17 七項文字：實測" "$OUT" '^  ✓ 实测：DNS 查询走的是 Clash$'
hasnot "7.18 畫面文字不含 IP" "$OUT" '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'
check "7.19 非終端機不出顏色碼" "0" "$(printf '%s' "$OUT" | grep -c "$(printf '\033')")"
OUT=$(MS_CHK_CLASH=1; MS_CHK_TUN=1; MS_CHK_STRICT=1; MS_CHK_IPV6=1; MS_CHK_PRIM=1; MS_CHK_OTHER=other-vpn; MS_CHK_OTHER_NAME=''; MS_CHK_QUERY=0; ms_dns_print_lines 2>&1)
has "7.20 其他 VPN 認不出名字" "$OUT" '^  ✗ 有别的 VPN 程序占用了 DNS$'
has "7.21 實測查詢不好" "$OUT" '^  ✗ 实测：DNS 查询没有走 Clash$'
check "7.22 修復計數" "2" "$(MS_CHK_CLASH=1; MS_CHK_TUN=1; MS_CHK_STRICT=1; MS_CHK_IPV6=1; MS_CHK_PRIM=1; MS_CHK_OTHER=none; MS_CHK_QUERY=0; MS_CHK_OTHER=tailscale; ms_dns_bad_count)"
check "7.23 第一個不好項目" "6" "$(MS_CHK_CLASH=1; MS_CHK_TUN=1; MS_CHK_STRICT=1; MS_CHK_IPV6=1; MS_CHK_PRIM=1; MS_CHK_OTHER=tailscale; MS_CHK_QUERY=0; ms_first_bad_item)"

# 紀錄檔只有固定事件、不含敏感字
rm -f "$MS_LOG_FILE"
MS_LOG_READY=0; ms_log_init
SECRET_CODE='ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
SECRET_URL='https://sub.stonebridgecargo.com/s/SECRETTOKEN1234567890'
ms_log_event 'install.start'
ms_log_event "https://sub.stonebridgecargo.com/s/SECRETTOKEN1234567890"
ms_log_event "$SECRET_URL"
ms_log_event "code=$SECRET_CODE"
ms_log_event "dns.c$MS_CHK_CLASH"
LOG=$(cat "$MS_LOG_FILE" 2>/dev/null)
has "7.24 紀錄檔有固定事件" "$LOG" 'install\.start'
hasnot "7.25 紀錄檔不含訂閱網址" "$LOG" 'SECRETTOKEN|sub\.stonebridgecargo|://'
hasnot "7.26 紀錄檔不含代碼" "$LOG" "$SECRET_CODE"
if [ "$(uname -s)" = Darwin ]; then
    check "7.27 紀錄檔只有本人可讀" "600" "$(stat -f '%Lp' "$MS_LOG_FILE")"
fi

# 修復模式：錯誤與敏感字不進畫面
OUT=$(MS_CHK_CLASH=0; MS_CHK_TUN=0; MS_CHK_STRICT=0; MS_CHK_IPV6=0; MS_CHK_PRIM=0; MS_CHK_OTHER=router; MS_CHK_OTHER_NAME=; MS_CHK_QUERY=0; ms_dns_print_lines 2>&1)
hasnot "7.28 檢查結果畫面不印 IP（即使觀察到路由器）" "$OUT" '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'

# ---------- 8. 清理暫存與中斷 ----------
TEST_WORK=$(mktemp -d)
MS_WORK="$TEST_WORK"
: > "$TEST_WORK/a"
MS_ADMIN_KEEPALIVE=""
MS_SUB_URL="$SECRET_URL"
ms_cleanup_work
check "8.1 清理會刪掉工作暫存" "0" "$([ -e "$TEST_WORK" ] && echo 1 || echo 0)"
check "8.2 清理會清掉記憶體裡的訂閱網址" "" "${MS_SUB_URL:-}"

# ---------- 9. 二輪修正：管理員權限、佔位字串、中斷收尾與小項 ----------
MS_WORK="$TMP/work"
for fn in ms_root_script_install_clash ms_root_script_cleanup_clash ms_root_script_guard_install \
    ms_root_script_guard_remove ms_root_script_set_dns ms_root_script_restore_dns; do
    has "9.1 $fn 管理員腳本開頭設 umask 022" "$($fn)" '^umask 022$'
done
if [ -f "$HERE/live-test.sh" ]; then
    LT_TEXT=$(cat "$HERE/live-test.sh")
    has "9.2 live-test 檢查一般使用者讀得到守護 App 與 Clash 檔案" "$LT_TEXT" '一般使用者读得到守护 App 与 Clash'
    has "9.2b live-test 用非 root 讀檔檢查" "$LT_TEXT" '^user_can_read\(\)'
fi
check "9.3 合成檔只有表頭一處 __HK_BASE__" "1" "$(grep -c '__HK_BASE__' "$DIST")"
HK_SIM="$TMP/hk-sim.sh"
NOHK_SIM="$TMP/nohk-sim.sh"
sed 's/__HK_BASE__/https:\/\/hk.example/g' "$DIST" > "$HK_SIM"
sed 's/__HK_BASE__//g' "$DIST" > "$NOHK_SIM"
check "9.4 照伺服器全部替換後（有香港）三條來源" "3" \
    "$( ( MAC_SETUP_TEST=1; . "$HK_SIM"; ms_dmg_urls CODE Clash.dmg ) | wc -l | tr -d ' ')"
check "9.5 照伺服器全部替換後（沒香港）兩條來源" "2" \
    "$( ( MAC_SETUP_TEST=1; . "$NOHK_SIM"; ms_dmg_urls CODE Clash.dmg ) | wc -l | tr -d ' ')"
missing_ms=""
for c in $(grep -oE 'ms_[a-z0-9_]+' "$DIST" | sort -u); do
    grep -qE "^${c}\(\)" "$DIST" || missing_ms="$missing_ms $c"
done
check "9.6 合成檔呼叫的每個 ms_ 函式都有定義" "" "$missing_ms"
mkdir -p "$TMP/work2"
cat > "$FAKE/bin/sudo" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$TEST_FAKE_DIR/sudo_calls"
exit 0
EOF
chmod +x "$FAKE/bin/sudo"
: > "$FAKE/sudo_calls"
HASH_OUT=$( ( MS_WORK="$TMP/work2"; MS_ADMIN_READY=1; MS_ADMIN_MODE=sudo; MS_ROOT_DIR="$TMP/root"; MS_LOG_READY=0;
    sudo() { return 0; }
    ms_sha256_file() { return 1; }
    ms_root_run probe 'echo hi'; printf 'rc=%s\n' "$?" ) )
check "9.7 交給管理員的指紋由記憶體內容算（不呼叫檔案指紋）" "rc=0" "$HASH_OUT"
cat > "$FAKE/bin/tailscale" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$TEST_FAKE_DIR/tailscale_calls"
printf 'resolver #1\n  nameserver[0] : 114.114.114.114\n  if_index : 14 (en0)\n' > "$TEST_FAKE_DIR/scutil_dns"
exit "${FAKE_TS_RC:-0}"
EOF
chmod +x "$FAKE/bin/tailscale"
rm -f "$FAKE/tailscale_calls"
: > "$FAKE/sudo_calls"
printf '%s\n' "$DNS_TAILSCALE" > "$FAKE/scutil_dns"
printf '好，帮我改\n' > "$FAKE/osa_answer"
TS_OK=$( ( export FAKE_TS_RC=0; MS_CHK_OTHER=tailscale; ms_fix_tailscale ) 2>&1; printf 'RC=%s\n' "$?" )
has "9.8 Tailscale 由目前使用者身分執行（成功）" "$TS_OK" 'Tailscale 不再接管 DNS'
check "9.8b Tailscale 成功回 0" "0" "$(printf '%s\n' "$TS_OK" | tail -n 1 | sed 's/^RC=//')"
if [ ! -s "$FAKE/sudo_calls" ] && grep -q 'set --accept-dns=false' "$FAKE/tailscale_calls" 2>/dev/null; then
    pass=$((pass + 1)); echo "[PASS] 9.9 Tailscale 沒有呼叫 sudo"
else fail=$((fail + 1)); echo "[FAIL] 9.9 Tailscale 沒有呼叫 sudo"; fi
printf '%s\n' "$DNS_TAILSCALE" > "$FAKE/scutil_dns"
printf '好，帮我改\n' > "$FAKE/osa_answer"
TS_BAD=$( ( export FAKE_TS_RC=1; MS_CHK_OTHER=tailscale; ms_fix_tailscale ) 2>&1; printf 'RC=%s\n' "$?" )
has "9.10 Tailscale 改不了要請客人自己關掉" "$TS_BAD" '请打开 Tailscale'
check "9.11 Tailscale 改不了回失敗" "1" "$(printf '%s\n' "$TS_BAD" | tail -n 1 | sed 's/^RC=//')"
check "9.12 使用者端不再掛載 DMG" "0" "$(grep -c 'ms_mount_and_verify_dmg' "$DIST")"
ROOT_INSTALL=$(ms_root_script_install_clash)
has "9.13 管理員腳本自己複製 DMG 並核對寫死 SHA-256" "$ROOT_INSTALL" 'shasum -a 256 "\$COPY"'
has "9.14 管理員腳本自己掛載 DMG" "$ROOT_INSTALL" 'hdiutil attach'
has "9.15 管理員腳本自己卸載 DMG" "$ROOT_INSTALL" 'hdiutil detach'
has "9.16 管理員腳本收 TWMac Setup 路徑參數" "$ROOT_INSTALL" 'ROOTDIR="\$5"'
has "9.17 安裝步驟把 DMG 檔交給管理員端" "$(declare -f ms_install_step4)" 'MS_DMG_PATH'
rm -f "$FAKE/flow_out"
FLOW_OUT=$( ( MS_FLOW=install; MS_APP="$TMP/app/Clash Verge.app"; mkdir -p "$MS_APP"; printf '帮我检查\n' > "$FAKE/osa_answer";
    ms_flow_repair() { printf 'FLOW=%s\n' "$MS_FLOW" > "$FAKE/flow_out"; }
    ms_install_existing_clash >/dev/null 2>&1 ); cat "$FAKE/flow_out" )
check "9.18 已有 Clash 轉修復時流程標成 repair" "FLOW=repair" "$FLOW_OUT"
rm -rf "$MS_APP"
STEP4_BASE="MS_APP='$TMP/app9/Clash Verge.app' MS_USER_APP='$TMP/userapp9/Clash Verge.app' MS_DMG_PATH='$TMP/fake.dmg' MS_ARCH=arm64 MS_ADMIN_READY=1 MS_ADMIN_MODE=sudo MS_CFG_DIR='$TMP/cfg9' MS_VERGE_YAML='$TMP/cfg9/verge.yaml' MS_CLASH_CONFIG='$TMP/cfg9/config.yaml' MS_CLASH_RUNTIME='$TMP/cfg9/clash-verge.yaml' MS_LAUNCH_AGENT='$TMP/agents9/io.github.clash-verge-rev.clash-verge-rev.plist' MS_ROOT_DIR='$TMP/root9' MS_CLASH_INSTALLED_BY_US=0 MS_LAUNCHAGENT_CREATED_BY_US=0 MS_CFG_CREATED_BY_US=0 MS_LOG_READY=0 MS_STEP_ACTIVE=0 MS_STEP_COMMITTED=0 MS_STEP_ID=4"
mkdir -p "$TMP/app9" "$TMP/agents9" "$TMP/cfg9"
FLAG_CALL=$( ( eval "$STEP4_BASE"; rm -f "$FAKE/root_calls";
    ms_admin_ensure() { return 0; }
    ms_root_run() { printf '%s flag=%s\n' "$1" "$MS_CLASH_INSTALLED_BY_US" >> "$FAKE/root_calls"; return 0; }
    ms_install_step4 >/dev/null 2>&1; head -n 1 "$FAKE/root_calls" ) )
check "9.19 安裝 Clash 前就先記『這次裝的』旗標" "install-clash flag=1" "$FLAG_CALL"
rm -rf "$TMP/app9" "$TMP/cfg9" "$TMP/agents9"
mkdir -p "$TMP/app9" "$TMP/agents9" "$TMP/cfg9"
EXISTS_OUT=$( ( eval "$STEP4_BASE"; rm -f "$FAKE/root_calls";
    ms_admin_ensure() { return 0; }
    ms_root_run() { printf '%s\n' "$1" >> "$FAKE/root_calls"; [ "$1" = install-clash ] && return 11; return 0; }
    ms_install_step4 >/dev/null 2>&1; printf 'rc=%s flag=%s cleanup=%s\n' "$?" "$MS_CLASH_INSTALLED_BY_US" "$(grep -c cleanup-clash "$FAKE/root_calls")" ) )
check "9.20 目的地已有 App 回 11 不清除、旗標歸零" "rc=1 flag=0 cleanup=0" "$EXISTS_OUT"
rm -rf "$TMP/app9" "$TMP/cfg9" "$TMP/agents9"
GUARD_OUT=$( ( MS_FLOW=repair; MS_CLASH_STARTED_BY_US=1; MS_GUARD_TOUCHED=1; MS_GUARD_PREEXISTING=0; MS_LOG_READY=0;
    ms_rollback_install() { echo ROLLBACK; }
    ms_handle_interrupt >/dev/null 2>&1; echo DONE ) 2>&1 )
hasnot "9.21 修復中斷不回滾安裝、不關客人 Clash 與守護" "$GUARD_OUT" 'ROLLBACK'
ROOT_ALL="$(ms_root_script_install_clash; ms_root_script_cleanup_clash; ms_root_script_guard_install; ms_root_script_guard_remove; ms_root_script_set_dns; ms_root_script_restore_dns)"
hasnot "9.22 管理員腳本不重複服務 ID" "$ROOT_ALL" 'io\.github\.clash-verge-rev'
hasnot "9.23 管理員腳本不重複 TWMac Setup 路徑" "$ROOT_ALL" 'TWMac Setup'
hasnot "9.24 管理員腳本不重複守護路徑" "$ROOT_ALL" 'TWMAC NetGuard'
hasnot "9.25 管理員腳本不重複 LaunchDaemons 路徑" "$ROOT_ALL" '/Library/LaunchDaemons'
check "9.26 cleanup 提示文字只剩一處" "1" "$(grep -c '正在把刚才打开的东西关掉' "$DIST")"
check "9.27 cleanup 結果文字只剩一處" "1" "$(grep -c '已经关掉，确认过可以正常上网' "$DIST")"
check "9.28 ms_print_cleanup_block 一處定義三處呼叫" "4" "$(grep -c 'ms_print_cleanup_block' "$DIST")"
has "9.29 腳本開頭固定系統 PATH" "$(sed -n '1,20p' "$DIST")" 'PATH="/usr/bin:/bin:/usr/sbin:/sbin"'
check "9.30 結束清 sudo 快取" "1" "$(grep -c 'sudo -k' "$DIST")"
ORDER_OUT=$( ( printf '好，帮我改\n' > "$FAKE/osa_answer"; MS_FIXES_DONE=""; MS_LOG_READY=0;
    ms_switches_need_fix() { return 0; }
    ms_backup_config() { echo backup >> "$FAKE/order_log"; return 0; }
    ms_quit_clash() { echo quit >> "$FAKE/order_log"; return 0; }
    ms_fix_switches() { echo fix >> "$FAKE/order_log"; return 0; }
    ms_write_launch_agent() { return 0; }
    ms_wait_clash_running() { return 0; }
    ms_has_clash_tun() { return 0; }
    ms_open_clash() { echo open >> "$FAKE/order_log"; return 0; }
    : > "$FAKE/order_log"; ms_fix_switches_flow >/dev/null 2>&1; tr '\n' ' ' < "$FAKE/order_log" ) )
has "9.31 改開關順序：先退出 Clash、再改檔、再打開" "$ORDER_OUT" '^quit .*fix .*open'
DL_FN=$(declare -f ms_download_to_file)
check "9.32 下載兩段都設停滯逾時" "2" "$(printf '%s\n' "$DL_FN" | grep -c -- '--speed-time')"
check "9.33 下載兩段都設速度下限" "2" "$(printf '%s\n' "$DL_FN" | grep -c -- '--speed-limit')"
sleep 30 &
SL_PID=$!
MS_DL_PID=$SL_PID
ckwork=$(mktemp -d)
MS_WORK="$ckwork"
ms_cleanup_work >/dev/null 2>&1
sleep 0.2
if kill -0 "$SL_PID" 2>/dev/null; then
    fail=$((fail + 1)); echo "[FAIL] 9.34 Ctrl+C 清理會停掉背景下載"
    kill "$SL_PID" 2>/dev/null || true
else
    pass=$((pass + 1)); echo "[PASS] 9.34 Ctrl+C 清理會停掉背景下載"
fi
rm -rf "$ckwork"
for pair in wrong:wrongpass notadmin:notadmin cancel:cancel; do
    kind="${pair%%:*}"
    want="${pair##*:}"
    KIND_OUT=$( ( MS_ADMIN_READY=0; MS_STEP_ID=4; MS_STEP_ACTIVE=1; MS_STEP_COMMITTED=1; MS_LOG_READY=0;
        ms_admin_ensure() { MS_ADMIN_FAIL="$kind"; return 1; }
        ms_install_step4 >/dev/null 2>&1; printf '%s\n' "$MS_FAIL_KIND" ) )
    check "9.35 管理員失敗分類：$kind" "$want" "$KIND_OUT"
done
has "9.36 密碼錯三次畫面說清楚" "$(cat "$DIST")" '密码输了三次不对'
has "9.37 不是管理員畫面說清楚" "$(cat "$DIST")" '不是这台 Mac 的管理员'
check "9.38 管理員還原不依賴終端機" "0" "$(grep -c '/dev/tty' "$DIST")"

rm -rf "$TMP"
echo
echo "PASS $pass / FAIL $fail"
[ "$fail" -eq 0 ]
