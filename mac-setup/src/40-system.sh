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
