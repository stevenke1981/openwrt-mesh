# Changelog

本檔記錄 omesh 的版本變更。版本號遵循 OpenWrt／apk 的版本格式（`PKG_VERSION` 不含 `-`，`PKG_RELEASE` 為整數）。

## [0.1.0] — 尚未發佈

**尚未在實機或 OpenWrt SDK 上測試；CI 尚未執行過。** 只有開發主機上的 shellcheck 與以假指令模擬的自動測試。

### 新增

- `omesh` 指令：`check`、`plan`、`apply`、`confirm`、`rollback`、`remove`、`status`、`help`。
- 單一 batman-adv 介面 `bat0`，同時以 802.11s mesh 介面（`radio`）與乙太網路埠（`eth_port`，僅 DSA）做為硬體介面；
  `bat0` 加入 LAN 橋接。
- 閘道／節點角色；節點管理 IP 可為 DHCP 或固定 IP。
- SAE 加密 mesh；`wpa_supplicant` 不支援 mesh 或 SAE 時拒絕套用加密設定（避免 OpenWrt 默默改用不加密 mesh）。
- 固定 `mesh_fwding '0'`，路由完全交給 batman-adv。
- 套用前備份（保留 3 份）、待確認標記、逾時自動回復（預設 180 秒），以及開機時在網路啟動前的回復保護。
- 狀態檔 `/etc/omesh/state`，`remove` 依此精確還原原值；`/etc/omesh/` 在 sysupgrade 時保留。
- 同一份套件 Makefile 支援 OpenWrt 24.10（`.ipk`）與 25.12（`.apk`），`PKGARCH:=all`。
- 文件：README、設計、設定參考、建置、第一次實機測試計畫、已查核事實表。

### 已知限制

- 未在任何實機測試；未在本機用 SDK 建置；CI 未執行。
- swconfig 機型不支援有線回程；不支援 VLAN 回程；`BATMAN_V` 未測試；沒有 LuCI。
- 許多 DSA 埠 MTU 上限為 1500，有線回程會由 batman-adv 分片。
