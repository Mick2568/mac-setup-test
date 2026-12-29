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
    if ! ms_backup_config "$MS_CFG_DIR"; then
        ms_step_end bad 'Clash 设置改不了'
        return 1
    fi
    if ! ms_fix_switches; then
        ms_step_end bad 'Clash 设置改不了'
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
    if ms_clash_running && [ "$(ms_primary_dns_raw)" != "$MS_DNS_PLACEHOLDER" ]; then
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
