# Windows DNS 檢查與修復：GitHub 測試機實測

這份資料夾只給 GitHub Actions 的 `windows-latest` 測試機使用。`live-test.ps1` 會下載並無聲安裝官方 Clash Verge Rev（2.5.10 或 2.6.0）、照 `ElevatedWorker.cs` 的方法安裝背景服務、寫入測試設定與本機測試訂閱、安裝真正的斷網守護，最後清理並還原。不要在一般電腦或 Mick 的電腦執行，也不要在本機執行 `LiveDns.exe`。

## 要複製到公開測試倉庫的檔案

以下路徑都照原倉庫的相對路徑原樣複製；公開測試倉庫不需要其他檔案：

- `.github/workflows/win-dns-live.yml`
- `win-setup/live/LiveDns.cs`
- `win-setup/live/live-test.ps1`
- `win-setup/live/README.md`
- `win-setup/src/` 底下這 33 個 `.cs`（不含 `Program.cs`，也不含 `ui/`）：
  - `AssemblyInfo.cs`、`Channel.cs`、`ClashCleanup.cs`、`ClashConnector.cs`、`ClashDetect.cs`、`ClashProfiles.cs`、`ClashSettings.cs`
  - `DnsAssemblyInfo.cs`、`DnsFlow.cs`、`DnsProbe.cs`、`DnsSummary.cs`、`DnsTypes.cs`
  - `ElevatedHost.cs`、`ElevatedSession.cs`、`ElevatedWorker.cs`、`Hardening.cs`、`Inputs.cs`、`Interfaces.cs`、`LaunchSafety.cs`、`Layout.cs`、`MachineBase.cs`
  - `OsSupport.cs`、`PayloadStore.cs`、`Pins.cs`、`PipeLink.cs`、`ProcessRunner.cs`、`RealAdminSystem.cs`、`RealSystem.cs`、`RealSystemDns.cs`
  - `SetupFlow.cs`、`SetupLog.cs`、`SetupTypes.cs`、`YamlEdit.cs`
- `win-setup/live/TWMac-DNS.exe`（`build.ps1 -Dns` 編出來的檔，只放測試倉庫；沒有就跳過視窗測試）
- `win-setup/app.manifest`
- `net-guard/src/Json.cs`
- `worker/downloads/TWMac-NetGuard.exe`

`live-test.ps1` 的 `-SourceDir` 可以指定另一個原始碼資料夾（預設是倉庫裡的 `win-setup/src`），其他參數 `-JsonFile`、`-GuardExe` 也可覆寫；一般直接執行即可：

```powershell
# 推到 test/win-dns-live 或在 Actions 頁手動觸發；版本由 LIVE_CLASH_VERSION 給（2.5.10／2.6.0）。
powershell -ExecutionPolicy Bypass -File win-setup\live\live-test.ps1
```

流程一開始檢查 `GITHUB_ACTIONS=true`，不符合就立刻結束、什麼都不做。它需要系統管理員權限（GitHub 的 windows-latest 預設符合），需要網路與 `curl.exe`，並假定測試機已有 WebView2 與 VC++ 執行元件。

## 會做的事（全在測試機）

1. 下載 `Clash.Verge_2.5.10_x64-setup.exe` 或 `Clash.Verge_2.6.0_x64-setup.exe` 並核對寫死的 SHA-256（2.6.0 同 `Pins.cs`，2.5.10 取自官方 GitHub v2.5.10 發布 asset digest），用 `/S /D=` 無聲安裝，再用安裝目錄的 `resources\clash-verge-service-install.exe` 安裝並啟動 `clash_verge_service`。
2. 用 `ClashSettings.cs` 的內容寫 `verge.yaml`、`config.yaml`，並在 `profiles/` 寫一份本機測試設定：`mode: rule`、`MATCH,DIRECT`、開 DNS 與 fake-ip（`198.18.0.1/16`），上游是公開 DNS `1.1.1.1`、`8.8.8.8`。沒有使用任何真實客人的訂閱或資料。
3. 用內建 `csc.exe` 把 `LiveDns.cs`、`win-setup/src/*.cs`（不含 `Program.cs`）和 `net-guard/src/Json.cs` 編成暫存的 `LiveDns.exe`，再依序跑：
   - 正常狀態七項全過；
   - 關掉嚴格路由：先證明獨立旁路查詢真的有回答，再要求 `check` 第 5 項不好，修復後兩邊都沒有回答；
   - 關掉虛擬網卡；
   - 開 IPv6（先跑 `repair no` 確認不改設定，再跑 `repair yes`）；
   - 關掉 Clash；
   - 新增全部網域（`.`）的名稱解析規則指向本機測試 DNS 應答器，確認第 7 項不好且第 6 項說得出被占用；
   - 用 Clash Verge 的合併設定想把 `strict-route` 關掉，修復後仍必須七項全過（實測 Clash 以 `config.yaml` 為準）；
   - 安裝並開啟原版 `TWMac-NetGuard.exe` 守護，檢查與修復都要正常，最後解除安裝。
4. 每個情境前後都印出七項結果並判斷，除 `LiveDns` 外另用 `Resolve-DnsName` 查隨機網址是否拿到 `198.18`，以及用綁定實體網卡來源位址的原始 UDP 53 查詢自己的 DNS（只看有沒有任何回應）。修復前後也比對 `verge.yaml`、`config.yaml`，除四項設定外逐行相同。
5. 任何逾時都會中止子程序；整份腳本有總時間上限，`finally` 會移除測試用名稱解析規則、關閉測試用 DNS 應答器、解除安裝守護、停掉 Clash 核心與服務，並還原四個設定。

## 清單檔案檢查結果（沒有客人資料、金鑰、主機帳號）

檢查方式：把上面清單的文字檔（33 個 `win-setup/src` 檔、`LiveDns.cs`、`live-test.ps1`、`Json.cs`、workflow）用正規表達式掃過私鑰標頭（`BEGIN ... PRIVATE KEY`）、`api_key`／`apikey`、`password`／`passwd`、`token=...`、`secret=...`、`ssh-rsa`／`ssh-ed25519`、電子郵件，以及所有 `http(s)://` 網址；`TWMac-NetGuard.exe` 是既有公開下載原檔，SHA-256 與 `Pins.cs` 的 `GuardSha256` 相同（`e51b7362519354311192614950bb02153d6abd36fe82fd31b6a82cd2ef8088b8`）。

- 沒有找到私鑰、API key／密碼／權杖、電子郵件或任何帳號密碼。
- 找到的網址只有官方下載與公開服務網址：Clash Verge GitHub 發布、微軟 VC++ 下載、`my.twmac.cc`、`tauri.localhost`、`127.0.0.1`，以及 `ClashSettings.cs` 預設設定裡既有的公開規則／介面網址。
- `Pins.cs` 有公開的服務主機名稱（`sub.stonebridgecargo.com`、`my.twmac.cc`）與公開指紋，不是帳號或金鑰。
- 測試用訂閱、隨機網址（`example.com` 底下）、公開 DNS、`127.0.0.1` 與 `203.0.113.7` 都是本機或保留測試位址，沒有真實客人資料；`TWMac-DNS.exe` 實體檔目前沒有放進來，測試也不需要它。
