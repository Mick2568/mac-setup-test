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
    if [ -n "$svc" ] && [ "$(ms_primary_dns_raw)" = "$MS_DNS_PLACEHOLDER" ] && [ "$MS_ADMIN_READY" = 1 ]; then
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
