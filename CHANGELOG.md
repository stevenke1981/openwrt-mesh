# Changelog

本檔記錄 omesh 的版本變更。版本號遵循 OpenWrt／apk 的版本格式（`PKG_VERSION` 不含 `-`，`PKG_RELEASE` 為整數）。

## [0.1.0] — 2026-12-14

**尚未在實機上測試。** 已通過開發主機上的 shellcheck 與以假指令模擬的自動測試，以及 GitHub Actions CI
（官方 SDK 建置 24.10.8／25.12.6，rootfs 容器內安裝、升級、`plan`／`apply`、移除）。

### 新增

- `omesh` 指令：`check`、`plan`、`apply`、`confirm`、`rollback [--force] [--if-pending TOKEN]`、`remove`、`status`、`help`。
- 單一 batman-adv 介面 `bat0`，同時以 802.11s mesh 介面（`radio`）與乙太網路埠（`eth_port`，僅 DSA）做為硬體介面；
  `bat0` 加入 LAN 橋接（`list ports` 或 `option ports` 兩種寫法都支援並保持原形式）。
- 閘道／節點角色；節點管理 IP 可為 DHCP 或固定 IP，並停用節點上的 dnsmasq DHCP（`ignore`）與 odhcpd 的
  `ra`／`dhcpv6`／`ndp`（以及原本有的 `dhcpv4`）。
- 回程埠若是其他介面（如 `wan`／`wan6`）的 `device`，該介面設為 `disabled '1'`，`remove` 時還原。
- SAE 加密 mesh；`wpa_supplicant` 不支援 mesh 或 SAE 時拒絕套用加密設定（避免 OpenWrt 默默改用不加密 mesh）。
- 固定 `mesh_fwding '0'`，路由完全交給 batman-adv。
- 套件附的 `/etc/config/omesh` 中 `role`、`mesh_id` 留空，設定前 `check`／`plan`／`apply` 一律拒絕（結束碼 3）；被拒絕的 `apply` 不會清空 `/tmp/omesh/last-apply.log`。
- 套用流程：備份並 `sync` 後才修改；回復計時（30–3600 秒，預設 180）在重新載入網路之前啟動；`omesh status` 顯示計時器是否在跑；
  init script 未啟用時警告。
- 開機保護（init script `START=15`，在 network 之前）：未確認的套用在網路啟動前還原；待確認標記損毀時還原最新的完整備份。
- 備份 `/etc/omesh/backup/<NNNNNN>-<YYYYmmddTHHMMSSZ>/`（序號＋UTC），附 manifest 檢查檔案大小；保留 3 份，
  不刪最新的與待確認標記指向的那一份；損毀的備份檔不還原。
- 狀態檔 `/etc/omesh/state`，`remove` 依此精確還原原值；格式不認得時拒絕且不動它。`/etc/omesh/` 在 sysupgrade 時保留。
- 套件：同一份 Makefile 支援 OpenWrt 24.10（`.ipk`）與 25.12（`.apk`），`PKGARCH:=all`；移除套件時若有未確認的變更，
  prerm 會先回復它（網路會重新啟動）。
- 建置：`scripts/build-sdk.sh`（SDK，發佈路徑）；不用 SDK 的交叉檢查 `scripts/mkipk.py`、`scripts/get-apk-tools.sh`、
  `scripts/mkapk.sh`、`scripts/test-install.sh`；GitHub Actions workflow（test、sdk、smoke、nosdk、nosdk-install）。
- 文件：README、設計、設定參考、建置、第一次實機測試計畫、已查核事實表。

### 修正（CI 第一次執行時發現）

- 設定值含有 `'` 時（例如 `mesh_id`），在 OpenWrt 的 busybox awk 下產生的 shell 引號錯誤，導致 `eval` 語法錯誤。
- CI：`gh-action-sdk` 的 shfmt 檢查在沒有 `.git` 的 feed 目錄中必定失敗，改為關閉（omesh 沒有它要檢查的 `files/*.init`）。

### 已知限制

- 未在任何實機測試；容器沒有 radio、procd 與核心模組，mesh 實際建立、網路重新載入與逾時回復都未在真的網路上驗證；
  `scripts/build-sdk.sh` 未在本機執行過。
- swconfig 機型不支援有線回程；不支援 VLAN 回程；使用 bridge VLAN filtering 的 LAN 橋接一律拒絕；`BATMAN_V` 未測試；沒有 LuCI。
- 許多 DSA 埠 MTU 上限為 1500，有線回程會由 batman-adv 分片。
- SAE 金鑰在 `apply` 期間短暫出現在 `uci` 程序的 `/proc/<pid>/cmdline`。
