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
