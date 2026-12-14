*omesh is an OpenWrt package that turns a router into a node of one batman-adv mesh whose links can be 802.11s
wireless mesh interfaces and Ethernet ports at the same time, with `bat0` bridged into the LAN so clients on every
node share one layer-2 network. It is a shell CLI (`omesh check | plan | apply | confirm | rollback | remove | status`)
that writes the needed UCI sections, keeps a backup and rolls back automatically unless you confirm. Version 0.1.0 builds in
the OpenWrt 24.10 and 25.12 SDKs and passes install tests in OpenWrt containers (CI), but has not been tested on
real hardware yet.*

# omesh

> **狀態：v0.1.0 — 尚未在實機上測試**
>
> 已有的自動測試：開發主機上的 `scripts/check.sh`（shellcheck 加上以假的 `uci`、`batctl` 等指令模擬的測試），
> 以及 GitHub Actions CI：用官方 OpenWrt SDK（24.10.8、25.12.6）建出 `.ipk`／`.apk`，在官方 rootfs 容器中安裝、
> 升級、以真的 `uci` 執行 `omesh plan`／`apply`、移除套件（首次全部通過：run 49149837215）。
> 容器不是路由器：沒有 radio、沒有 procd，也不能載入核心模組，所以 mesh 是否真的建立起來仍未驗證；任何一台路由器上都沒有跑過。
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
- **無線頻道必須固定**（不能是 `auto`、`0` 或空白），而且**所有節點使用同一個頻道、同一個 `band`、同一個 `htmode`**。
  頻道是 auto 時，節點無法自己建立 mesh，只能加入已存在的 mesh。
- 設定正確的國家碼（`wireless.<radio>.country`）。`omesh check` 在沒有國家碼時會警告；使用 DFS 頻道（5 GHz 52–144）時也會警告。
- 無線網卡驅動需支援 mesh point 模式（`iw list` 的「Supported interface modes」中有 `mesh point`）。
- 有線回程只支援 **DSA** 架構的交換器（OpenWrt 21.02 起改用 DSA，但仍有機型使用 swconfig）；swconfig 機型只能用無線回程。
- LAN 介面（預設 `lan`）必須用 `option device` 指向一個 `type 'bridge'` 的 `config device`（21.02 之後的格式），
  而且這個橋接**不能**啟用 bridge VLAN filtering（沒有屬於它的 `bridge-vlan` section，LAN 的 device 也不是 `br-lan.N`）；
  否則即使只用無線也會被拒絕。LAN 的 DHCP section 必須叫 `dhcp.lan`（與 interface 同名）。

## 安裝

### 1. 取得套件檔

omesh 沒有發佈到任何套件庫。可以從 [GitHub Release v0.1.0](https://github.com/stevenke1981/openwrt-mesh/releases/tag/v0.1.0) 下載用官方 OpenWrt SDK 建出的套件檔
（附 `SHA256SUMS.txt`），或自行建置（詳見 [docs/building.md](docs/building.md)）：

- 用 OpenWrt SDK 建置（Linux）：`scripts/build-sdk.sh 24.10.8` 或 `scripts/build-sdk.sh 25.12.6`（可再加 `target/subtarget`，
  預設 `x86/64`），套件會複製到 `out/<版本>/`。套件是與架構無關的 shell 腳本（`PKGARCH:=all`），用任何一個 target 的 SDK 建出來的都一樣。
- 或從本 repo 的 GitHub Actions（`sdk` job，以 `openwrt/gh-action-sdk` 建置）下載 artifact `omesh-24.10.8`／`omesh-25.12.6`。

產生的檔名：

| OpenWrt | 套件管理器 | 檔名 |
|---|---|---|
| 24.10 | opkg | `omesh_0.1.0-r1_all.ipk` |
| 25.12 | apk | `omesh-0.1.0-r1.apk` |

`scripts/mkipk.py` 與 `scripts/mkapk.sh` 是不需要 SDK 的交叉檢查工具，產生的套件**不要拿來發佈**；正式套件一律用 SDK 建置。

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

節點的 LAN 不再提供任何位址服務：`dhcp.lan.ignore=1`（dnsmasq 的 DHCP），並把 odhcpd 的 `ra`、`dhcpv6`、`ndp`
（以及原本有的 `dhcpv4`）設為 `disabled`。管理 IP 改為向閘道取得（`dhcp`）或固定（`static`）；原本的 `ipaddr`、`netmask`、
`ip6assign` 等會依情況刪除或改寫，原值都記錄下來，`omesh remove` 時還原（細節見 [docs/configuration.md](docs/configuration.md)）。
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

`apply` 的選項：

- `--rollback-timeout N`：回復期限，N 為 30–3600 秒（預設 180），不接受前導 0（例如 `0300`）。
- `--no-rollback`：不計時、不需要 confirm（不建議）。與 `--rollback-timeout` 只能擇一。
- `--no-reload`：只寫入設定，不執行 `reload_config`（要自己執行才生效）。
- `--force`：允許把 LAN 橋接上最後一個有線埠移出（否則拒絕，以免把自己鎖在外面）。

`apply` 執行期間，SAE 金鑰會以 `uci set` 的指令列參數傳入，所以會短暫出現在 `/proc/<pid>/cmdline`。Linux 的這個檔案權限是所有人可讀（`fs/proc/base.c`：`REG("cmdline", S_IRUGO, ...)`），
因此 root 與路由器上其他本機帳號（例如服務用的系統帳號）在那一刻都讀得到。
金鑰不會出現在 `plan` 輸出、記錄檔或狀態檔中；套用後它和一般 Wi-Fi 密碼一樣存在 `/etc/config/wireless`（以及 `/etc/omesh/backup/` 的備份中，權限 600）。

若 `/etc/init.d/omesh` 沒有啟用（`enable`），`apply` 會警告：這時在確認前重新開機**不會**自動還原。`omesh status` 會顯示回復計時器是否在跑。

## 復原

- `omesh rollback` — 有待確認的 `apply`／`remove` 時：還原它的備份，並重新啟動網路（以及 dnsmasq、odhcpd，若存在）。
  沒有待確認的變更時會拒絕（結束碼 6），並列出最新備份的名稱與時間；`omesh rollback --force` 才會還原最新備份，
  而且會先把目前的設定另存為一份新備份。若只還原了一部分（某個備份檔損壞），結束碼 1，待確認標記保留，重新開機時會再試。
- `omesh remove` — 把 omesh 寫入過的設定全部撤回（依 `/etc/omesh/state` 記錄，還原被改過的原值），選項與 `apply` 相同，
  之後同樣要 `omesh confirm`。沒有狀態檔時印出 "nothing to remove" 並以 0 結束；狀態檔格式不認得時以結束碼 3 拒絕，不動它。
- 要移除套件：先 `omesh remove` 並 `omesh confirm`，再 `opkg remove omesh` 或 `apk del omesh`。
  **若移除時還有未確認的 `apply`／`remove`**，套件的 prerm 會執行 `omesh rollback --if-pending <token>` 撤銷它，**網路會重新啟動**；
  請從序列埠主控台或用 `nohup` 執行移除，以免 SSH 斷線中斷移除。升級套件時不會這樣做。除此之外移除套件不改動網路設定；
  若之前套用過而沒有 `omesh remove`，設定會留在 `/etc/config/` 中。

備份放在 `/etc/omesh/backup/<NNNNNN>-<YYYYmmddTHHMMSSZ>/`（序號加 UTC 時間；序號記在 `/etc/omesh/backup.seq`），
每份含 `network`、`wireless`、`dhcp`、`state` 與 `manifest`（每行 `<檔名><TAB><位元組數>`）。保留最新 3 份，
但絕不刪除剛建立的、或待確認標記指向的那一份。`/etc/omesh/` 在 sysupgrade 時會保留（透過 `/lib/upgrade/keep.d/omesh`）。
注意 sysupgrade 後新映像中預設不含 omesh 與 batman-adv 套件，除非你自行把它們編進映像或升級後重新安裝。

## 指令與結束碼

`omesh help` 的內容：

```
Usage: omesh <command> [options]

Commands:
  check [--force]      validate /etc/config/omesh and the prerequisites
  plan [--force]       print the uci operations apply would run (key as ***)
  apply [--no-reload] [--rollback-timeout N | --no-rollback] [--force]
                       configure the mesh; unless confirmed within N seconds
                       (default 180, 30..3600) the previous config comes back
  confirm              keep the applied configuration (stops the rollback)
  rollback [--force] [--if-pending TOKEN]
                       restore the backup of the pending apply and restart
                       the network (--if-pending: only if TOKEN's apply is
                       still pending). With nothing pending only with
                       --force: restores the newest backup after saving the
                       current config as a new backup
  remove [--no-reload] [--rollback-timeout N | --no-rollback]
                       undo everything omesh changed (confirm like apply)
  status               pending apply, batman-adv interfaces, neighbours
  help                 this text

  --force   allow taking the last wired port out of the LAN bridge
```

| 指令 | 說明 |
|---|---|
| `omesh check [--force]` | 驗證設定與前置條件，列出 `ERROR`／`WARN`／`OK`，通過時印 `check passed` |
| `omesh plan [--force]` | 列出 `apply` 會執行的 uci 操作（金鑰顯示為 `***`），不做變更 |
| `omesh apply [...]` | 備份、寫入、啟動回復計時、重新載入 |
| `omesh confirm` | 保留新設定，停止回復計時 |
| `omesh rollback [--force] [--if-pending TOKEN]` | 還原待確認變更的備份；沒有待確認的變更時需 `--force` |
| `omesh remove [...]` | 撤回 omesh 的所有設定（同樣需要 confirm） |
| `omesh status` | 待確認狀態與回復計時器是否在跑、omesh 建立的 section、`batctl if`、`batctl n`、mesh 介面 |
| `omesh help` | 說明 |

結束碼（`net/omesh/files/usr/lib/omesh/common.sh`）：

| 碼 | 名稱 | 意義 |
|---|---|---|
| 0 | EX_OK | 成功 |
| 1 | EX_ERR | 錯誤：例如拿不到鎖（另一個 omesh 指令在執行）、備份只還原了一部分 |
| 2 | EX_USAGE | 指令列錯誤 |
| 3 | EX_CONFIG | 設定被拒絕：`/etc/config/omesh` 或網路設定不符合條件、有未 commit 的 uci 變更、狀態檔格式不認得 |
| 4 | EX_PREREQ | 缺少前置條件：batman-adv 模組、`batctl`、支援 mesh＋SAE 的 `wpa_supplicant` |
| 5 | EX_APPLY | 套用失敗，已還原先前的設定 |
| 6 | EX_NOBACKUP | 沒有可回復或可確認的東西（沒有待確認的變更、沒有備份） |
| 7 | EX_PENDING | 已有一次套用在等待確認 |

## 功能

### 已實作

（v0.1.0 程式碼中的功能；驗證範圍是主機端自動測試與 CI 的 SDK 建置、容器安裝測試，沒有實機測試，見上方狀態說明。）

- 單一 `bat0`，同時掛上 802.11s 無線介面（每個 `radio` 一個）與乙太網路埠（`eth_port`）。
- `bat0` 加入 LAN 橋接；回程埠從 LAN 橋接移出。以 `name` 尋找橋接裝置，不依賴 `@device[0]` 的順序。
- 閘道／節點兩種角色；節點的管理 IP 可為 DHCP 或固定 IP，並停用節點上的 DHCP（dnsmasq）與 RA／DHCPv6（odhcpd）。
- 回程埠若是 `wan`／`wan6` 等介面的 `device`，那些介面會被設為 `disabled '1'`（`remove` 時還原）。
- 橋接埠清單是 list（`list ports`）或 option（`option ports 'lan1 lan2'`）都支援，並保持原本的形式。
- SAE 加密 mesh；`omesh check` 會拒絕在 `wpa_supplicant` 不支援 mesh 或 SAE 時套用加密設定（避免默默變成不加密）。
- 固定 `mesh_fwding '0'`（路由交給 batman-adv）。
- 可設定：`routing_algo`（`BATMAN_IV`／`BATMAN_V`）、`bridge_loop_avoidance`、`gw_mode`、無線與有線硬體介面的 MTU。
- `check`／`plan`：套用前檢查（頻道固定、國家碼、DFS、wpad 能力、網路埠存在、swconfig、bridge-vlan 等）與預覽。
- 套用前備份（先 `sync` 到 flash）、待確認標記、逾時自動回復（計時器在重新載入網路之前就啟動）；開機時若仍在待確認狀態，
  會在網路啟動前還原備份（init script `START=15`）。待確認標記損毀時改還原最新的完整備份；損毀的備份檔不會被還原。
- `remove` 依狀態檔精確還原被改動的原值。
- 以 syslog（`logger -t omesh`）與 `/tmp/omesh/last-apply.log` 記錄。

### 未實測／限制

- **沒有在任何實機上測試過**。CI 的 SDK 建置與容器安裝測試已通過，但容器裡沒有 radio、procd 與 batman-adv 核心模組，
  netifd／wpad 實際建立 mesh 的行為、`omesh apply` 後的網路重新載入與逾時回復都沒有在真的網路上驗證過。
  `scripts/build-sdk.sh`（本機 SDK 建置腳本）沒有實際執行過；CI 用的是 `gh-action-sdk`。
- swconfig 架構（有 `switch_vlan` 設定）不支援有線回程，`omesh check` 會拒絕；這類機型只能用無線回程。
- `BATMAN_V` 可以設定，但未測試；預設為 `BATMAN_IV`。
- DSA 交換器埠常常最大只能設 MTU 1500（取決於交換器驅動），此時 batman-adv 會對有線回程分片，吞吐量會略降。
  `eth_mtu` 預設留空（不改 MTU）。可用 `ip -d link show lan4` 查看 `maxmtu`。
- 不支援以 VLAN 在既有埠上承載回程（VLAN backhaul）。LAN 橋接啟用了 bridge VLAN filtering（有 `bridge-vlan` section 或
  LAN 的 device 是 `br-lan.N`）時，一律拒絕，即使只用無線。
- 沒有 LuCI 介面；不會自動選頻道；不調整閘道頻寬參數（`gw_bandwidth`）。
- 金鑰在 `apply` 期間短暫出現在 `uci` 程序的 `/proc/<pid>/cmdline`，路由器上的本機程序讀得到。
- 有線與無線並存時，路徑選擇完全由 batman-adv 的路由指標決定；`BATMAN_IV` 的指標不是依鏈路速度，未必總是偏好有線。

## 文件

- [docs/design.md](docs/design.md) — 架構、產生的 UCI、安全機制、拒絕條件、迴圈注意事項
- [docs/configuration.md](docs/configuration.md) — `/etc/config/omesh` 完整說明與產生結果範例
- [docs/building.md](docs/building.md) — SDK 建置、CI、加入 feed、主機端測試
- [docs/hardware-test-plan.md](docs/hardware-test-plan.md) — 第一次實機測試清單
- [docs/verified-facts.md](docs/verified-facts.md) — 實作所依據、已對照原始碼查核的事實（含來源網址）

## 授權

GPL-2.0-only，全文見 [LICENSE](LICENSE)。
