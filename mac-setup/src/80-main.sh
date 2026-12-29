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
