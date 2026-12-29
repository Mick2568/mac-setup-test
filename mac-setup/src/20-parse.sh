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
