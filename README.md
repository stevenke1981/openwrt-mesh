*omesh is an OpenWrt package that turns a router into a node of one batman-adv mesh whose links can be 802.11s
wireless mesh interfaces and Ethernet ports at the same time, with `bat0` bridged into the LAN so clients on every
node share one layer-2 network. It is a shell CLI (`omesh check | plan | apply | confirm | rollback | remove | status`)
that writes the needed UCI sections, keeps a backup and rolls back automatically unless you confirm. Version 0.1.0 has
not been tested on real hardware or built in the OpenWrt SDK yet.*

# omesh

> **狀態：v0.1.0 — 尚未在實機或 OpenWrt SDK 上測試**
>
> 目前只有開發主機上的自動測試（`scripts/check.sh`：shellcheck 加上以假的 `uci`、`batctl` 等指令模擬的測試）。
> 套件從未在 OpenWrt SDK 中實際建置過，CI 也從未執行過，任何一台路由器上都沒有跑過。
> 第一次實機測試請照 [docs/hardware-test-plan.md](docs/hardware-test-plan.md) 進行，並準備好序列埠主控台或其他備用管理途徑。

## 這是什麼

omesh 讓一台 OpenWrt 路由器成為**單一 batman-adv mesh** 的節點。這個 mesh 的「硬體介面」（hard interface）同時可以是：

- **802.11s 無線 mesh 介面**（每個指定的 radio 一個），以及
- **乙太網路埠**（有線回程，wired backhaul，例如把 `lan4` 從 LAN 橋接中拿出來專門接另一台節點）。

batman-adv 把有線與無線鏈路一視同仁，自行選路；兩台節點之間同時有線又有無線時，拔掉其中一條，流量應改走另一條
（這是設計目標，尚未實測）。`bat0` 會被加進 LAN 橋接（`br-lan`），所以接在任何一台節點上的用戶端都在同一個二層網路裡，
由閘道（gateway）那台提供 DHCP。

omesh 本身是一個 shell 指令（`/usr/sbin/omesh`），讀取 `/etc/config/omesh`，產生 `network`、`wireless`、`dhcp` 的 UCI 設定，
並負責備份、確認與自動回復。它不是常駐服務；開機時只有一個 init script 檢查是否有尚未確認的變更需要回復。

架構與設計理由見 [docs/design.md](docs/design.md)。

## 系統需求

- **OpenWrt 24.10**（opkg，`.ipk`）或 **OpenWrt 25.12**（apk，`.apk`）。同一份套件 Makefile 適用兩者。
- 相依套件會自動安裝：`kmod-batman-adv`、`batctl-default`（兩者都在 OpenWrt 的 routing feed，官方套件庫有提供）。
- **支援 mesh 的 wpad／wpa_supplicant 版本**（加密 mesh 必需；omesh 不把它列為相依，因為各版本彼此衝突，必須由你手動替換）：
  - 可用：`wpad-mesh-openssl`、`wpad-mesh-wolfssl`、`wpad-mesh-mbedtls`，或完整版 `wpad-openssl`、`wpad-wolfssl`、`wpad-mbedtls`。
  - **不可用**：`wpad-basic`、`wpad-basic-openssl`、`wpad-basic-wolfssl`、`wpad-basic-mbedtls`（有 SAE 但沒有 mesh）、
    `wpad-mini`、不帶 SSL 後綴的 `wpad`（內建 TLS，沒有 SAE 也沒有 mesh）。映像檔預設裝哪一個依機型而定（例如 filogic 平台的機型定義引用的是 `wpad-basic-mbedtls`），請自行確認。
  - 為什麼重要：如果 `wpa_supplicant` 不支援 mesh，OpenWrt 會**默默改用 `iw` 建立不加密的 mesh**，即使設定寫了
    `encryption 'sae'`。因此 `omesh check` 會用 `wpa_supplicant -vmesh` 與 `wpa_supplicant -vsae` 檢查，失敗就拒絕套用。
- **無線頻道必須固定**（不能是 `auto` 或空白），而且**所有節點使用同一個頻道、同一個 `band`、同一個 `htmode`**。
  頻道是 auto 時，節點無法自己建立 mesh，只能加入已存在的 mesh。
- 設定正確的國家碼（`wireless.<radio>.country`）。`omesh check` 在沒有國家碼時會警告；使用 DFS 頻道（5 GHz 52–144）時也會警告。
- 無線網卡驅動需支援 mesh point 模式（`iw list` 的「Supported interface modes」中有 `mesh point`）。
- 有線回程只支援 **DSA** 架構的交換器（OpenWrt 21.02 起改用 DSA，但仍有機型使用 swconfig）；swconfig 機型只能用無線回程。

## 安裝

### 1. 取得套件檔

目前沒有發佈到任何套件庫，需自行建置（詳見 [docs/building.md](docs/building.md)）：

- 用 OpenWrt SDK 建置：`scripts/build-sdk.sh`（用法見該腳本開頭的說明）。套件是與架構無關的 shell 腳本（`PKGARCH:=all`），
  用任何一個 target 的 SDK 建出來的都一樣。
- 或從本 repo 的 GitHub Actions 工作流程（以 `openwrt/gh-action-sdk` 建置）下載 artifact。CI 至今**尚未執行過**。

產生的檔名：

| OpenWrt | 套件管理器 | 檔名 |
|---|---|---|
| 24.10 | opkg | `omesh_0.1.0-r1_all.ipk` |
| 25.12 | apk | `omesh-0.1.0-r1.apk` |

`scripts/mkipk.py` 只是開發用的煙霧測試工具，產生的 `.ipk` **不要拿來發佈或安裝到正式環境**。

### 2. 把 wpad-basic-* 換成支援 mesh 的版本

> **警告：請透過有線連線操作。** 移除 wpad 後，這台路由器的 Wi-Fi（包括你可能正在用的 AP）會中斷，或在下一次重新載入無線設定時無法啟動，直到新的 wpad 裝好並重新開機（或執行 `wifi`）。
> 兩個版本會互相衝突，必須**先移除舊的、再安裝新的**，所以請先執行 `update` 確認套件庫可以連線。

先查出目前裝的是哪一個：

```sh
# OpenWrt 24.10
opkg list-installed 'wpad*'
# OpenWrt 25.12
apk list --installed 'wpad*'
```

以 `wpad-basic-mbedtls` 換成 `wpad-mesh-mbedtls` 為例（其他 SSL 版本把 `mbedtls` 換成對應名稱）：

```sh
# OpenWrt 24.10（opkg）
opkg update
opkg remove wpad-basic-mbedtls
opkg install wpad-mesh-mbedtls

# OpenWrt 25.12（apk）
apk update
apk del wpad-basic-mbedtls
apk add wpad-mesh-mbedtls
```

`apk add` 不會自動把衝突的已安裝套件換掉（apk-tools 的 `apk-add(8)` 沒有這種行為；兩個 wpad 版本提供同一個帶版本的
`hostapd`／`wpa-supplicant` 名稱，不能同時安裝），所以要先 `apk del`。opkg 也一樣，wpad 各版本在 Makefile 中互相列為
`CONFLICTS`。

換完之後重新開機（或 `wifi`），然後確認：

```sh
wpa_supplicant -vmesh && echo mesh-ok
wpa_supplicant -vsae && echo sae-ok
```

這兩個指令不印任何東西，只用結束碼表示是否支援（0 = 支援）。

### 3. 安裝 omesh

把套件檔複製到路由器（例如 `/tmp`），然後：

```sh
# OpenWrt 24.10
opkg update
opkg install ./omesh_0.1.0-r1_all.ipk

# OpenWrt 25.12（本機檔案沒有套件庫簽章，需要 --allow-untrusted）
apk update
apk add --allow-untrusted ./omesh-0.1.0-r1.apk
```

`update` 是為了讓 `kmod-batman-adv`、`batctl-default` 能從官方套件庫自動下載。安裝本身**不會**改動任何網路設定。

## 快速開始

以下假設：閘道 A 接 WAN 上網，提供 LAN 的 DHCP；節點 B 透過 `radio1`（5 GHz）與 `lan4` 跟 A 相連。
兩台都要先把 radio 設好（**兩台相同**）：

```sh
uci set wireless.radio1.channel='36'      # 固定頻道，不能是 auto
uci set wireless.radio1.htmode='HE80'     # 依硬體選擇，但所有節點必須一致
uci set wireless.radio1.country='TW'
uci set wireless.radio1.disabled='0'      # 若 radio 原本被停用
uci commit wireless
```

`omesh apply` 遇到 `network`、`wireless`、`dhcp` 有尚未 commit 的變更（例如在 LuCI 改了沒按「儲存並套用」）會拒絕執行，所以請先 commit。

### 閘道（gateway）

```sh
uci set omesh.main.role='gateway'
uci set omesh.main.mesh_id='my-mesh'
uci set omesh.main.encryption='sae'
uci set omesh.main.key='至少8個字元的密碼'
uci add_list omesh.main.radio='radio1'
uci add_list omesh.main.eth_port='lan4'
uci commit omesh

omesh check        # 檢查設定與前置條件，列出 ERROR / WARN / OK
omesh plan         # 列出 apply 會執行的 uci 操作（金鑰顯示為 ***），不做任何變更
omesh apply        # 備份、寫入設定、重新載入，並啟動自動回復計時（預設 180 秒）
omesh confirm      # 確認網路正常後，在回復期限內執行
omesh status
```

閘道的 LAN IP 與 DHCP 伺服器不變；只有 `lan4` 從 `br-lan` 移出改做回程，`bat0` 加入 `br-lan`。
**不要透過 `lan4` 連線操作**，套用後它就不再是 LAN 埠。

### 節點（node）

節點的 LAN 不再提供 DHCP（`dhcp.lan.ignore=1`），管理 IP 改為向閘道取得（`dhcp`）或固定（`static`）。
第一次設定建議用固定 IP，比較容易在套用後找到它：

```sh
uci set omesh.main.role='node'
uci set omesh.main.mesh_id='my-mesh'
uci set omesh.main.encryption='sae'
uci set omesh.main.key='至少8個字元的密碼'
uci add_list omesh.main.radio='radio1'
uci add_list omesh.main.eth_port='lan4'
uci set omesh.main.node_mgmt='static'
uci set omesh.main.node_ipaddr='192.168.1.2/24'   # 與閘道同網段、不在 DHCP 範圍內
uci set omesh.main.node_gateway='192.168.1.1'
uci add_list omesh.main.node_dns='192.168.1.1'
uci commit omesh

omesh check && omesh plan
omesh apply
```

`apply` 之後節點的 IP 會變（上例變成 `192.168.1.2`），你的電腦也不會再從節點拿到 DHCP，而是經由 mesh 從閘道取得。
用新的 IP 重新連上後，在回復期限內執行：

```sh
omesh confirm
omesh status
```

如果期限內沒有 `confirm`（例如 mesh 沒有連起來，你連不回節點），omesh 會自動還原套用前的設定並重新啟動網路。
`apply` 會把如何連回節點與確認指令印出來，並記錄在 syslog（`logread -e omesh`）與 `/tmp/omesh/last-apply.log`。

`apply` 的選項：`--rollback-timeout N`（秒）、`--no-rollback`（不建議）、`--no-reload`、`--force`（例如允許移除 LAN 橋接上最後一個有線埠）。

## 復原

- `omesh rollback` — 還原最近一次的備份（`/etc/omesh/backup/<時間>/` 中的 `network`、`wireless`、`dhcp`），
  並重新啟動網路（以及 dnsmasq、odhcpd，若存在）。
- `omesh remove` — 把 omesh 寫入過的設定全部撤回（依 `/etc/omesh/state` 記錄，還原被改過的原值），之後同樣要 `omesh confirm`。
- 要移除套件：先 `omesh remove` 並 `omesh confirm`，再 `opkg remove omesh` 或 `apk del omesh`。
  移除套件本身不會改動網路設定。

備份保留最近 3 份，放在 `/etc/omesh/`，sysupgrade 時會保留（透過 `/lib/upgrade/keep.d/omesh`）。
注意 sysupgrade 後新映像中預設不含 omesh 與 batman-adv 套件，除非你自行把它們編進映像或升級後重新安裝。

## 指令與結束碼

| 指令 | 說明 |
|---|---|
| `omesh check` | 驗證設定與前置條件 |
| `omesh plan` | 列出將執行的 uci 操作，不做變更 |
| `omesh apply [...]` | 套用並啟動自動回復計時 |
| `omesh confirm` | 確認，取消自動回復 |
| `omesh rollback` | 還原最近一次備份 |
| `omesh remove` | 撤回 omesh 的所有設定 |
| `omesh status` | 顯示待確認狀態、`batctl if`、`batctl n`、mesh 介面 |
| `omesh help` | 說明 |

結束碼：`0` 成功、`1` 非預期錯誤、`2` 指令列錯誤、`3` 設定無效（EX_CONFIG）、`4` 缺少前置條件（EX_PREREQ）、
`5` 套用失敗且已還原（EX_APPLY）、`6` 沒有可還原的備份／沒有待確認的變更（EX_NOBACKUP）、`7` 已有待確認的套用（EX_PENDING）。

## 功能

### 已實作

（v0.1.0 程式碼中的功能；驗證範圍只有主機端自動測試，見上方狀態說明。）

- 單一 `bat0`，同時掛上 802.11s 無線介面（每個 `radio` 一個）與乙太網路埠（`eth_port`）。
- `bat0` 加入 LAN 橋接；回程埠從 LAN 橋接移出。以 `name` 尋找橋接裝置，不依賴 `@device[0]` 的順序。
- 閘道／節點兩種角色；節點的管理 IP 可為 DHCP 或固定 IP，並停用節點上的 DHCP 伺服器。
- SAE 加密 mesh；`omesh check` 會拒絕在 `wpa_supplicant` 不支援 mesh 或 SAE 時套用加密設定（避免默默變成不加密）。
- 固定 `mesh_fwding '0'`（路由交給 batman-adv）。
- 可設定：`routing_algo`（`BATMAN_IV`／`BATMAN_V`）、`bridge_loop_avoidance`、`gw_mode`、無線與有線硬體介面的 MTU。
- `check`／`plan`：套用前檢查（頻道固定、國家碼、DFS、wpad 能力、網路埠存在、swconfig、bridge-vlan 等）與預覽。
- 套用前備份、待確認標記、逾時自動回復；開機時若仍在待確認狀態，會在網路啟動前還原備份。
- `remove` 依狀態檔精確還原被改動的原值。
- 以 syslog（`logger -t omesh`）與 `/tmp/omesh/last-apply.log` 記錄。

### 未實測／限制

- **沒有在任何實機上測試過**；**沒有在本機用 OpenWrt SDK 建置過**；**CI 從未執行過**。
- swconfig 架構（有 `switch_vlan` 設定）不支援有線回程，`omesh check` 會拒絕；這類機型只能用無線回程。
- `BATMAN_V` 可以設定，但未測試；預設為 `BATMAN_IV`。
- DSA 交換器埠常常最大只能設 MTU 1500（取決於交換器驅動），此時 batman-adv 會對有線回程分片，吞吐量會略降。
  `eth_mtu` 預設留空（不改 MTU）。可用 `ip -d link show lan4` 查看 `maxmtu`。
- 不支援以 VLAN 在既有埠上承載回程（VLAN backhaul），也不支援已啟用 bridge VLAN filtering 且回程埠出現在 `bridge-vlan` 中的設定。
- 沒有 LuCI 介面；不會自動選頻道；不調整閘道頻寬參數（`gw_bandwidth`）。
- 節點只設定 `dhcp.<lan>.ignore=1`（停用 dnsmasq 在 LAN 上的 DHCP）。odhcpd 的 IPv6 RA／DHCPv6 是否也因此停止尚未確認，
  節點可能仍在共用的 LAN 上送出 RA；實機測試時請記錄。
- 有線與無線並存時，路徑選擇完全由 batman-adv 的路由指標決定；`BATMAN_IV` 的指標不是依鏈路速度，未必總是偏好有線。

## 文件

- [docs/design.md](docs/design.md) — 架構、產生的 UCI、安全機制、拒絕條件、迴圈注意事項
- [docs/configuration.md](docs/configuration.md) — `/etc/config/omesh` 完整說明與產生結果範例
- [docs/building.md](docs/building.md) — SDK 建置、CI、加入 feed、主機端測試
- [docs/hardware-test-plan.md](docs/hardware-test-plan.md) — 第一次實機測試清單
- [docs/verified-facts.md](docs/verified-facts.md) — 實作所依據、已對照原始碼查核的事實（含來源網址）

## 授權

GPL-2.0-only，全文見 [LICENSE](LICENSE)。
