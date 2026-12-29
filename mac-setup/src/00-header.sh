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
MS_GH_BASE="https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v2.5.10"
MS_SUB_PREFIX="https://sub.stonebridgecargo.com/s/"

# Clash Verge Rev v2.5.10（brief 釘死）
MS_CLASH_VERSION="2.5.10"
MS_DMG_ARM="Clash.Verge_2.5.10_aarch64.dmg"
MS_DMG_ARM_SHA="40d4a7da4543d75f573a5cfcc31543b0b4bf7e02caa122a9ca50654859585839"
MS_DMG_ARM_SIZE=80769307
MS_DMG_X64="Clash.Verge_2.5.10_x64.dmg"
MS_DMG_X64_SHA="b1d6938680f3e411b5961e56591faaa92c95e9676f54ebfdfa98b7eab374023e"
MS_DMG_X64_SIZE=86532364

# 守護檔案指紋（worker/downloads/twmac-netguard-mac.bash）
MS_GUARD_FILE="twmac-netguard-mac.bash"
MS_GUARD_SHA="a8133c44d40248096a809cc7acd9b1cf3b9409f802de7ed2db94b785a65f46cb"
MS_GUARD_DIR="/Library/Application Support/TWMAC NetGuard"
MS_GUARD_SCRIPT="$MS_GUARD_DIR/netguard-mac.sh"
MS_GUARD_STATUS="$MS_GUARD_DIR/app/status"
MS_GUARD_LABEL="com.twmac.netguard"

# Clash Verge Rev v2.5.10 Mac 背景服務（clash-verge-service-ipc v2.7.7）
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
