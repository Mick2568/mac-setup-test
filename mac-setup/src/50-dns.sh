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
