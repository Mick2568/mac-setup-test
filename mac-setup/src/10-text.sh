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
    set r to display dialog p with title "TWMac" default answer "" with hidden answer buttons {"取消", "好"} default button "取消" cancel button "取消"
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
