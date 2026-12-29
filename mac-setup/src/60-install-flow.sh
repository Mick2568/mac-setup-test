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
