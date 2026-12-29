# ===== 00-header.sh =====
#!/bin/bash
# TWMac Mac 一鍵安裝與 DNS 檢查修復（規格 docs/spec-20261229-mac-one-click.md）
# 只用 macOS 內建工具與 bash 3.2；畫面文字簡體中文，註解繁體中文。
# 正式腳本不可有測試後門，也不可由環境變數改網址。

if [ "${MAC_SETUP_TEST:-}" != 1 ]; then
    PATH="/usr/bin:/bin:/usr/sbin:/sbin"
    export PATH
fi

MS_VERSION="1.0.0"

MS_APP="/Applications/Clash Verge.app"
MS_USER_APP="$HOME/Applications/Clash Verge.app"
MS_CFG_DIR="$HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
MS_VERGE_YAML="$MS_CFG_DIR/verge.yaml"
MS_CLASH_CONFIG="$MS_CFG_DIR/config.yaml"
MS_CLASH_RUNTIME="$MS_CFG_DIR/clash-verge.yaml"
MS_PROFILES_YAML="$MS_CFG_DIR/profiles.yaml"
MS_ORIGINAL_DNS_DIR="$MS_CFG_DIR/.original_dns"
MS_LAUNCH_AGENT_DIR="$HOME/Library/LaunchAgents"
MS_LAUNCH_AGENT="$MS_LAUNCH_AGENT_DIR/io.github.clash-verge-rev.clash-verge-rev.plist"
MS_LOG_DIR="$HOME/Library/Logs"
MS_LOG_FILE="$MS_LOG_DIR/TWMacMacSetup.log"

# 對外網址：正式碼內寫死；香港主下載網址的佔位由伺服器回傳腳本時全部替換，沒設定就是空字串。
MS_BASE="https://my.twmac.cc"
MS_CLAIM_URL="$MS_BASE/setup/claim"
MS_WHERE_URL="$MS_BASE/setup/where"
MS_GUARD_URL="$MS_BASE/download/twmac-netguard-mac.bash"
MS_CHECK_URL="https://ip.net.coffee/claude/"
MS_HK_BASE="__HK_BASE__"
MS_GH_BASE="https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v2.6.0"
MS_SUB_PREFIX="https://sub.stonebridgecargo.com/s/"

# Clash Verge Rev v2.6.0（brief 釘死）
MS_CLASH_VERSION="2.6.0"
MS_DMG_ARM="Clash.Verge_2.6.0_aarch64.dmg"
MS_DMG_ARM_SHA="e0360833025103b036bd9b2f3480290f977046139e97f82926602da943c13bd4"
MS_DMG_ARM_SIZE=81234346
MS_DMG_X64="Clash.Verge_2.6.0_x64.dmg"
MS_DMG_X64_SHA="bae56dc12ee370f5ed1871fe84dc9fba0a77b13edf75aaf367f0b9811baf57b5"
MS_DMG_X64_SIZE=87024181

# 守護檔案指紋（worker/downloads/twmac-netguard-mac.bash）
MS_GUARD_FILE="twmac-netguard-mac.bash"
MS_GUARD_SHA="a8133c44d40248096a809cc7acd9b1cf3b9409f802de7ed2db94b785a65f46cb"
MS_GUARD_DIR="/Library/Application Support/TWMAC NetGuard"
MS_GUARD_SCRIPT="$MS_GUARD_DIR/netguard-mac.sh"
MS_GUARD_STATUS="$MS_GUARD_DIR/app/status"
MS_GUARD_LABEL="com.twmac.netguard"

# Clash Verge Rev v2.6.0 Mac 背景服務（clash-verge-service-ipc v2.8.2）
MS_CLASH_SERVICE_ID="io.github.clash-verge-rev.clash-verge-rev.service"
MS_CLASH_SERVICE_PLIST="/Library/LaunchDaemons/$MS_CLASH_SERVICE_ID.plist"
MS_CLASH_SERVICE_STATE="/Library/Application Support/clash-verge-service"
MS_CLASH_HELPER_DIR="/Library/PrivilegedHelperTools"
MS_ROOT_DIR="/Library/Application Support/TWMac Setup"
MS_TAILSCALE_CLI="/Applications/Tailscale.app/Contents/MacOS/Tailscale"

# Clash 開虛擬網卡時自己填的 DNS：2.5.x 只填一個，2.6.0 起填三個（順序固定）。
MS_DNS_PLACEHOLDER="114.114.114.114"
MS_DNS_PLACEHOLDER_26="114.114.114.114 223.5.5.5 1.1.1.1"
MS_TAILSCALE_DNS="100.100.100.100"
MS_MIN_MACOS=11
MS_MIN_DISK_KB=1048576

MS_CFG_CREATED_BY_US=0
MS_LAUNCHAGENT_CREATED_BY_US=0
MS_CLASH_INSTALLED_BY_US=0
MS_CLASH_STARTED_BY_US=0
MS_GUARD_TOUCHED=0
MS_GUARD_PREEXISTING=0
MS_KEEP_CLASH=0
MS_SUCCESS=0
MS_ADMIN_READY=0
MS_ADMIN_MODE=""
MS_ADMIN_FAIL=""
MS_ADMIN_KEEPALIVE=""
MS_DL_PID=""
MS_WORK=""
MS_STEP_ACTIVE=0
MS_STEP_COMMITTED=0
MS_STEP_EXTRA=0
MS_LOG_READY=0
MS_FIXES_DONE=""
MS_GUARD_ACTIVE=0
MS_LAST_BACKUP=""

# ===== 10-text.sh =====
# ---------- 畫面文字與紀錄（排版照 docs/design/mac-setup/terminal.md） ----------

ms_use_color() {
    [ -t 1 ] || return 1
    case "${TERM:-dumb}" in dumb|'') return 1 ;; esac
    return 0
}

ms_color() { # ok|bad|bold|reset
    ms_use_color || return 0
    case "$1" in
        ok) printf '\033[32m' ;;
        bad) printf '\033[31m' ;;
        bold) printf '\033[1m' ;;
        reset) printf '\033[0m' ;;
    esac
}

ms_sym() { # 記號加顏色：ok / bad / dot / arrow
    case "$1" in
        ok) ms_color ok; printf '✓'; ms_color reset ;;
        bad) ms_color bad; printf '✗'; ms_color reset ;;
        dot) printf '·' ;;
        arrow) ms_color bold; printf '→'; ms_color reset ;;
    esac
}

ms_log_init() {
    MS_LOG_READY=0
    mkdir -p "$MS_LOG_DIR" 2>/dev/null || return 0
    ( umask 077; : >> "$MS_LOG_FILE" ) 2>/dev/null || return 0
    chmod 600 "$MS_LOG_FILE" 2>/dev/null || true
    MS_LOG_READY=1
    return 0
}

ms_log_event() { # 只接受固定事件代號（不含空白、網址、IP、代碼）
    [ "$MS_LOG_READY" = 1 ] || return 0
    case "$1" in ''|*[!A-Za-z0-9_.:-]*) return 0 ;; esac
    case "$1" in *://*) return 0 ;; esac
    [ ${#1} -le 64 ] || return 0
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$MS_LOG_FILE" 2>/dev/null || true
}

ms_print_install_intro() {
    printf '\n'
    ms_color bold; printf '  TWMac 一键安装\n'; ms_color reset
    printf '  全程自动，大约几分钟。中间请不要关掉这个窗口。\n\n'
}

ms_print_check_intro() {
    printf '\n'
    ms_color bold; printf '  TWMac 检查并修复 DNS\n'; ms_color reset
    printf '  大约一分钟。中间请不要关掉这个窗口。\n\n'
}

ms_print_restore_intro() {
    printf '\n'
    ms_color bold; printf '  TWMac 恢复 DNS\n'; ms_color reset
    printf '\n'
}

ms_step_begin() { # id 文字（正在做）
    MS_STEP_ID="$1"
    MS_STEP_ACTIVE=1
    MS_STEP_COMMITTED=0
    MS_STEP_EXTRA=0
    if [ -t 1 ]; then
        printf '  '
        ms_sym dot
        printf ' %s' "$2"
    else
        printf '  '
        ms_sym dot
        printf ' %s\n' "$2"
        MS_STEP_COMMITTED=1
    fi
}

ms_step_commit() { # 進行中那行先換行（後面要接補充行或進度條）
    if [ "$MS_STEP_ACTIVE" = 1 ] && [ "$MS_STEP_COMMITTED" = 0 ] && [ -t 1 ]; then
        printf '\n'
        MS_STEP_COMMITTED=1
    fi
}

ms_step_end() { # ok|bad 文字
    local kind="$1" text="$2"
    if [ "$MS_STEP_ACTIVE" = 1 ] && [ "$MS_STEP_COMMITTED" = 0 ] && [ -t 1 ]; then
        printf '\r\033[K'
    fi
    printf '  '
    ms_sym "$kind"
    printf ' %s\n' "$text"
    MS_STEP_ACTIVE=0
    MS_STEP_COMMITTED=0
    case "$kind" in ok) ms_log_event "step:${MS_STEP_ID:-x}:ok" ;; *) ms_log_event "step:${MS_STEP_ID:-x}:fail" ;; esac
}

ms_step_begin_no_id() { # 修復流程用（不編號）
    ms_step_begin "fix" "$1"
}

ms_supp() { # 縮排 6 格的補充行
    ms_step_commit
    printf '      %s\n' "$1"
}

ms_line_ok() {
    printf '  '
    ms_sym ok
    printf ' %s\n' "$1"
}

ms_line_bad() {
    printf '  '
    ms_sym bad
    printf ' %s\n' "$1"
}

ms_line_dot() {
    printf '  '
    ms_sym dot
    printf ' %s\n' "$1"
}

ms_line_arrow() {
    printf '  '
    ms_sym arrow
    printf ' %s\n' "$1"
}

ms_box_top() {
    printf '\n  ────────────────────────────────────────────\n'
}

ms_box_bottom() {
    printf '  ────────────────────────────────────────────\n\n'
}

ms_box_title() { # green|red|plain 文字
    printf '  '
    case "$1" in
        green) ms_color bold; ms_color ok; printf '%s' "$2"; ms_color reset ;;
        red) ms_color bold; ms_color bad; printf '%s' "$2"; ms_color reset ;;
        *) ms_color bold; printf '%s' "$2"; ms_color reset ;;
    esac
    printf '\n'
}

ms_dialog_note() {
    ms_line_arrow '请看屏幕上弹出的小窗口'
}

ms_dialog_password_note() {
    ms_line_arrow '请看屏幕上弹出的小窗口，输入这台 Mac 的开机密码'
}

ms_admin_fail_line() {
    case "${MS_ADMIN_FAIL:-}" in
        wrong) printf '密码输了三次不对' ;;
        notadmin) printf '这个账号不是这台 Mac 的管理员' ;;
        *) printf '没有输入密码' ;;
    esac
}

# 把 AppleScript 寫進私有暫存檔再交給 osascript；不把內文放命令列參數。
ms_run_applescript() { # 腳本內容 [參數…]
    local content="$1"
    shift
    local dir="${MS_WORK:-${TMPDIR:-/tmp}}" f rc
    f=$(mktemp "$dir/.osa.XXXXXX") || return 1
    chmod 600 "$f" 2>/dev/null || true
    printf '%s\n' "$content" > "$f" || { rm -f "$f"; return 1; }
    osascript "$f" "$@" 2>/dev/null
    rc=$?
    rm -f "$f"
    return "$rc"
}

# 兩顆按鈕的系統對話框；輸出按下的按鈕文字，取消時輸出 __CANCEL__。
ms_dialog_two() { # 內文 預設鍵 取消鍵 左鍵 右鍵
    local script
    script='on run argv
  set p to item 1 of argv
  set d to item 2 of argv
  set c to item 3 of argv
  set b1 to item 4 of argv
  set b2 to item 5 of argv
  try
    set r to display dialog p with title "TWMac" buttons {b1, b2} default button d cancel button c
    return button returned of r
  on error number -128
    return "__CANCEL__"
  end try
end run'
    ms_run_applescript "$script" "$1" "$2" "$3" "$4" "$5"
}

# 隱藏輸入框的系統對話框；取消時輸出 __CANCEL__。
ms_dialog_input_hidden() { # 內文
    local script
    script='on run argv
  set p to item 1 of argv
  try
    set r to display dialog p with title "TWMac" default answer "" with hidden answer buttons {"取消", "好"} default button "好" cancel button "取消"
    if button returned of r is "取消" then return "__CANCEL__"
    return text returned of r
  on error number -128
    return "__CANCEL__"
  end try
end run'
    ms_run_applescript "$script" "$1"
}

ms_os_escape() { # 把字串轉成可安全放進 AppleScript 雙引號的形式
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# ===== 20-parse.sh =====
# ---------- 純計算：scutil、YAML、DNS 判讀、網址與代碼（test.sh 會測） ----------

ms_parse_primary_service_id() { # stdin: scutil show State:/Network/Global/IPv4
    tr -d '\r' | sed -n 's/^[[:space:]]*PrimaryService[[:space:]]*:[[:space:]]*//p' | head -n 1 | sed 's/[[:space:]]*$//'
}

ms_parse_service_name() { # stdin: scutil show Setup:/Network/Service/<id>
    tr -d '\r' | sed -n 's/^[[:space:]]*UserDefinedName[[:space:]]*:[[:space:]]*//p' | head -n 1 | sed 's/[[:space:]]*$//'
}

ms_parse_networksetup_dns() { # stdin: networksetup -getdnsservers
    local out
    out=$(tr -d '\r' | sed '/^[[:space:]]*$/d')
    case "$out" in
        "There aren't any DNS Servers set on "*.) printf 'empty\n' ;;
        '') printf 'empty\n' ;;
        *) printf '%s\n' "$out" | tr '\n' ' ' | sed 's/[[:space:]]*$//'; printf '\n' ;;
    esac
}

ms_scutil_dns_state() { # stdin: scutil --dns；輸出 ok / router / tailscale / other-vpn
    tr -d '\r' | awk '
    function eval_block(   i, ours) {
        for (i = 1; i <= nns; i++) if (ns[i] == "114.114.114.114") ours = 1
        for (i = 1; i <= nns; i++) {
            ip = ns[i]
            if (ip == "100.100.100.100") tail = 1
            else if (ours && (ip == "114.114.114.114" || ip == "223.5.5.5" || ip == "1.1.1.1")) { }
            else if (iface ~ /^utun[0-9]+$/) other = 1
            else router = 1
        }
        nns = 0
    }
    /^resolver #/ { eval_block(); iface = ""; next }
    /^[[:space:]]*nameserver\[[0-9]+\][[:space:]]*:/ {
        line = $0
        sub(/^[^:]*:[[:space:]]*/, "", line)
        sub(/[[:space:]]+$/, "", line)
        if (line != "") { nns++; ns[nns] = line }
        next
    }
    /^[[:space:]]*if_index[[:space:]]*:/ {
        if (match($0, /\([^)]*\)/)) iface = substr($0, RSTART + 1, RLENGTH - 2)
        next
    }
    END {
        eval_block()
        if (tail) print "tailscale"
        else if (other) print "other-vpn"
        else if (router) print "router"
        else print "ok"
    }'
}

ms_dscacheutil_has_fakeip() { # stdin: dscacheutil -q host；198.18.0.0/16 才算 1
    tr -d '\r' | awk '
    /^[[:space:]]*ip_address:[[:space:]]*198\.18\.[0-9]+\.[0-9]+[[:space:]]*$/ {
        match($0, /198\.18\.[0-9]+\.[0-9]+/)
        seg = substr($0, RSTART, RLENGTH)
        sub(/^198\.18\./, "", seg)
        split(seg, o, ".")
        if (o[1] + 0 <= 255 && o[2] + 0 <= 255) ok = 1
    }
    END { print (ok ? 1 : 0) }'
}

ms_vpn_name_from_ps() { # stdin: ps 輸出；認得的名字輸出第一個，認不得輸出空的
    tr -d '\r' | awk '
    BEGIN { name = "" }
    name == "" && /Tailscale|tailscaled|tailscale/ { name = "Tailscale" }
    name == "" && /OpenVPN|openvpn|Tunnelblick|tunnelblick/ { name = "OpenVPN" }
    name == "" && /WireGuard|wireguard-go|wireguard/ { name = "WireGuard" }
    name == "" && /Surge/ { name = "Surge" }
    name == "" && /ClashX|clashx/ { name = "ClashX" }
    name == "" && /Mihomo Party|mihomo-party/ { name = "Mihomo Party" }
    name == "" && /FlClash|flclash/ { name = "FlClash" }
    name == "" && /sing-box/ { name = "sing-box" }
    name == "" && /v2rayU|V2rayU|V2RayX|Xray|xray/ { name = "v2ray" }
    name == "" && /Shadowsocks|shadowsocks/ { name = "Shadowsocks" }
    name == "" && /ZeroTier|zerotier/ { name = "ZeroTier" }
    name == "" && /warp-svc|Cloudflare.*WARP/ { name = "Cloudflare WARP" }
    name == "" && /NordVPN|nordvpn/ { name = "NordVPN" }
    name == "" && /ExpressVPN|expressvpn/ { name = "ExpressVPN" }
    name == "" && /ProtonVPN|protonvpn/ { name = "ProtonVPN" }
    name == "" && /Lantern|lantern/ { name = "Lantern" }
    END { if (name != "") print name }'
}

ms_valid_sub_url() { # 只收自家訂閱網址：前綴加 20～128 碼英數、底線、連字號
    local u="$1" rest
    case "$u" in *$'\n'*|*$'\r'*) return 1 ;; esac
    case "$u" in "$MS_SUB_PREFIX"*) rest=${u#"$MS_SUB_PREFIX"} ;; *) return 1 ;; esac
    [ -n "$rest" ] || return 1
    case "$rest" in *[!A-Za-z0-9_-]*) return 1 ;; esac
    [ ${#rest} -ge 20 ] && [ ${#rest} -le 128 ]
}

ms_valid_code() {
    local c="$1"
    [ ${#c} -eq 32 ] || return 1
    case "$c" in *[!A-Z2-7]*) return 1 ;; esac
    return 0
}

ms_detect_existing_clash() {
    if [ -e "$MS_APP" ] || [ -e "$MS_USER_APP" ] || [ -d "$MS_CFG_DIR" ]; then return 0; fi
    return 1
}

ms_arch_from_machine() { # uname -m
    case "$1" in
        arm64) printf 'arm64\n' ;;
        x86_64|amd64) printf 'x64\n' ;;
        *) return 1 ;;
    esac
}

ms_select_dmg() { # arm64|x64 → 檔名、sha256、位元組（各一行）
    case "$1" in
        arm64) printf '%s\n%s\n%s\n' "$MS_DMG_ARM" "$MS_DMG_ARM_SHA" "$MS_DMG_ARM_SIZE" ;;
        x64) printf '%s\n%s\n%s\n' "$MS_DMG_X64" "$MS_DMG_X64_SHA" "$MS_DMG_X64_SIZE" ;;
        *) return 1 ;;
    esac
}

ms_arch_label() { # uname -m → 剪貼簿用的系統字樣
    case "$1" in
        arm64) printf 'Apple 芯片\n' ;;
        x86_64|amd64) printf 'Intel\n' ;;
        *) printf '%s\n' "$1" ;;
    esac
}

ms_parse_macos_version() { # stdin 或參數：版本字串，輸出主版本號
    local v="$1" major
    major=${v%%.*}
    case "$major" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s\n' "$major"
}

ms_yaml_top_get() { # 檔 鍵（只找最上層）
    [ -r "$1" ] || return 1
    tr -d '\r' < "$1" | awk -v k="$2" '
    BEGIN { sq = sprintf("%c", 39) }
    index($0, k ":") == 1 {
        line = $0
        sub(/^[^:]*:[[:space:]]*/, "", line)
        sub(/[[:space:]]*#.*$/, "", line)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
        if (length(line) >= 2) {
            c1 = substr(line, 1, 1); c2 = substr(line, length(line), 1)
            if (c1 == "\"" && c2 == "\"") line = substr(line, 2, length(line) - 2)
            else if (c1 == sq && c2 == sq) line = substr(line, 2, length(line) - 2)
        }
        print line
        exit
    }'
}

ms_yaml_tun_get() { # 檔 鍵（只找最上層 tun: 區塊裡）
    [ -r "$1" ] || return 1
    tr -d '\r' < "$1" | awk -v k="$2" '
    BEGIN { intun = 0; sq = sprintf("%c", 39) }
    intun == 0 && $0 ~ /^tun:[[:space:]]*(#.*)?$/ { intun = 1; next }
    intun == 1 && $0 !~ /^[[:space:]]/ && $0 !~ /^$/ && $0 !~ /^#/ { intun = 0 }
    intun == 1 {
        line = $0
        sub(/^[[:space:]]+/, "", line)
        if (index(line, k ":") == 1) {
            sub(/^[^:]*:[[:space:]]*/, "", line)
            sub(/[[:space:]]*#.*$/, "", line)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
            if (length(line) >= 2) {
                c1 = substr(line, 1, 1); c2 = substr(line, length(line), 1)
                if (c1 == "\"" && c2 == "\"") line = substr(line, 2, length(line) - 2)
                else if (c1 == sq && c2 == sq) line = substr(line, 2, length(line) - 2)
            }
            print line
            exit
        }
    }'
}

ms_yaml_set_top() { # 檔 鍵 值；保留其他行
    local f="$1" k="$2" v="$3" tmp
    mkdir -p "$(dirname "$f")" 2>/dev/null || return 1
    [ -f "$f" ] || : > "$f" || return 1
    tmp="$f.twmac.$$"
    tr -d '\r' < "$f" | awk -v k="$k" -v v="$v" '
        BEGIN { done = 0 }
        index($0, k ":") == 1 { print k ": " v; done = 1; next }
        { print }
        END { if (!done) print k ": " v }
    ' > "$tmp" || { rm -f "$tmp"; return 1; }
    cat "$tmp" > "$f" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

ms_yaml_set_tun() { # 檔 鍵 值；保留其他行
    local f="$1" k="$2" v="$3" tmp
    mkdir -p "$(dirname "$f")" 2>/dev/null || return 1
    [ -f "$f" ] || : > "$f" || return 1
    tmp="$f.twmac.$$"
    tr -d '\r' < "$f" > "$tmp.in.$$" || return 1
    if ! grep -q '^tun:[[:space:]]*$' "$tmp.in.$$"; then
        { cat "$tmp.in.$$"; printf 'tun:\n  %s: %s\n' "$k" "$v"; } > "$tmp"
        rm -f "$tmp.in.$$"
        cat "$tmp" > "$f" && rm -f "$tmp"
        return $?
    fi
    awk -v k="$k" -v v="$v" '
        function flush_missing() { if (!done) { print "  " k ": " v; done = 1 } }
        BEGIN { intun = 0; done = 0 }
        intun == 0 && $0 ~ /^tun:[[:space:]]*$/ { intun = 1; print; next }
        intun == 1 && $0 !~ /^[[:space:]]/ && $0 !~ /^$/ && $0 !~ /^#/ {
            flush_missing(); intun = 0; print; next
        }
        intun == 1 {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (!done && index(line, k ":") == 1) {
                match($0, /^[[:space:]]+/)
                indent = substr($0, 1, RLENGTH)
                if (indent == "") indent = "  "
                print indent k ": " v
                done = 1
            } else {
                print
            }
            next
        }
        { print }
        END { if (intun == 1) flush_missing() }
    ' "$tmp.in.$$" > "$tmp"
    local rc=$?
    rm -f "$tmp.in.$$"
    [ "$rc" -eq 0 ] || { rm -f "$tmp"; return 1; }
    cat "$tmp" > "$f" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

ms_switches_report() { # verge.yaml clash.yaml；五行 key=0/1
    local v="$1" c="$2" tun auto upd ipv6 strict
    tun=$(ms_yaml_top_get "$v" enable_tun_mode | tr 'A-Z' 'a-z')
    auto=$(ms_yaml_top_get "$v" enable_auto_launch | tr 'A-Z' 'a-z')
    upd=$(ms_yaml_top_get "$v" auto_check_update | tr 'A-Z' 'a-z')
    ipv6=$(ms_yaml_top_get "$c" ipv6 | tr 'A-Z' 'a-z')
    strict=$(ms_yaml_tun_get "$c" strict-route | tr 'A-Z' 'a-z')
    [ "$tun" = true ] && echo "tun=1" || echo "tun=0"
    [ "$auto" = true ] && echo "auto_launch=1" || echo "auto_launch=0"
    [ "$ipv6" = false ] && echo "ipv6_off=1" || echo "ipv6_off=0"
    [ "$strict" = true ] && echo "strict_route=1" || echo "strict_route=0"
    [ "$upd" = false ] && echo "auto_update_off=1" || echo "auto_update_off=0"
}

ms_switches_all_ok() {
    ms_switches_report "$1" "$2" | grep -q '=0' && return 1
    return 0
}

ms_dns_override_off() {
    local v
    v=$(ms_yaml_top_get "$MS_VERGE_YAML" enable_dns_settings | tr 'A-Z' 'a-z')
    [ "$v" = false ]
}

ms_effective_clash_file() {
    if [ -f "$MS_CLASH_RUNTIME" ]; then printf '%s\n' "$MS_CLASH_RUNTIME"
    else printf '%s\n' "$MS_CLASH_CONFIG"; fi
}

ms_is_clash_dns() { # 是不是 Clash 自己填的 DNS（新舊兩種都算）
    [ "$1" = "$MS_DNS_PLACEHOLDER" ] || [ "$1" = "$MS_DNS_PLACEHOLDER_26" ]
}

ms_clash_dns_for() { # 版本 → 這一版 Clash 會填的 DNS
    case "$1" in
        2.[0-5]|2.[0-5].*|1.*) printf '%s\n' "$MS_DNS_PLACEHOLDER" ;;
        *) printf '%s\n' "$MS_DNS_PLACEHOLDER_26" ;;
    esac
}

ms_guard_status_text() {
    local st=""
    [ -r "$MS_GUARD_STATUS" ] && st=$(sed -n 's/^state=//p' "$MS_GUARD_STATUS" 2>/dev/null | head -n 1)
    case "$st" in protected-*) printf '保护中\n' ;; *) printf '未保护\n' ;; esac
}

ms_fault_code() { # 前綴（M<步> 或 M<項>）→ M5-2140
    printf '%s-%s\n' "$1" "$(date '+%H%M')"
}

# ===== 30-config.sh =====
# ---------- 設定檔：Clash Verge Rev 預設值（v2.5.10、v2.6.0 都適用）與五個開關 ----------
# 五個開關對照 win-setup/src/ClashSettings.cs：
# 虛擬網卡開、開機自啟開、IPv6 關、嚴格路由開、自動檢查更新關；DNS 覆寫保持關。

ms_random_hex() {
    od -An -N"${1:-16}" -tx1 /dev/urandom 2>/dev/null | tr -d ' \n\r'
}

ms_write_verge_yaml() { # 目的檔
    local f="$1"
    mkdir -p "$(dirname "$f")" 2>/dev/null || return 1
    cat > "$f" <<'EOF'
# Clash Verge Config
app_log_max_size: 128
app_log_max_count: 8
clash_core: verge-mihomo
language: zh
theme_mode: system
env_type: bash
start_page: /
traffic_graph: true
enable_memory_usage: true
enable_group_icon: true
pause_render_traffic_stats_on_blur: true
tray_icon: monochrome
menu_icon: monochrome
notice_position: top-right
collapse_navbar: false
common_tray_icon: false
sysproxy_tray_icon: false
tun_tray_icon: false
enable_tun_mode: true
enable_auto_launch: true
enable_silent_start: false
enable_hover_jump_navigator: true
hover_jump_navigator_delay: 280
enable_system_proxy: false
proxy_auto_config: false
pac_file_content: |
  function FindProxyForURL(url, host) {
    return "PROXY 127.0.0.1:%mixed-port%; SOCKS5 127.0.0.1:%mixed-port%; DIRECT;";
  }
proxy_host: 127.0.0.1
verge_redir_port: 7895
verge_redir_enabled: false
verge_mixed_port: 7897
verge_socks_port: 7898
verge_socks_enabled: false
verge_port: 7899
verge_http_enabled: false
enable_proxy_guard: false
enable_bypass_check: true
use_default_bypass: true
proxy_guard_duration: 30
auto_close_connection: true
auto_check_update: false
enable_builtin_enhanced: true
auto_log_clean: 2
enable_auto_backup_schedule: false
auto_backup_interval_hours: 24
auto_backup_on_change: true
enable_tray_speed: false
tray_proxy_groups_display_mode: default
tray_inline_outbound_modes: false
enable_global_hotkey: true
enable_auto_light_weight_mode: false
auto_light_weight_minutes: 10
enable_dns_settings: false
enable_external_controller: false
EOF
}

ms_write_clash_config() { # 目的檔 secret
    local f="$1" secret="$2"
    mkdir -p "$(dirname "$f")" 2>/dev/null || return 1
    cat > "$f" <<EOF
# Generated by Clash Verge
redir-port: 7895
mixed-port: 7897
socks-port: 7898
port: 7899
log-level: info
allow-lan: false
ipv6: false
mode: rule
external-controller: 127.0.0.1:9097
tun:
  enable: false
  stack: mips
  auto-route: true
  strict-route: true
  auto-detect-interface: true
  dns-hijack:
  - any:53
external-controller-cors:
  allow-private-network: true
  allow-origins:
  - tauri://localhost
  - http://tauri.localhost
  - https://yacd.metacubex.one
  - https://metacubex.github.io
  - https://board.zash.run.place
unified-delay: true
secret: '$secret'
EOF
}

ms_write_launch_agent() {
    local f="${1:-$MS_LAUNCH_AGENT}"
    mkdir -p "$(dirname "$f")" 2>/dev/null || return 1
    cat > "$f" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
  <dict>
    <key>Label</key>
    <string>io.github.clash-verge-rev.clash-verge-rev</string>
    <key>AssociatedBundleIdentifiers</key>
    <array></array>
    <key>ProgramArguments</key>
    <array>
      <string>/Applications/Clash Verge.app/Contents/MacOS/clash-verge</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
  </dict>
</plist>
EOF
    chmod 644 "$f" 2>/dev/null || true
}

ms_backup_config() { # 備份目錄；成功時設定 MS_LAST_BACKUP
    local base="$1" dest stamp i=1 f
    MS_LAST_BACKUP=""
    [ -d "$MS_CFG_DIR" ] || return 1
    mkdir -p "$base" 2>/dev/null || return 1
    stamp=$(date '+%Y%m%d-%H%M%S')
    dest="$base/twmac-backup-$stamp"
    while [ -e "$dest" ]; do dest="$base/twmac-backup-$stamp-$i"; i=$((i + 1)); done
    mkdir -p "$dest" || return 1
    chmod 700 "$dest" 2>/dev/null || true
    for f in verge.yaml config.yaml clash-verge.yaml profiles.yaml; do
        [ -f "$MS_CFG_DIR/$f" ] && cp -p "$MS_CFG_DIR/$f" "$dest/$f" 2>/dev/null
    done
    [ -f "$MS_LAUNCH_AGENT" ] && cp -p "$MS_LAUNCH_AGENT" "$dest/launchagent.plist" 2>/dev/null
    MS_LAST_BACKUP="$dest"
    return 0
}

ms_fix_switches() { # 修好五個開關與 DNS 覆寫（呼叫端先備份）
    mkdir -p "$MS_CFG_DIR" 2>/dev/null || return 1
    if [ ! -f "$MS_VERGE_YAML" ]; then
        ms_write_verge_yaml "$MS_VERGE_YAML" || return 1
    else
        ms_yaml_set_top "$MS_VERGE_YAML" enable_tun_mode true || return 1
        ms_yaml_set_top "$MS_VERGE_YAML" enable_auto_launch true || return 1
        ms_yaml_set_top "$MS_VERGE_YAML" auto_check_update false || return 1
        ms_yaml_set_top "$MS_VERGE_YAML" enable_dns_settings false || return 1
    fi
    if [ ! -f "$MS_CLASH_CONFIG" ]; then
        ms_write_clash_config "$MS_CLASH_CONFIG" "$(ms_random_hex 16)" || return 1
    else
        ms_yaml_set_top "$MS_CLASH_CONFIG" ipv6 false || return 1
        ms_yaml_set_tun "$MS_CLASH_CONFIG" strict-route true || return 1
    fi
    return 0
}

# ===== 40-system.sh =====
# ---------- 系統指令與管理員權限 ----------

ms_sha256_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    else
        return 1
    fi
}

ms_sha256_text() { # 直接由記憶體內容計算，不寫檔再對檔案算
    if command -v shasum >/dev/null 2>&1; then
        printf '%s\n' "$1" | shasum -a 256 2>/dev/null | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        printf '%s\n' "$1" | sha256sum 2>/dev/null | awk '{print $1}'
    else
        return 1
    fi
}

ms_mkwork() {
    MS_WORK=$(mktemp -d "${TMPDIR:-/tmp}/twmac-mac-setup.XXXXXX") || return 1
    chmod 700 "$MS_WORK" 2>/dev/null || true
    umask 077
}

ms_macos_version() {
    sw_vers -productVersion 2>/dev/null | tr -d '\r\n'
}

ms_disk_available_kb() { # 路徑；df -k 的可用欄位
    df -k "$1" 2>/dev/null | awk 'NR == 2 { print $4 }'
}

ms_primary_service_id() {
    printf 'show State:/Network/Global/IPv4\nquit\n' | scutil 2>/dev/null | ms_parse_primary_service_id
}

ms_service_name_by_id() {
    printf 'show Setup:/Network/Service/%s\nquit\n' "$1" | scutil 2>/dev/null | ms_parse_service_name
}

ms_primary_service_name() { # 輸出主網路服務名稱（Wi-Fi、有線、中文名稱都靠 scutil）
    local id
    id=$(ms_primary_service_id)
    [ -n "$id" ] || return 1
    ms_service_name_by_id "$id"
}

ms_primary_dns_raw() {
    local svc
    svc=$(ms_primary_service_name) || return 1
    [ -n "$svc" ] || return 1
    networksetup -getdnsservers "$svc" 2>/dev/null | ms_parse_networksetup_dns
}

ms_scutil_dns_now() {
    scutil --dns 2>/dev/null | ms_scutil_dns_state
}

ms_vpn_name_now() {
    ps ax -o comm= 2>/dev/null | ms_vpn_name_from_ps
}

ms_clash_running() {
    pgrep -x clash-verge >/dev/null 2>&1
}

ms_clash_version() {
    local p="$MS_APP/Contents/Info.plist" v=""
    [ -r "$p" ] || p="$MS_USER_APP/Contents/Info.plist"
    if [ -r "$p" ] && [ -x /usr/libexec/PlistBuddy ]; then
        v=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$p" 2>/dev/null | tr -d '\r\n')
    fi
    if [ -n "$v" ]; then printf '%s\n' "$v"; else printf '%s\n' "$MS_CLASH_VERSION"; fi
}

ms_clash_tun_name() { # 找有 198.18/198.19 IPv4 的 utun
    ifconfig 2>/dev/null | awk '
        /^[a-z0-9]+: / { name = $1; sub(/:$/, "", name) }
        /^[ \t]+inet 198\.(18|19)\./ { if (name ~ /^utun[0-9]+$/) { print name; exit } }'
}

ms_has_clash_tun() {
    [ -n "$(ms_clash_tun_name)" ]
}

ms_where_country() {
    local cfg="$MS_WORK/where.cfg" out
    printf 'url = "%s"\n' "$MS_WHERE_URL" > "$cfg" || return 1
    chmod 600 "$cfg" 2>/dev/null || true
    out=$(curl --config "$cfg" --noproxy '*' --silent --show-error --max-time 10 --connect-timeout 5 2>/dev/null)
    local rc=$?
    rm -f "$cfg"
    [ "$rc" -eq 0 ] || return 1
    printf '%s' "$out" | tr -d '\r\n' | sed -n 's/.*"country":"\([A-Z][A-Z]\)".*/\1/p'
}

ms_where_is_tw() {
    [ "$(ms_where_country)" = "TW" ]
}

ms_host_lookup() { # 查一個網址，最多等 4 秒（DNS 壞掉時系統自己要等 30 秒才放棄）
    local f pid n=0
    f=$(mktemp 2>/dev/null) || { dscacheutil -q host -a name "$1" 2>/dev/null; return; }
    dscacheutil -q host -a name "$1" > "$f" 2>/dev/null &
    pid=$!
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 20 ]; do
        sleep 0.2
        n=$((n + 1))
    done
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    cat "$f" 2>/dev/null
    rm -f "$f"
}

ms_query_fakeip() { # 實際查隨機網址，拿到 198.18 網段才算 1（輸出 1／0）
    local host out i=0
    while [ "$i" -lt 3 ]; do
        host="twmac-$(ms_random_hex 6).example.com"
        out=$(ms_host_lookup "$host")
        if [ "$(printf '%s\n' "$out" | ms_dscacheutil_has_fakeip)" = 1 ]; then
            printf '1\n'
            return 0
        fi
        i=$((i + 1))
        [ "$i" -lt 3 ] && sleep 1
    done
    printf '0\n'
    return 0
}

ms_network_ok() { # 清理後確認能正常上網（不看 Clash 的虛擬網址）
    local i=0
    while [ "$i" -lt 8 ]; do
        if curl --noproxy '*' --silent --fail --max-time 6 --connect-timeout 4 \
            'https://www.apple.com/library/test/success.html' >/dev/null 2>&1; then
            return 0
        fi
        i=$((i + 1))
        sleep 1
    done
    return 1
}

# ---------- 管理員密碼：免密碼 sudo 直接用；否則系統對話框問一次 ----------

ms_user_is_admin() {
    id -G 2>/dev/null | tr ' ' '\n' | grep -qx '80' && return 0
    id -Gn 2>/dev/null | tr ' ' '\n' | grep -qx 'admin' && return 0
    return 1
}

ms_admin_ensure() { # install|repair
    local prompt
    MS_ADMIN_FAIL=""
    [ "$MS_ADMIN_READY" = 1 ] && return 0
    if sudo -n true >/dev/null 2>&1; then
        MS_ADMIN_MODE=sudo
        MS_ADMIN_READY=1
        ms_log_event "admin.sudo"
        return 0
    fi
    if ! ms_user_is_admin; then
        MS_ADMIN_FAIL=notadmin
        ms_log_event "admin.notadmin"
        return 1
    fi
    if [ "$1" = repair ]; then
        prompt='TWMac 需要这台 Mac 的开机密码，用来把 DNS 设置改回来。'
    else
        prompt='TWMac 一键安装需要这台 Mac 的开机密码，用来安装 Clash 和断网守护。'
    fi
    ms_dialog_password_note
    local ask="$MS_WORK/.askpass.sh"
    rm -f "$ask.cancel"
    printf '%s\n' "$prompt" > "$ask.prompt" || return 1
    chmod 600 "$ask.prompt" 2>/dev/null || true
    cat > "$ask" <<'ASKPASS'
#!/bin/bash
p="$(cat "$0.prompt" 2>/dev/null)"
cat > "$0.scpt" <<'ASCRIPT'
on run argv
  try
    set r to display dialog (item 1 of argv) with title "TWMac" default answer "" with hidden answer buttons {"取消", "好"} default button "好" cancel button "取消"
    if button returned of r is "取消" then return "__CANCEL__"
    return text returned of r
  on error number -128
    return "__CANCEL__"
  end try
end run
ASCRIPT
chmod 600 "$0.scpt" 2>/dev/null || true
r=$(osascript "$0.scpt" "$p" 2>/dev/null)
rm -f "$0.scpt"
if [ "$r" = "__CANCEL__" ]; then : > "$0.cancel"; exit 1; fi
[ -n "$r" ] || exit 1
printf '%s\n' "$r"
ASKPASS
    chmod 700 "$ask" 2>/dev/null || true
    if ! SUDO_ASKPASS="$ask" sudo -A -v < /dev/null >/dev/null 2>&1; then
        if [ -f "$ask.cancel" ]; then MS_ADMIN_FAIL=cancel; ms_log_event "admin.cancelled"
        else MS_ADMIN_FAIL=wrong; ms_log_event "admin.failed"; fi
        rm -f "$ask" "$ask.prompt" "$ask.scpt" "$ask.cancel"
        return 1
    fi
    rm -f "$ask" "$ask.prompt" "$ask.scpt" "$ask.cancel"
    MS_ADMIN_MODE=askpass
    MS_ADMIN_READY=1
    ms_log_event "admin.askpass"
    (
        while :; do
            sleep 45
            sudo -n -v < /dev/null >/dev/null 2>&1 || break
        done
    ) >/dev/null 2>&1 &
    MS_ADMIN_KEEPALIVE=$!
    return 0
}

ms_admin_stop() {
    if [ -n "$MS_ADMIN_KEEPALIVE" ]; then
        kill "$MS_ADMIN_KEEPALIVE" 2>/dev/null || true
        MS_ADMIN_KEEPALIVE=""
    fi
    sudo -k >/dev/null 2>&1 || true
}

# 把 root 要執行的腳本放進只有 root 能寫的資料夾、核對指紋後才執行。
ms_root_run() { # 名稱 腳本內容 [參數…]
    local name="$1" content="$2"
    shift 2
    [ "$MS_ADMIN_READY" = 1 ] || return 90
    local src="$MS_WORK/root-$name.sh" sha rc wrapper
    printf '%s\n' "$content" > "$src" || return 1
    chmod 700 "$src" 2>/dev/null || true
    sha=$(ms_sha256_text "$content")
    [ -n "$sha" ] || { rm -f "$src"; return 1; }
    wrapper='umask 022; set -u; src="$1"; want="$2"; dir="$3"; rid="$4"; shift 4; mkdir -p "$dir" && chown root:wheel "$dir" && chmod 755 "$dir" || exit 91; dest="$dir/step-$rid.sh"; /usr/bin/install -o root -g wheel -m 700 "$src" "$dest" || exit 92; got=$(/usr/bin/shasum -a 256 "$dest" | /usr/bin/awk "{print \$1}"); if [ "$got" != "$want" ]; then /bin/rm -f "$dest"; exit 93; fi; /bin/bash "$dest" "$@"; rc=$?; /bin/rm -f "$dest"; exit $rc'
    local rid="${MS_ROOT_RUN_ID:-}"
    if [ -z "$rid" ]; then
        rid=$(ms_random_hex 6)
        MS_ROOT_RUN_ID="$rid"
    fi
    if [ "$MS_ADMIN_MODE" = askpass ]; then
        sudo -n /bin/bash -c "$wrapper" _ "$src" "$sha" "$MS_ROOT_DIR" "$rid" "$@" < /dev/null >/dev/null 2>&1
        rc=$?
    else
        sudo -n /bin/bash -c "$wrapper" _ "$src" "$sha" "$MS_ROOT_DIR" "$rid" "$@" >/dev/null 2>&1
        rc=$?
    fi
    rm -f "$src"
    if [ "$rc" -eq 93 ]; then ms_log_event "root.fingerprint.fail"; else ms_log_event "root.$name.$rc"; fi
    return "$rc"
}

# ---------- Clash 開啟／關閉、設定檔路徑 ----------

ms_open_clash() {
    [ -e "$MS_APP" ] || return 1
    open -g "$MS_APP" >/dev/null 2>&1 || open "$MS_APP" >/dev/null 2>&1 || return 1
    MS_CLASH_STARTED_BY_US=1
    return 0
}

ms_quit_clash() {
    osascript -e 'tell application "Clash Verge" to quit' >/dev/null 2>&1 || true
    local i=0
    while ms_clash_running && [ "$i" -lt 16 ]; do
        sleep 0.5
        i=$((i + 1))
    done
    if ms_clash_running; then
        pkill -TERM -x clash-verge >/dev/null 2>&1 || true
        i=0
        while ms_clash_running && [ "$i" -lt 10 ]; do
            sleep 0.5
            i=$((i + 1))
        done
    fi
    ! ms_clash_running
}

ms_wait_clash_running() { # 最多秒數
    local i=0 max="${1:-20}"
    while [ "$i" -lt "$max" ]; do
        ms_clash_running && return 0
        sleep 1
        i=$((i + 1))
    done
    ms_clash_running
}

ms_wait_guard_protected() { # 最多秒數；狀態檔要看到 protected-*
    local i=0 max="${1:-15}" st=""
    while [ "$i" -lt "$max" ]; do
        if [ -r "$MS_GUARD_STATUS" ]; then
            st=$(sed -n 's/^state=//p' "$MS_GUARD_STATUS" 2>/dev/null | head -n 1)
            case "$st" in protected-*) return 0 ;; esac
        fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

ms_guard_precheck() {
    if [ -e "$MS_GUARD_SCRIPT" ] || [ -e "$MS_GUARD_STATUS" ]; then MS_GUARD_PREEXISTING=1; fi
}

# ===== 45-download.sh =====
# ---------- 換網址與下載（網址、代碼只放私有設定檔，不放命令列參數） ----------

ms_dmg_urls() { # 代碼 檔名；輸出香港（有設定時）、CF、GitHub 三種來源
    local code="$1" name="$2" hk="${MS_HK_BASE%/}"
    if [ -n "$hk" ]; then
        printf '%s/%s/%s\n' "$hk" "$code" "$name"
    fi
    printf '%s/get/%s/%s\n' "${MS_BASE%/}" "$code" "$name"
    printf '%s/%s\n' "${MS_GH_BASE%/}" "$name"
}

ms_claim_subscription() { # 代碼；成功輸出訂閱網址，失敗回 1
    local code="$1" cfg="$MS_WORK/claim.cfg" out url
    [ -n "$MS_WORK" ] && [ -d "$MS_WORK" ] || return 1
    {
        printf 'url = "%s"\n' "$MS_CLAIM_URL"
        printf 'header = "content-type: application/json"\n'
        printf 'data = "{\\"code\\":\\"%s\\"}"\n' "$code"
    } > "$cfg" || return 1
    chmod 600 "$cfg" 2>/dev/null || true
    out=$(curl --config "$cfg" --noproxy '*' --silent --show-error --max-time 20 --connect-timeout 6 2>/dev/null)
    local rc=$?
    rm -f "$cfg"
    [ "$rc" -eq 0 ] || return 1
    url=$(printf '%s' "$out" | tr -d '\r\n' | sed -n 's/.*"url":"\([^"]*\)".*/\1/p')
    [ -n "$url" ] || return 1
    printf '%s\n' "$url"
}

ms_progress_bar() { # 位元組 預期位元組
    local size="$1" exp="$2" pct10 filled bar i
    [ "$exp" -gt 0 ] || return 0
    pct10=$(( size * 1000 / exp ))
    [ "$pct10" -gt 1000 ] && pct10=1000
    [ "$pct10" -lt 0 ] && pct10=0
    filled=$(( pct10 * 30 / 1000 ))
    bar=""
    i=0
    while [ "$i" -lt 30 ]; do
        if [ "$i" -lt "$filled" ]; then bar="${bar}#"; else bar="${bar} "; fi
        i=$((i + 1))
    done
    printf '\r  %s %s.%s%%' "$bar" "$((pct10 / 10))" "$((pct10 % 10))"
}

ms_download_to_file() { # 設定檔 目的 預期大小；回傳 curl 結束碼（tty 時自畫進度條）
    local cfg="$1" out="$2" exp="$3" rc="" pid size
    if [ -t 1 ] && [ "$exp" -gt 0 ]; then
        curl --config "$cfg" --noproxy '*' --fail --location --silent --show-error \
            --continue-at - --connect-timeout 8 --max-time 1800 \
            --speed-limit 1024 --speed-time 30 --output "$out" >/dev/null 2>&1 &
        pid=$!
        MS_DL_PID=$pid
        MS_BAR_ON=0
        while kill -0 "$pid" 2>/dev/null; do
            size=$(wc -c < "$out" 2>/dev/null | tr -d ' ')
            [ -n "$size" ] || size=0
            if [ "$MS_BAR_ON" = 0 ]; then
                ms_step_commit
                MS_BAR_ON=1
            fi
            ms_progress_bar "$size" "$exp"
            sleep 0.3
        done
        wait "$pid" 2>/dev/null
        rc=$?
        MS_DL_PID=""
        if [ "$MS_BAR_ON" = 1 ]; then printf '\r\033[K'; MS_BAR_ON=0; fi
    else
        curl --config "$cfg" --noproxy '*' --fail --location --silent --show-error \
            --continue-at - --connect-timeout 8 --max-time 1800 \
            --speed-limit 1024 --speed-time 30 --output "$out" >/dev/null 2>&1
        rc=$?
    fi
    [ -n "$rc" ] || rc=1
    return "$rc"
}

ms_download_dmg() { # 代碼 架構；成功設定 MS_DMG_PATH，回 0；壞檔回 2、連不上回 1
    local code="$1" arch="$2" dmg sha size dir file
    dmg=$(ms_select_dmg "$arch" | sed -n '1p')
    sha=$(ms_select_dmg "$arch" | sed -n '2p')
    size=$(ms_select_dmg "$arch" | sed -n '3p')
    [ -n "$dmg" ] && [ -n "$sha" ] && [ -n "$size" ] || return 1
    dir="$MS_WORK/dmg"
    mkdir -p "$dir" || return 1
    chmod 700 "$dir" 2>/dev/null || true
    file="$dir/$dmg"
    local url idx=0 any_bad=0 have rc cfg="$MS_WORK/dmg.cfg"
    while IFS= read -r url; do
        [ -n "$url" ] || continue
        if [ "$idx" -gt 0 ]; then ms_supp '这条路下载不动，换一条再试……'; fi
        idx=$((idx + 1))
        have=0
        [ -f "$file" ] && have=$(wc -c < "$file" 2>/dev/null | tr -d ' ')
        [ -n "$have" ] || have=0
        if [ "$have" -gt "$size" ]; then rm -f "$file"; have=0; fi
        if [ "$have" -eq "$size" ]; then
            if [ "$(ms_sha256_file "$file")" = "$sha" ]; then
                MS_DMG_PATH="$file"
                return 0
            fi
            rm -f "$file"
            any_bad=1
            have=0
        fi
        if [ "$have" -gt 0 ]; then ms_supp '接着上次的进度继续下载……'; fi
        printf 'url = "%s"\n' "$url" > "$cfg" || return 1
        chmod 600 "$cfg" 2>/dev/null || true
        ms_download_to_file "$cfg" "$file" "$size"
        rc=$?
        rm -f "$cfg"
        have=0
        [ -f "$file" ] && have=$(wc -c < "$file" 2>/dev/null | tr -d ' ')
        [ -n "$have" ] || have=0
        if [ "$rc" -eq 33 ] || [ "$rc" -eq 36 ]; then rm -f "$file"; continue; fi
        if [ "$have" -eq "$size" ]; then
            if [ "$(ms_sha256_file "$file")" = "$sha" ]; then
                MS_DMG_PATH="$file"
                return 0
            fi
            rm -f "$file"
            any_bad=1
        elif [ "$rc" -eq 0 ] || [ "$have" -gt "$size" ]; then
            rm -f "$file"
            any_bad=1
        fi
    done <<EOF
$(ms_dmg_urls "$code" "$dmg")
EOF
    if [ "$any_bad" = 1 ]; then return 2; fi
    return 1
}

ms_download_guard() { # 下載到私有暫存並核對指紋；成功輸出檔案路徑
    local cfg="$MS_WORK/guard.cfg" out="$MS_WORK/$MS_GUARD_FILE"
    printf 'url = "%s"\n' "$MS_GUARD_URL" > "$cfg" || return 1
    chmod 600 "$cfg" 2>/dev/null || true
    curl --config "$cfg" --noproxy '*' --fail --location --silent --show-error \
        --connect-timeout 8 --max-time 60 --output "$out" >/dev/null 2>&1
    local rc=$?
    rm -f "$cfg"
    [ "$rc" -eq 0 ] || return 1
    [ "$(ms_sha256_file "$out")" = "$MS_GUARD_SHA" ] || { rm -f "$out"; return 1; }
    printf '%s\n' "$out"
}

# ===== 50-dns.sh =====
# ---------- DNS 檢查、修復、剪貼簿摘要、恢復 DNS ----------

ms_dns_collect() {
    local ef state other name ipv6 strict
    MS_CHK_CLASH=0; MS_CHK_TUN=0; MS_CHK_STRICT=0; MS_CHK_IPV6=0
    MS_CHK_PRIM=0; MS_CHK_OTHER=none; MS_CHK_OTHER_NAME=""; MS_CHK_QUERY=0
    ms_clash_running && MS_CHK_CLASH=1
    ms_has_clash_tun && MS_CHK_TUN=1
    ef=$(ms_effective_clash_file)
    strict=$(ms_yaml_tun_get "$ef" strict-route | tr 'A-Z' 'a-z')
    [ "$strict" = true ] && MS_CHK_STRICT=1
    ipv6=$(ms_yaml_top_get "$ef" ipv6 | tr 'A-Z' 'a-z')
    [ "$ipv6" = false ] && MS_CHK_IPV6=1
    ms_is_clash_dns "$(ms_primary_dns_raw)" && MS_CHK_PRIM=1
    state=$(ms_scutil_dns_now)
    case "$state" in
        tailscale) MS_CHK_OTHER=tailscale; MS_CHK_OTHER_NAME="Tailscale" ;;
        other-vpn)
            MS_CHK_OTHER=other-vpn
            name=$(ms_vpn_name_now)
            MS_CHK_OTHER_NAME="$name"
            ;;
        *) MS_CHK_OTHER=none ;;
    esac
    [ "$(ms_query_fakeip)" = 1 ] && MS_CHK_QUERY=1
    ms_log_event "dns.check"
}

ms_dns_all_ok() {
    [ "$MS_CHK_CLASH" = 1 ] && [ "$MS_CHK_TUN" = 1 ] && [ "$MS_CHK_STRICT" = 1 ] &&
        [ "$MS_CHK_IPV6" = 1 ] && [ "$MS_CHK_PRIM" = 1 ] && [ "$MS_CHK_OTHER" = none ] &&
        [ "$MS_CHK_QUERY" = 1 ]
}

ms_dns_bad_count() {
    local n=0
    [ "$MS_CHK_CLASH" = 1 ] || n=$((n + 1))
    [ "$MS_CHK_TUN" = 1 ] || n=$((n + 1))
    [ "$MS_CHK_STRICT" = 1 ] || n=$((n + 1))
    [ "$MS_CHK_IPV6" = 1 ] || n=$((n + 1))
    [ "$MS_CHK_PRIM" = 1 ] || n=$((n + 1))
    [ "$MS_CHK_OTHER" = none ] || n=$((n + 1))
    [ "$MS_CHK_QUERY" = 1 ] || n=$((n + 1))
    printf '%s\n' "$n"
}

ms_first_bad_item() {
    [ "$MS_CHK_CLASH" = 1 ] || { printf '1\n'; return 0; }
    [ "$MS_CHK_TUN" = 1 ] || { printf '2\n'; return 0; }
    [ "$MS_CHK_STRICT" = 1 ] || { printf '3\n'; return 0; }
    [ "$MS_CHK_IPV6" = 1 ] || { printf '4\n'; return 0; }
    [ "$MS_CHK_PRIM" = 1 ] || { printf '5\n'; return 0; }
    [ "$MS_CHK_OTHER" = none ] || { printf '6\n'; return 0; }
    printf '7\n'
}

ms_dns_print_lines() {
    [ "$MS_CHK_CLASH" = 1 ] && ms_line_ok 'Clash 正在运行' || ms_line_bad 'Clash 没有打开'
    [ "$MS_CHK_TUN" = 1 ] && ms_line_ok '虚拟网卡已打开' || ms_line_bad '虚拟网卡没有打开'
    [ "$MS_CHK_STRICT" = 1 ] && ms_line_ok '严格路由已打开' || ms_line_bad '严格路由没有打开'
    [ "$MS_CHK_IPV6" = 1 ] && ms_line_ok 'IPv6 已关闭' || ms_line_bad 'IPv6 还开着'
    [ "$MS_CHK_PRIM" = 1 ] && ms_line_ok '这台 Mac 的 DNS 设置正确' || ms_line_bad '这台 Mac 的 DNS 设置被改掉了'
    case "$MS_CHK_OTHER" in
        none) ms_line_ok '没有别的程序占用 DNS' ;;
        tailscale) ms_line_bad 'Tailscale 占用了 DNS' ;;
        other-vpn)
            if [ -n "$MS_CHK_OTHER_NAME" ]; then
                ms_line_bad "${MS_CHK_OTHER_NAME} 占用了 DNS"
            else
                ms_line_bad '有别的 VPN 程序占用了 DNS'
            fi
            ;;
        *) ms_line_bad '有别的 VPN 程序占用了 DNS' ;;
    esac
    [ "$MS_CHK_QUERY" = 1 ] && ms_line_ok '实测：DNS 查询走的是 Clash' || ms_line_bad '实测：DNS 查询没有走 Clash'
}

ms_add_fix() { # 固定字串
    if [ -n "$MS_FIXES_DONE" ]; then MS_FIXES_DONE="${MS_FIXES_DONE}、$1"; else MS_FIXES_DONE="$1"; fi
}

ms_onoff() { [ "$1" = 1 ] && printf '好\n' || printf '不好\n'; }

ms_clipboard_summary() { # 去識別化結果（放剪貼簿）；不含密碼、線路網址、IP
    local ver clash_state guard first hi
    ver=$(ms_macos_version)
    if [ -e "$MS_APP" ]; then clash_state="$(ms_clash_version)"; else clash_state='未安装'; fi
    if ms_clash_running; then clash_state="${clash_state}，正在运行"; else clash_state="${clash_state}，没有运行"; fi
    guard=$(ms_guard_status_text)
    printf 'TWMac DNS 检查结果\n'
    printf '时间：%s\n' "$(date '+%Y-%m-%d %H:%M')"
    printf '系统：macOS %s，%s\n' "$ver" "$(ms_arch_label "$(uname -m)")"
    printf 'Clash：%s\n' "$clash_state"
    printf '守护：%s\n' "$guard"
    printf '1 Clash 运行：%s\n' "$(ms_onoff "$MS_CHK_CLASH")"
    printf '2 虚拟网卡：%s\n' "$(ms_onoff "$MS_CHK_TUN")"
    printf '3 严格路由：%s\n' "$(ms_onoff "$MS_CHK_STRICT")"
    printf '4 IPv6 关闭：%s\n' "$(ms_onoff "$MS_CHK_IPV6")"
    printf '5 DNS 设置：%s\n' "$(ms_onoff "$MS_CHK_PRIM")"
    case "$MS_CHK_OTHER" in
        none) printf '6 占用 DNS 的程序：没有\n' ;;
        tailscale) printf '6 占用 DNS 的程序：Tailscale\n' ;;
        other-vpn) printf '6 占用 DNS 的程序：其他 VPN\n' ;;
        *) printf '6 占用 DNS 的程序：不清楚\n' ;;
    esac
    printf '7 实测查询：%s\n' "$(ms_onoff "$MS_CHK_QUERY")"
    printf '已经做的修复：%s\n' "${MS_FIXES_DONE:-没有}"
    first=$(ms_first_bad_item)
    printf '故障代号：%s\n' "$(ms_fault_code "M$first")"
}

ms_clipboard_copy() { # stdin 文字
    if command -v pbcopy >/dev/null 2>&1; then
        pbcopy >/dev/null 2>&1
        return $?
    fi
    return 1
}

ms_open_check_page() {
    open "$MS_CHECK_URL" >/dev/null 2>&1
}

# ---------- 管理員執行的修復小腳本（內容固定，核對指紋後執行） ----------

ms_root_script_set_dns() {
    cat <<'EOF'
#!/bin/bash
set -u
umask 022
SVC="$1"; DNS="$2"
# DNS 可能是用空格隔開的好幾個，刻意不加引號。
/usr/sbin/networksetup -setdnsservers "$SVC" $DNS || exit 31
OUT=$(/usr/sbin/networksetup -getdnsservers "$SVC" 2>&1) || exit 32
[ "$(printf '%s' "$OUT" | /usr/bin/tr '\n' ' ')" = "$DNS" ] || exit 33
/usr/bin/dscacheutil -flushcache >/dev/null 2>&1 || true
/usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1 || true
exit 0
EOF
}

ms_root_script_restore_dns() {
    cat <<'EOF'
#!/bin/bash
set -u
umask 022
SVC="$1"; G="$2"
/usr/sbin/networksetup -setdnsservers "$SVC" Empty || exit 41
OUT=$(/usr/sbin/networksetup -getdnsservers "$SVC" 2>&1) || exit 42
case "$OUT" in
    "There aren't any DNS Servers set on "*) ;;
    *) exit 43 ;;
esac
/usr/bin/dscacheutil -flushcache >/dev/null 2>&1 || true
/usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1 || true
# 不再使用 Clash 時，若守護還開著保護會讓網路斷掉；只停保護，不卸載守護。
if [ -f "$G" ]; then /bin/bash "$G" restore >/dev/null 2>&1 || true; fi
exit 0
EOF
}

# ---------- 修復動作（修復流程與安裝自動修共用） ----------

ms_fix_tailscale() { # 是否允許詢問（always）
    [ "$MS_CHK_OTHER" = tailscale ] || [ "$(ms_scutil_dns_now)" = tailscale ] || return 0
    ms_dialog_note
    local ans
    ans=$(ms_dialog_two 'Tailscale 正在接管这台 Mac 的 DNS，所以会泄露。要不要让它不再接管 DNS？Tailscale 不会退出登录，也不会被删除。' '先不要' '先不要' '先不要' '好，帮我改')
    if [ "$ans" != '好，帮我改' ]; then
        ms_line_dot '你选了先不改 Tailscale，这一项跳过'
        ms_log_event 'fix.tailscale.skip'
        return 1
    fi
    ms_step_begin fix '正在让 Tailscale 不再接管 DNS……'
    local ts="" rc=1
    for ts in "$MS_TAILSCALE_CLI" "$(command -v tailscale 2>/dev/null)" /usr/local/bin/tailscale /opt/homebrew/bin/tailscale; do
        [ -n "$ts" ] && [ -x "$ts" ] && break
        ts=""
    done
    # 以目前使用者身分執行，不走 sudo。
    if [ -n "$ts" ] && "$ts" set --accept-dns=false >/dev/null 2>&1; then
        rc=0
    fi
    sleep 1
    if [ "$rc" -eq 0 ] && [ "$(ms_scutil_dns_now)" != tailscale ]; then
        ms_step_end ok 'Tailscale 不再接管 DNS（没有退出登录）'
        ms_add_fix 'Tailscale 不再接管 DNS'
        return 0
    fi
    ms_step_end bad '没办法自动处理 Tailscale'
    ms_line_arrow '请打开 Tailscale，关掉里面的“使用 Tailscale DNS”，再重新粘贴一次'
    return 1
}

ms_fix_primary_dns() {
    ms_is_clash_dns "$(ms_primary_dns_raw)" && return 0
    local svc script rc want
    want=$(ms_clash_dns_for "$(ms_clash_version)")
    svc=$(ms_primary_service_name)
    [ -n "$svc" ] || { ms_line_bad 'DNS 设置改不回来'; return 1; }
    ms_admin_ensure repair || { ms_line_bad "$(ms_admin_fail_line)，DNS 设置改不回来"; return 1; }
    ms_step_begin fix '正在把 DNS 设置改回来……'
    script=$(ms_root_script_set_dns)
    ms_root_run set-dns "$script" "$svc" "$want"
    rc=$?
    if [ "$rc" -eq 0 ] && [ "$(ms_primary_dns_raw)" = "$want" ]; then
        ms_step_end ok 'DNS 设置改回来了'
        ms_add_fix 'DNS 设置改回来了'
        return 0
    fi
    ms_step_end bad 'DNS 设置改不回来'
    return 1
}

ms_report_other_vpn() {
    local st name
    st=$(ms_scutil_dns_now)
    [ "$st" = other-vpn ] || return 0
    name=$(ms_vpn_name_now)
    [ -n "$name" ] || name='别的 VPN 程序'
    MS_ACTIONABLE_NAME="$name"
    ms_line_arrow "请先关掉${name}，再把同一行指令重新粘贴一次"
    return 1
}

# ===== 55-install.sh =====
# ---------- 安裝用的管理員小腳本、事前檢查、收尾 ----------

ms_root_script_install_clash_a() {
    cat <<'EOF'
#!/bin/bash
set -u
umask 022
DMG="$1"; DEST="$2"; GID="$3"; WANT="$4"; ROOTDIR="$5"; SVC_PLIST="$6"
if [ -e "$DEST" ]; then exit 11; fi
/bin/mkdir -p "$ROOTDIR" || exit 12
/bin/chmod 755 "$ROOTDIR" || exit 12
WORK="$ROOTDIR/install-$$"
/bin/mkdir -p "$WORK" || exit 12
/bin/chmod 700 "$WORK" || exit 12
COPY="$WORK/dmg.dmg"
MNT="$WORK/mnt"
/bin/mkdir -p "$MNT" || exit 12
cleanup() {
    /usr/bin/hdiutil detach "$MNT" >/dev/null 2>&1 || /usr/bin/hdiutil detach -force "$MNT" >/dev/null 2>&1 || true
    /bin/rm -rf "$WORK"
}
trap cleanup EXIT
/usr/bin/install -o root -g wheel -m 600 "$DMG" "$COPY" || exit 17
GOT=$(/usr/bin/shasum -a 256 "$COPY" | /usr/bin/awk '{print $1}')
if [ "$GOT" != "$WANT" ]; then exit 17; fi
/usr/bin/hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$COPY" >/dev/null 2>&1 || exit 18
SRC="$MNT/$(/usr/bin/basename "$DEST")"
[ -d "$SRC" ] || exit 18
/usr/bin/codesign --verify --deep --strict "$SRC" >/dev/null 2>&1 || exit 13
SIG=$(/usr/bin/codesign -dv --verbose=4 "$SRC" 2>&1)
case "$SIG" in *"Authority=Developer ID Application"*) ;; *) exit 13 ;; esac
EOF
}

ms_root_script_install_clash_b() {
    cat <<'EOF'
TMPD="$(/usr/bin/dirname "$DEST")/.ClashVerge.twmac.$$"
/bin/rm -rf "$TMPD"
/usr/bin/ditto "$SRC" "$TMPD" || { /bin/rm -rf "$TMPD"; exit 12; }
/usr/sbin/chown -R root:wheel "$TMPD" || { /bin/rm -rf "$TMPD"; exit 12; }
/bin/mv "$TMPD" "$DEST" || { /bin/rm -rf "$TMPD"; exit 12; }
/usr/bin/hdiutil detach "$MNT" >/dev/null 2>&1 || /usr/bin/hdiutil detach -force "$MNT" >/dev/null 2>&1 || true
/bin/rm -f "$COPY" || true
if ! /usr/bin/codesign --verify --deep --strict "$DEST" >/dev/null 2>&1; then
    /bin/rm -rf "$DEST"; exit 13
fi
SIG=$(/usr/bin/codesign -dv --verbose=4 "$DEST" 2>&1)
case "$SIG" in *"Authority=Developer ID Application"*) ;; *) /bin/rm -rf "$DEST"; exit 13 ;; esac
/usr/sbin/spctl --assess --type execute "$DEST" >/dev/null 2>&1 || true
/usr/bin/xattr -dr com.apple.quarantine "$DEST" >/dev/null 2>&1 || true
RES="$DEST/Contents/Resources/resources"
INSTALLER="$RES/clash-verge-service-install"
if [ ! -x "$INSTALLER" ]; then
    INSTALLER=$(/usr/bin/find "$DEST/Contents" -name clash-verge-service-install -type f 2>/dev/null | /usr/bin/head -n 1)
fi
if [ -z "$INSTALLER" ] || [ ! -x "$INSTALLER" ]; then /bin/rm -rf "$DEST"; exit 14; fi
CORE1="$DEST/Contents/MacOS/verge-mihomo"
CORE2="$DEST/Contents/MacOS/verge-mihomo-alpha"
if [ ! -f "$CORE1" ]; then /bin/rm -rf "$DEST"; exit 14; fi
SHA1=$(/usr/bin/shasum -a 256 "$CORE1" | /usr/bin/awk '{print $1}')
if [ -f "$CORE2" ]; then
    SHA2=$(/usr/bin/shasum -a 256 "$CORE2" | /usr/bin/awk '{print $1}')
    CLASH_VERGE_SERVICE_GID="$GID" "$INSTALLER" --install-service \
        --install-core "$CORE1" --sha256 "$SHA1" \
        --install-core "$CORE2" --sha256 "$SHA2" >/dev/null 2>&1
else
    CLASH_VERGE_SERVICE_GID="$GID" "$INSTALLER" --install-service \
        --install-core "$CORE1" --sha256 "$SHA1" >/dev/null 2>&1
fi
RC=$?
if [ "$RC" -ne 0 ]; then
    UN=$(/usr/bin/find "$DEST/Contents" -name clash-verge-service-uninstall -type f 2>/dev/null | /usr/bin/head -n 1)
    [ -n "$UN" ] && [ -x "$UN" ] && "$UN" >/dev/null 2>&1 || true
    /bin/rm -rf "$DEST"
    exit 15
fi
if [ ! -f "$SVC_PLIST" ]; then /bin/rm -rf "$DEST"; exit 16; fi
exit 0
EOF
}

ms_root_script_install_clash() {
    ms_root_script_install_clash_a
    ms_root_script_install_clash_b
}

ms_root_script_cleanup_clash() {
    cat <<'EOF'
#!/bin/bash
set -u
umask 022
APP="$1"; SVC_ID="$2"; SVC_PLIST="$3"; SVC_STATE="$4"; HELPER_DIR="$5"
UN=$(/usr/bin/find "$APP/Contents" -name clash-verge-service-uninstall -type f 2>/dev/null | /usr/bin/head -n 1)
if [ -n "$UN" ] && [ -x "$UN" ]; then "$UN" >/dev/null 2>&1 || true; fi
/bin/launchctl bootout "system/$SVC_ID" >/dev/null 2>&1 || true
/bin/rm -f "$SVC_PLIST"
/bin/rm -rf "$HELPER_DIR/$SVC_ID.bundle"
/bin/rm -rf "$SVC_STATE"
/bin/rm -rf "$APP"
/usr/bin/pkill -x clash-verge >/dev/null 2>&1 || true
exit 0
EOF
}

ms_root_script_guard_install() {
    cat <<'EOF'
#!/bin/bash
set -u
umask 022
SRC="$1"; WANT="$2"; DIR="$3"
DST="$DIR/guard-$$.bash"
/usr/bin/install -o root -g wheel -m 700 "$SRC" "$DST" || exit 61
GOT=$(/usr/bin/shasum -a 256 "$DST" | /usr/bin/awk '{print $1}')
if [ "$GOT" != "$WANT" ]; then /bin/rm -f "$DST"; exit 62; fi
if ! /bin/bash "$DST" install >/dev/null 2>&1; then /bin/rm -f "$DST"; exit 63; fi
if ! /bin/bash "$DST" enable >/dev/null 2>&1; then /bin/rm -f "$DST"; exit 64; fi
/bin/rm -f "$DST"
exit 0
EOF
}

ms_root_script_guard_remove() {
    cat <<'EOF'
#!/bin/bash
set -u
umask 022
G="$1"
if [ -f "$G" ]; then
    /bin/bash "$G" restore >/dev/null 2>&1 || true
    /bin/bash "$G" uninstall >/dev/null 2>&1 || true
fi
exit 0
EOF
}

ms_precheck_system() { # 設定 MS_FAIL_KIND；0 可安裝
    local ver major avail arch
    MS_FAIL_KIND=""
    ver=$(ms_macos_version)
    major=$(ms_parse_macos_version "$ver" 2>/dev/null)
    if [ -z "$major" ] || [ "$major" -lt "$MS_MIN_MACOS" ]; then
        MS_FAIL_KIND=old; MS_MACOS_VER="$ver"; return 1
    fi
    avail=$(ms_disk_available_kb /Applications)
    case "$avail" in ''|*[!0-9]*) avail=0 ;; esac
    if [ "$avail" -lt "$MS_MIN_DISK_KB" ]; then MS_FAIL_KIND=disk; return 1; fi
    arch=$(ms_arch_from_machine "$(uname -m 2>/dev/null)")
    if [ -z "$arch" ]; then MS_FAIL_KIND=arch; return 1; fi
    MS_ARCH="$arch"
    return 0
}

ms_rollback_install() { # 關掉我們開的 Clash、移除這次裝的半成品、確認網路
    local net_ok=0 svc g=""
    MS_KEEP_CLASH=0
    if ms_clash_running; then ms_quit_clash || true; fi
    svc=$(ms_primary_service_name 2>/dev/null)
    if [ "$MS_GUARD_TOUCHED" = 1 ] && [ "$MS_GUARD_PREEXISTING" = 0 ]; then g="$MS_GUARD_SCRIPT"; fi
    if [ -n "$svc" ] && ms_is_clash_dns "$(ms_primary_dns_raw)" && [ "$MS_ADMIN_READY" = 1 ]; then
        ms_root_run restore-dns "$(ms_root_script_restore_dns)" "$svc" "$g" || true
    fi
    if [ "$MS_CLASH_INSTALLED_BY_US" = 1 ] && [ "$MS_ADMIN_READY" = 1 ]; then
        ms_root_run cleanup-clash "$(ms_root_script_cleanup_clash)" "$MS_APP" "$MS_CLASH_SERVICE_ID" "$MS_CLASH_SERVICE_PLIST" "$MS_CLASH_SERVICE_STATE" "$MS_CLASH_HELPER_DIR" || true
    fi
    if [ "$MS_GUARD_TOUCHED" = 1 ] && [ "$MS_GUARD_PREEXISTING" = 0 ] && [ "$MS_ADMIN_READY" = 1 ]; then
        ms_root_run guard-remove "$(ms_root_script_guard_remove)" "$MS_GUARD_SCRIPT" || true
    fi
    if [ "$MS_CFG_CREATED_BY_US" = 1 ]; then rm -rf "$MS_CFG_DIR" 2>/dev/null || true; fi
    if [ "$MS_LAUNCHAGENT_CREATED_BY_US" = 1 ]; then rm -f "$MS_LAUNCH_AGENT" 2>/dev/null || true; fi
    MS_CLASH_INSTALLED_BY_US=0
    MS_CLASH_STARTED_BY_US=0
    MS_GUARD_TOUCHED=0
    MS_CFG_CREATED_BY_US=0
    MS_LAUNCHAGENT_CREATED_BY_US=0
    sleep 1
    if ms_network_ok; then net_ok=1; fi
    MS_NET_OK=$net_ok
    return 0
}

ms_print_cleanup_block() {
    ms_line_dot '正在把刚才打开的东西关掉……'
    ms_rollback_install
    if [ "${MS_NET_OK:-0}" = 1 ]; then ms_line_ok '已经关掉，确认过可以正常上网'
    else ms_line_bad '还不能上网，请先重启这台 Mac'; fi
}

# ===== 60-install-flow.sh =====
# ---------- 安裝流程 ----------

ms_urlencode() {
    local s="$1" out="" i=0 c
    while [ "$i" -lt ${#s} ]; do
        c=${s:$i:1}
        case "$c" in
            [A-Za-z0-9._~-]) out="$out$c" ;;
            *) out="$out$(printf '%%%02X' "'$c")" ;;
        esac
        i=$((i + 1))
    done
    printf '%s' "$out"
}

ms_import_subscription() { # 訂閱網址只放私有 AppleScript 檔（600），不放命令列參數
    local enc
    enc=$(ms_urlencode "$1")
    ms_run_applescript "open location \"clash://install-config?name=TWMac&url=$enc\"" >/dev/null 2>&1
}

ms_profile_present() {
    [ -r "$MS_PROFILES_YAML" ] || return 1
    grep -qE "^[[:space:]]*type:[[:space:]]*[\"']?remote[\"']?[[:space:]]*$" "$MS_PROFILES_YAML" 2>/dev/null
}

ms_install_existing_clash() {
    ms_step_commit
    MS_STEP_ACTIVE=0
    ms_box_top
    ms_box_title plain '这台 Mac 已经装过 Clash'
    printf '\n'
    printf '  为了不动到你原来的设置，这次不重新安装。\n'
    printf '  可以改成帮你检查 DNS 有没有泄露。\n'
    ms_line_arrow '请看屏幕上弹出的小窗口'
    ms_box_bottom
    local ans
    ans=$(ms_dialog_two '这台 Mac 已经装过 Clash。要不要帮你检查 DNS 有没有泄露？不会动你原来的设置。' '帮我检查' '先不用' '先不用' '帮我检查')
    if [ "$ans" = '帮我检查' ]; then
        ms_log_event 'install.has_clash.repair'
        MS_FLOW=repair
        ms_flow_repair
        return $?
    fi
    ms_log_event 'install.has_clash.skip'
    printf '  好的，什么都没有改。\n'
    printf '  想用新的线路，请照客服给你的教学，把线路加进 Clash。\n'
    printf '  这个窗口可以关掉了。\n\n'
    return 0
}

ms_install_claim_url() { # 代碼；成功設定 MS_SUB_URL
    local code="$1" url ans
    MS_SUB_URL=""
    if [ -n "$code" ] && ms_valid_code "$code"; then
        url=$(ms_claim_subscription "$code")
        if [ -n "$url" ] && ms_valid_sub_url "$url"; then
            MS_SUB_URL="$url"
            ms_log_event 'claim.ok'
            return 0
        fi
    fi
    ms_log_event 'claim.fail'
    while :; do
        ms_step_commit
        ms_dialog_note
        ans=$(ms_dialog_input_hidden '线路没有领到。请把客服发给你的订阅网址粘贴在下面。')
        [ "$ans" = "__CANCEL__" ] && return 1
        if ms_valid_sub_url "$ans"; then MS_SUB_URL="$ans"; ms_log_event 'claim.manual.ok'; return 0; fi
        ms_dialog_note
        ans=$(ms_dialog_two '这不是 TWMac 的订阅网址。请回到客服发给你的消息，重新复制一次。' '取消' '取消' '取消' '重新粘贴')
        [ "$ans" = '重新粘贴' ] || return 1
    done
}

ms_install_download_step() { # 代碼 架構；設定 MS_STEP3_FAIL
    local rc
    MS_STEP3_FAIL=""
    ms_download_dmg "$1" "$2"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        if [ "$rc" -eq 2 ]; then MS_STEP3_FAIL=bad; else MS_STEP3_FAIL=network; fi
        return 1
    fi
    return 0
}

ms_install_fail_precheck() {
    case "$MS_FAIL_KIND" in
        old)
            ms_step_end bad '1/7 这台 Mac 的系统太旧'
            ms_install_fail_box 1 "Clash 需要 macOS ${MS_MIN_MACOS} 以上，这台是 ${MS_MACOS_VER:-未知}。" '请先更新系统，或者联系客服' "$(ms_fault_code M1)"
            ;;
        disk)
            ms_step_end bad '1/7 磁盘空间不够'
            ms_install_fail_box 1 '需要大约 1 GB 的空间。' '清出一些空间后，重新粘贴一次' "$(ms_fault_code M1)"
            ;;
        *)
            ms_step_end bad '1/7 这台 Mac 的处理器不支持'
            ms_install_fail_box 1 '这台 Mac 的处理器不是 Apple 芯片或 Intel。' '请联系客服' "$(ms_fault_code M1)"
            ;;
    esac
}

ms_install_step4() {
    if ! ms_admin_ensure install; then
        case "${MS_ADMIN_FAIL:-}" in
            wrong) MS_FAIL_KIND=wrongpass; ms_step_end bad '4/7 密码不对' ;;
            notadmin) MS_FAIL_KIND=notadmin; ms_step_end bad '4/7 这个账号不是管理员' ;;
            *) MS_FAIL_KIND=cancel; ms_step_end bad '4/7 没有输入密码' ;;
        esac
        return 1
    fi
    local script rc had_agent=0 sha pre=0
    [ -e "$MS_LAUNCH_AGENT" ] && had_agent=1
    if [ -e "$MS_APP" ] || [ -e "$MS_USER_APP" ]; then pre=1; fi
    [ "$pre" = 0 ] && MS_CLASH_INSTALLED_BY_US=1
    sha=$(ms_select_dmg "$MS_ARCH" | sed -n '2p')
    script=$(ms_root_script_install_clash)
    ms_root_run install-clash "$script" "$MS_DMG_PATH" "$MS_APP" "$(id -g)" "$sha" "$MS_ROOT_DIR" "$MS_CLASH_SERVICE_PLIST"
    rc=$?
    if [ "$rc" -eq 11 ]; then
        MS_CLASH_INSTALLED_BY_US=0
        ms_step_end bad '4/7 这台 Mac 已经装了 Clash'
        MS_FAIL_KIND=exists
        return 1
    fi
    if [ "$rc" -ne 0 ]; then
        if [ "$pre" = 0 ]; then
            ms_root_run cleanup-clash "$(ms_root_script_cleanup_clash)" "$MS_APP" "$MS_CLASH_SERVICE_ID" "$MS_CLASH_SERVICE_PLIST" "$MS_CLASH_SERVICE_STATE" "$MS_CLASH_HELPER_DIR" >/dev/null 2>&1 || true
        fi
        MS_CLASH_INSTALLED_BY_US=0
        ms_step_end bad '4/7 Clash 没有装上'
        MS_FAIL_KIND=install
        return 1
    fi
    if [ ! -d "$MS_CFG_DIR" ]; then
        mkdir -p "$MS_CFG_DIR" 2>/dev/null && MS_CFG_CREATED_BY_US=1
    fi
    [ "$had_agent" = 0 ] && MS_LAUNCHAGENT_CREATED_BY_US=1
    if ! ms_write_verge_yaml "$MS_VERGE_YAML" ||
        ! ms_write_clash_config "$MS_CLASH_CONFIG" "$(ms_random_hex 16)" ||
        ! ms_write_launch_agent; then
        ms_step_end bad '4/7 Clash 没有装上'
        MS_FAIL_KIND=install
        ms_rollback_install
        return 1
    fi
    ms_step_end ok '4/7 Clash 装好了'
    return 0
}

ms_install_step5() {
    local start imported=0 retry=0 elapsed
    start=$(date +%s)
    if ! ms_open_clash; then return 1; fi
    while :; do
        elapsed=$(( $(date +%s) - start ))
        # 要等虛擬網卡出現（Clash 完全啟動）才匯入；太早匯入，Clash 會說「正在檢查設定」而不套用。
        if [ "$imported" = 0 ] && ms_clash_running && { ms_has_clash_tun || [ "$elapsed" -ge 35 ]; }; then
            sleep 2
            ms_import_subscription "$MS_SUB_URL" || true
            imported=1
        fi
        if [ "$imported" = 1 ] && ms_has_clash_tun && ms_where_is_tw; then
            return 0
        fi
        if [ "$imported" = 1 ] && [ "$elapsed" -ge 55 ] && [ "$retry" = 0 ]; then
            # 線路已經在 Clash 裡但沒套用：重開一次就會套用；不重複匯入。
            if ms_profile_present; then ms_quit_clash || true; ms_open_clash || true
            else ms_import_subscription "$MS_SUB_URL" || true; fi
            retry=1
        fi
        [ "$elapsed" -ge 90 ] && return 1
        sleep 2
    done
}

ms_install_auto_fix_dns() {
    if [ "$(ms_scutil_dns_now)" = tailscale ]; then
        MS_CHK_OTHER=tailscale
        ms_fix_tailscale || true
    fi
    if ! ms_is_clash_dns "$(ms_primary_dns_raw)"; then
        ms_fix_primary_dns || true
    fi
    if [ "$(ms_scutil_dns_now)" = other-vpn ]; then
        ms_report_other_vpn || true
    fi
    sleep 1
}

ms_install_fail_box() { # 步數 第一句 arrow碼 [是否附代號]
    local step="$1" first="$2" arrow="$3" code="$4"
    ms_box_top
    ms_box_title red '这次没装好'
    printf '\n'
    printf '  停在第 %s 步：%s\n' "$step" "$first"
    ms_line_arrow "$arrow"
    if [ -n "$code" ]; then
        printf '  还是不行，请把这个代号发给客服：%s\n' "$code"
    fi
    ms_box_bottom
}

ms_install_step6() {
    ms_dns_collect
    if ms_dns_all_ok; then
        ms_step_end ok '6/7 DNS 没有泄露'
        return 0
    fi
    ms_supp 'DNS 有一项不对，正在自动修好……'
    ms_install_auto_fix_dns
    ms_dns_collect
    if ms_dns_all_ok; then
        ms_step_end ok '6/7 DNS 没有泄露'
        return 0
    fi
    ms_step_end bad '6/7 DNS 还在泄露'
    return 1
}

ms_install_step7() {
    local guard_path rc
    guard_path=$(ms_download_guard) || { ms_step_end bad '7/7 断网守护没有打开'; return 1; }
    [ "$MS_GUARD_PREEXISTING" = 0 ] && MS_GUARD_TOUCHED=1
    ms_root_run guard-install "$(ms_root_script_guard_install)" "$guard_path" "$MS_GUARD_SHA" "$MS_ROOT_DIR"
    rc=$?
    rm -f "$guard_path" 2>/dev/null || true
    if [ "$rc" -ne 0 ] || ! ms_wait_guard_protected 15; then
        ms_step_end bad '7/7 断网守护没有打开'
        return 1
    fi
    local i=0 ok=0
    while [ "$i" -lt 4 ]; do
        if ms_where_is_tw && ms_dns_collect && ms_dns_all_ok; then ok=1; break; fi
        sleep 1
        i=$((i + 1))
    done
    if [ "$ok" != 1 ]; then
        ms_step_end bad '7/7 断网守护没有打开'
        return 1
    fi
    MS_GUARD_ACTIVE=1
    ms_step_end ok '7/7 断网守护已经打开'
    ms_supp '断网守护打开后再查一遍……都正常'
    return 0
}

ms_print_install_success() { # 檢測頁是否打開 1/0
    ms_box_top
    ms_box_title green '装好了'
    printf '\n'
    ms_line_ok '已经连上台湾'
    ms_line_ok 'DNS 没有泄露'
    ms_line_ok '断网守护保护中'
    printf '\n'
    if [ "$1" = 1 ]; then printf '  检测页已经帮你打开，可以再看一眼。\n'
    else printf '  检测页没能自动打开，不影响使用。\n'; fi
    printf '  这个窗口可以关掉了。\n'
    ms_box_bottom
}

ms_install_cleanup_and_fail5() {
    printf '\n'
    ms_print_cleanup_block
    ms_install_fail_box 5 '没有连上台湾。' '把网页上那一行重新复制、粘贴一次' "$(ms_fault_code M5)"
}

ms_install_cleanup_and_fail6() {
    local summary copied=0 arrow
    ms_dns_print_lines
    summary=$(ms_clipboard_summary)
    if printf '%s' "$summary" | ms_clipboard_copy; then copied=1; fi
    printf '\n'
    ms_print_cleanup_block
    if [ "$copied" = 1 ]; then arrow='检查结果已经复制好，请粘贴发给客服'; else arrow='请把下面的检查结果截图发给客服'; fi
    ms_box_top
    ms_box_title red '这次没装好'
    printf '\n'
    printf '  停在第 6 步：DNS 自动修了一次，还是不对。\n'
    printf '  断网守护没有打开。\n'
    ms_line_arrow "$arrow"
    printf '  还是不行，请把这个代号发给客服：%s\n' "$(ms_fault_code M6)"
    ms_box_bottom
    [ "$copied" = 1 ] || printf '%s\n\n' "$summary"
}

ms_install_fail7() {
    local arrow='请先不要登录账号，把代号发给客服'
    if [ "$MS_GUARD_TOUCHED" = 1 ] && [ "$MS_GUARD_PREEXISTING" = 0 ]; then
        ms_root_run guard-remove "$(ms_root_script_guard_remove)" "$MS_GUARD_SCRIPT" >/dev/null 2>&1 || true
    fi
    ms_box_top
    ms_box_title red '只差最后一步'
    printf '\n'
    printf '  停在第 7 步：Clash 已经装好并连上台湾，\n'
    printf '  但断网守护没有打开。\n'
    ms_line_arrow "$arrow"
    printf '  请把这个代号发给客服：%s\n' "$(ms_fault_code M7)"
    ms_box_bottom
}

ms_install_fail_step4() {
    case "$MS_FAIL_KIND" in
        cancel)
            ms_install_fail_box 4 '你点了“取消”，什么都没有装。' '想继续的话，重新粘贴一次' "$(ms_fault_code M4)" ;;
        wrongpass)
            ms_install_fail_box 4 '密码输了三次不对，什么都没有装。' '确认开机密码后，重新粘贴一次' "$(ms_fault_code M4)" ;;
        notadmin)
            ms_install_fail_box 4 '这个账号不是这台 Mac 的管理员，没法安装。' '请用管理员账号登录这台 Mac，再粘贴一次，或联系客服' "$(ms_fault_code M4)" ;;
        exists)
            ms_install_fail_box 4 '这台 Mac 已经装了 Clash，这次没有再装。' '请照客服的教学操作，或重新粘贴一次' "$(ms_fault_code M4)" ;;
        *)
            ms_install_fail_box 4 'Clash 没有装上。' '重新粘贴一次；还是不行请联系客服' "$(ms_fault_code M4)" ;;
    esac
}

ms_flow_install() { # 代碼
    local code="$1" rc opened=0
    ms_log_init
    ms_log_event 'install.start'
    ms_guard_precheck
    ms_print_install_intro

    ms_step_begin 1 '1/7 正在检查这台 Mac……'
    if ms_detect_existing_clash; then
        ms_install_existing_clash
        return $?
    fi
    if ! ms_precheck_system; then
        ms_install_fail_precheck
        return 1
    fi
    ms_step_end ok '1/7 这台 Mac 可以安装'

    ms_step_begin 2 '2/7 正在领取你的线路……'
    if ! ms_install_claim_url "$code"; then
        ms_step_end bad '2/7 线路没有领到'
        ms_install_fail_box 2 '这一行指令可能过期了，或者复制时少了几个字。' '回到网页重新复制；还是不行请联系客服' "$(ms_fault_code M2)"
        return 1
    fi
    ms_step_end ok '2/7 线路领到了'

    ms_step_begin 3 '3/7 正在下载 Clash……'
    if ! ms_install_download_step "$code" "$MS_ARCH"; then
        if [ "$MS_STEP3_FAIL" = bad ]; then
            ms_step_end bad '3/7 下载的文件不完整'
            ms_install_fail_box 3 '为了安全，没有安装这个文件。' '重新粘贴一次，会重新下载' "$(ms_fault_code M3)"
        else
            ms_step_end bad '3/7 下载不了'
            ms_install_fail_box 3 '三条下载路线都连不上，可能是这台 Mac 现在没有网络。' '确认能上网后，重新粘贴一次' "$(ms_fault_code M3)"
        fi
        return 1
    fi
    ms_step_end ok '3/7 Clash 下载好了'

    ms_step_begin 4 '4/7 正在安装 Clash……'
    if ! ms_install_step4; then
        ms_install_fail_step4
        return 1
    fi

    ms_step_begin 5 '5/7 正在连接台湾，最多等一分半……'
    if ! ms_install_step5; then
        ms_step_end bad '5/7 等了一分半，还没连上台湾'
        ms_install_cleanup_and_fail5
        return 1
    fi
    ms_step_end ok '5/7 已经连上台湾'

    ms_step_begin 6 '6/7 正在检查 DNS……'
    if ! ms_install_step6; then
        ms_install_cleanup_and_fail6
        return 1
    fi

    ms_step_begin 7 '7/7 正在打开断网守护……'
    if ! ms_install_step7; then
        MS_KEEP_CLASH=1
        ms_install_fail7
        return 1
    fi
    ms_open_check_page && opened=1 || opened=0
    ms_print_install_success "$opened"
    MS_SUCCESS=1
    ms_log_event 'install.ok'
    return 0
}

# ===== 70-repair.sh =====
# ---------- 檢查並修復 DNS 流程、恢復 DNS ----------

ms_switches_need_fix() {
    if ! ms_switches_all_ok "$MS_VERGE_YAML" "$MS_CLASH_CONFIG"; then return 0; fi
    if ! ms_switches_all_ok "$MS_VERGE_YAML" "$(ms_effective_clash_file)"; then return 0; fi
    return 1
}

ms_repair_switches_restart() {
    ms_step_begin fix '正在重新打开 Clash……'
    if ! ms_open_clash || ! ms_wait_clash_running 20; then
        ms_step_end bad 'Clash 重新打开失败'
        return 1
    fi
    local i=0
    while [ "$i" -lt 20 ]; do
        ms_has_clash_tun && break
        sleep 1
        i=$((i + 1))
    done
    ms_step_end ok 'Clash 重新打开了'
    ms_add_fix '重新打开了 Clash'
    return 0
}

ms_fix_switches_flow() {
    ms_switches_need_fix || return 0
    local ans
    ms_dialog_note
    ans=$(ms_dialog_two 'Clash 有几项设置不对，所以会泄露。要不要帮你改好？改之前会先备份原来的设置，改完 Clash 会重新打开一次，中间会断网几秒。' '先不要' '先不要' '先不要' '好，帮我改')
    if [ "$ans" != '好，帮我改' ]; then
        ms_line_dot '你选了先不改 Clash 设置，这一项跳过'
        ms_log_event 'fix.switches.skip'
        return 0
    fi
    ms_step_begin fix '正在备份并改好 Clash 设置……'
    if ! ms_quit_clash; then
        ms_step_end bad 'Clash 设置改不了'
        return 1
    fi
    if ! ms_backup_config "$MS_CFG_DIR" || ! ms_fix_switches; then
        ms_step_end bad 'Clash 设置改不了'
        ms_repair_switches_restart || true # 已經退出 Clash，要打開回來，免得守護擋網
        return 1
    fi
    if [ ! -f "$MS_LAUNCH_AGENT" ]; then ms_write_launch_agent || true; fi
    ms_step_end ok 'Clash 设置改好了（原来的已备份）'
    ms_add_fix 'Clash 设置改好了'
    ms_repair_switches_restart || true
    return 0
}

ms_repair_open_clash() {
    ms_clash_running && return 0
    ms_step_begin fix '正在打开 Clash……'
    if ms_open_clash && ms_wait_clash_running 20; then
        sleep 2
        ms_step_end ok 'Clash 打开了'
        ms_add_fix '打开了 Clash'
        return 0
    fi
    ms_step_end bad 'Clash 打不开'
    return 1
}

ms_repair_actions() {
    ms_repair_open_clash || true
    ms_fix_switches_flow || true
    if ms_clash_running && ! ms_is_clash_dns "$(ms_primary_dns_raw)"; then
        ms_fix_primary_dns || true
    fi
    if [ "$(ms_scutil_dns_now)" = tailscale ]; then
        ms_fix_tailscale || true
    fi
    ms_report_other_vpn || true
}

ms_print_repair_ok_already() {
    ms_box_top
    ms_box_title green 'DNS 没有泄露'
    printf '\n'
    printf '  七项都正常，不用修。\n'
    printf '  检测页已经帮你打开，可以再看一眼。\n'
    printf '  这个窗口可以关掉了。\n'
    ms_box_bottom
}

ms_print_repair_ok_fixed() {
    ms_box_top
    ms_box_title green '修好了，DNS 没有泄露'
    printf '\n'
    printf '  检测页已经帮你打开，可以再看一眼。\n'
    printf '  要是检测页还显示泄露，请把浏览器设置里的\n'
    printf '  “安全 DNS”关掉，再刷新检测页。\n'
    printf '  这个窗口可以关掉了。\n'
    ms_box_bottom
}

ms_print_repair_fail() {
    local summary copied=0 st name actionable=0
    st=$(ms_scutil_dns_now)
    if [ "$st" = other-vpn ]; then
        actionable=1
        name=$(ms_vpn_name_now)
        [ -n "$name" ] || name='别的 VPN 程序'
    fi
    summary=$(ms_clipboard_summary)
    if printf '%s' "$summary" | ms_clipboard_copy; then copied=1; fi
    ms_box_top
    if [ "$actionable" = 1 ]; then ms_box_title plain '还差一步'
    else ms_box_title red '还没修好，请找客服'; fi
    printf '\n'
    if [ "$actionable" = 1 ]; then
        ms_line_arrow "请先关掉${name}，再把同一行指令重新粘贴一次"
    fi
    if [ "$copied" = 1 ]; then
        printf '  检查结果已经复制好了。\n'
        ms_line_arrow '打开和客服的对话，直接粘贴（⌘V）发给我们'
        printf '  里面没有你的密码、线路地址和 IP。\n'
    else
        printf '  请把下面这几行截图发给客服。\n'
    fi
    ms_box_bottom
    [ "$copied" = 1 ] || printf '%s\n\n' "$summary"
}

ms_flow_repair() {
    local bad
    ms_log_init
    ms_log_event 'repair.start'
    ms_print_check_intro
    ms_dns_collect
    ms_dns_print_lines
    if ms_dns_all_ok; then
        ms_open_check_page || true
        ms_print_repair_ok_already
        ms_log_event 'repair.already_ok'
        return 0
    fi
    bad=$(ms_dns_bad_count)
    printf '\n  有 %s 项不对，现在帮你修。\n\n' "$bad"
    ms_repair_actions
    printf '  '
    ms_sym dot
    printf ' 修完了，再查一遍……\n\n'
    sleep 1
    ms_dns_collect
    ms_dns_print_lines
    if ms_dns_all_ok; then
        ms_open_check_page || true
        ms_print_repair_ok_fixed
        ms_log_event 'repair.ok'
        return 0
    fi
    ms_print_repair_fail
    ms_log_event 'repair.fail'
    return 1
}

ms_flow_restore_dns() {
    local ans svc rc opened=0
    ms_log_init
    ms_log_event 'restore.start'
    ms_print_restore_intro
    if ms_clash_running; then
        ms_dialog_note
        ans=$(ms_dialog_two 'Clash 还开着。恢复 DNS 以后 Clash 会泄露 DNS，要先帮你退出 Clash 吗？' '取消' '取消' '取消' '退出 Clash 并恢复')
        if [ "$ans" != '退出 Clash 并恢复' ]; then
            printf '  好的，什么都没有改。\n\n'
            return 0
        fi
        ms_step_begin restore '正在把 DNS 改回自动获取……'
        ms_quit_clash || true
    else
        ms_step_begin restore '正在把 DNS 改回自动获取……'
    fi
    if ! ms_admin_ensure repair; then
        ms_step_end bad "$(ms_admin_fail_line)"
        return 1
    fi
    svc=$(ms_primary_service_name)
    if [ -z "$svc" ]; then
        ms_step_end bad 'DNS 没有改回来'
        return 1
    fi
    ms_root_run restore-dns "$(ms_root_script_restore_dns)" "$svc" "$MS_GUARD_SCRIPT"
    rc=$?
    if [ "$rc" -ne 0 ] || [ "$(ms_primary_dns_raw)" != empty ]; then
        ms_step_end bad 'DNS 没有改回来'
        printf '\n  DNS 没有改回来，请重新粘贴一次，或联系客服。\n\n'
        return 1
    fi
    ms_step_end ok 'DNS 已经改回自动获取'
    ms_box_top
    ms_box_title green '恢复好了'
    printf '\n'
    printf '  这台 Mac 现在用的是你网络原本的 DNS。\n'
    printf '  以后要再用 Clash，把检查那一行重新粘贴一次就行。\n'
    ms_box_bottom
    ms_log_event 'restore.ok'
    return 0
}

# ===== 80-main.sh =====
# ---------- 進入點與中斷收尾 ----------

ms_cleanup_work() {
    if [ -n "${MS_DL_PID:-}" ]; then
        kill "$MS_DL_PID" 2>/dev/null || true
        MS_DL_PID=""
    fi
    ms_admin_stop 2>/dev/null || true
    if [ -n "${MS_WORK:-}" ] && [ -d "$MS_WORK" ]; then rm -rf "$MS_WORK" 2>/dev/null || true; fi
    unset MS_SUB_URL MS_CODE 2>/dev/null || true
}

ms_handle_interrupt() {
    local ok=1
    if [ "${MS_FLOW:-}" = install ]; then
        if [ "$MS_CLASH_INSTALLED_BY_US" = 1 ] || [ "$MS_CLASH_STARTED_BY_US" = 1 ] || [ "$MS_GUARD_TOUCHED" = 1 ]; then
            printf '\n'
            ms_print_cleanup_block
            [ "${MS_NET_OK:-0}" = 1 ] || ok=0
        fi
        if [ "$ok" = 1 ]; then
            printf '\n  已经停下来了，什么都没有留下。\n'
        else
            printf '\n  已经停下来了，但有些东西没关掉。\n'
        fi
        printf '  想重新装，把网页上那一行重新粘贴一次。\n\n'
    else
        printf '\n  已经停下来了。\n\n'
    fi
    ms_log_event 'interrupted'
}

ms_on_exit() {
    local rc=$?
    trap - EXIT INT TERM HUP
    if [ "${MS_INTERRUPTED:-0}" = 1 ]; then
        ms_handle_interrupt
    fi
    ms_cleanup_work
    return "$rc"
}

ms_main() {
    ms_mkwork || { printf '\n  启动失败：无法建立临时文件夹。请重新粘贴一次。\n\n'; return 1; }
    if [ "${1:-}" = "restore-dns" ]; then
        MS_FLOW=restore
        ms_flow_restore_dns
        return $?
    fi
    if [ "$#" -ge 1 ] && [ -n "$1" ]; then
        MS_FLOW=install
        ms_flow_install "$1"
        return $?
    fi
    MS_FLOW=repair
    ms_flow_repair
}

if [ "${MAC_SETUP_TEST:-}" != 1 ]; then
    trap 'MS_INTERRUPTED=1; exit 130' INT TERM HUP
    trap 'ms_on_exit; exit $?' EXIT
    ms_main "$@"
fi

