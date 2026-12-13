# omesh 設計說明

> 狀態：v0.1.0，**尚未在實機或 OpenWrt SDK 上測試**。本文件描述設計（與實作共用的規格）；
> 引用的 OpenWrt／batman-adv 行為已對照原始碼或官方文件查核，出處見 [verified-facts.md](verified-facts.md)。

## 1. 拓撲

每台路由器只有一個 batman-adv 介面 `bat0`（v0.1 固定此名稱，不可設定）。所有回程鏈路，不論無線或有線，
都是 `bat0` 的硬體介面（`proto 'batadv_hardif'`、`master 'bat0'`）。`bat0` 本身是 LAN 橋接的一個埠。

```
                              Internet
                                 |
                               [wan]
                 +-------------------------------+
                 | A  role=gateway (DHCP server) |
                 | br-lan: lan1 lan2 lan3 bat0   |
                 | bat0:   mesh(radio1) lan4     |
                 +-------------------------------+
                    ~~          ||            ~~
                    ~~ 802.11s  || cable      ~~ 802.11s
                    ~~          || lan4-lan4  ~~
 +-------------------------------+     +-------------------------------+
 | B  role=node                  | ~~~ | C  role=node                  |
 | br-lan: lan1 lan2 lan3 bat0   |     | br-lan: lan1 lan2 lan3 lan4   |
 | bat0:   mesh(radio1) lan4     |     |         bat0                  |
 | dhcp.lan.ignore=1             |     | bat0:   mesh(radio1)          |
 +-------------------------------+     | dhcp.lan.ignore=1             |
                                       +-------------------------------+

 ||  = 網路線（有線回程，batadv_hardif）    ~~ = 802.11s 無線 mesh 鏈路（batadv_hardif）
 mesh(radio1) = omesh 在 radio1 上建立的 802.11s 介面（實際名稱例如 phy1-mesh0）
```

- A–B 之間同時有一條網路線與一條無線 mesh 鏈路；兩者都是 `bat0` 的硬體介面，batman-adv 依其路由指標選擇路徑，
  一條斷了就改走另一條（設計目標，尚未實測）。
- C 只有無線；它到 A 的封包可以直接走無線，也可以經過 B 轉送，由 batman-adv 決定。
- 所有節點的 `br-lan` 透過 `bat0` 連成一個二層網路；只有閘道提供 DHCP。

### 路由演算法

`routing_algo` 預設 `BATMAN_IV`，也允許 `BATMAN_V`（未測試）。openwrt.org 的 batman 頁面說明 `BATMAN_V` 以吞吐量作為指標，
`BATMAN_IV` 則用封包遺失率類的指標；因此在 `BATMAN_IV` 下，有線鏈路不一定總是被優先選用。
（[openwrt.org batman 頁面](https://openwrt.org/docs/guide-user/network/wifi/mesh/batman)，
[archive 副本](https://web.archive.org/web/20260811022258/https://openwrt.org/docs/guide-user/network/wifi/mesh/batman)）

## 2. 產生的 UCI 設定

所有寫入都透過 `uci`，每個值都是單一參數（從不把使用者字串送進 `uci batch`）。名稱規則：

- radio 名稱 `R`、乙太網路埠 `P` 先轉成只含 `[a-z0-9_]` 的「安全名稱」`S`；兩個不同來源轉成同一個 `S` 時拒絕。
- omesh 自己建立的 section 都帶 `omesh_` 前綴，`bat0` 除外。

| 設定檔 | Section | 內容 |
|---|---|---|
| network | `bat0`（interface） | `proto 'batadv'`、`routing_algo`、`bridge_loop_avoidance`、`gw_mode` |
| wireless | `omesh_S`（wifi-iface，每個 radio 一個） | `device R`、`mode 'mesh'`、`mesh_id`、`encryption 'sae'` 或 `'none'`、`key`（只有 sae）、`mesh_fwding '0'`、`network 'omesh_m_S'` |
| network | `omesh_m_S`（interface，每個 radio 一個） | `proto 'batadv_hardif'`、`master 'bat0'`、`mtu <wifi_mtu>`；**沒有** `device`（無線裝置經由 wifi-iface 的 `network` 連進來） |
| network | `omesh_e_S`（interface，每個乙太網路埠一個） | `proto 'batadv_hardif'`、`master 'bat0'`、`device P`、有設定 `eth_mtu` 時加 `mtu` |
| network | LAN 橋接的 `config device` | `del_list ports P`（每個回程埠），`add_list ports 'bat0'` |
| dhcp | `<lan_network>`（只有節點） | `ignore '1'` |
| network | `<lan_network>`（只有節點） | `proto 'dhcp'`，或 `proto 'static'` 加 `ipaddr`／`gateway`／`dns` |

說明：

- LAN 橋接是以「`type 'bridge'` 且 `name` 等於 `network.<lan_network>.device`」來找，而不是 `@device[0]`；OpenWrt 的
  `config_generate` 產生的橋接裝置是匿名 section，順序不可靠。
- `mtu` 寫在 `batadv_hardif` 的 interface section 中，netifd 會把它套用到該介面的裝置（包括經由 `network` 連進來的無線裝置）。
  `wifi_mtu` 預設 1532（open-mesh 建議的最小值，讓 1500 位元組的封包加上 batman-adv 標頭後不必分片）。
- 閘道角色只動 LAN 橋接的埠清單，LAN 的 IP、DHCP 都不變。
- 若某個回程埠同時是其他介面（通常是 `wan`／`wan6`）的 `device`，該介面不能保留原狀。規格要求：若確認 netifd 支援，
  就對該介面設 `option disabled '1'`；否則拒絕套用（EX_CONFIG）並請使用者先移除該介面。實際採用哪一種以實作與
  `omesh plan` 的輸出為準。
- 每次 `apply` 都會先依狀態檔把上一次的變更撤回，再重新套用，所以重複執行結果一致。

完整範例見 [configuration.md](configuration.md)。

## 3. 為什麼固定 `mesh_fwding '0'`

802.11s 自己有一套二層路由（HWMP）。openwrt.org 的 batman 頁面範例在 wifi-iface 上設 `mesh_fwding '0'`，並警告：
「Do not configure a full 802.11s backhaul using uci, iw or packages like mesh11sd as the resulting HWMP mac routing is
incompatible with batman-adv.」因此 omesh 只把 802.11s 當成鄰居之間的鏈路，轉送與選路完全交給 batman-adv，
`mesh_fwding` 不提供設定。（[archive 副本](https://web.archive.org/web/20260811022258/https://openwrt.org/docs/guide-user/network/wifi/mesh/batman)；
選項本身見 25.12 `wireless.wifi-iface.json`：「Enable 802.11s layer-2 routing and forwarding」）

同理，omesh 與 `mesh11sd` 不應同時使用（後者管理的是 HWMP 路由的 802.11s mesh）。

## 4. 為什麼在缺少 `-vmesh`／`-vsae` 時拒絕加密

OpenWrt 判斷能否用 wpa_supplicant 建立 mesh 的方式是：

- 24.10：`if [ -x /usr/sbin/wpa_supplicant ] && wpa_supplicant -vmesh; then`
- 25.12：`fs.access('/usr/sbin/wpa_supplicant', 'x') && !system("/usr/sbin/wpa_supplicant -vmesh")`

檢查失敗時，兩個版本都會改用以 `iw` 建立 mesh 的備援路徑（24.10 `mac80211_setup_mesh`、25.12「fallback to wdev setup」），
這條路徑不帶任何金鑰，而且不會發出警告。結果是：設定寫著 `encryption 'sae'`，mesh 卻**以不加密的方式默默上線**。

`wpa_supplicant -v<feature>` 是 OpenWrt hostapd 修補（`220-indicate-features.patch`）加入的功能檢查：支援時結束碼 0，
不支援時 1，不印任何東西。只有 `wpad-mesh-*`、完整版 `wpad-*`（openssl／wolfssl／mbedtls）以及對應的
`wpa-supplicant-*` 版本編入 `CONFIG_MESH`；`wpad-basic-*` 有 SAE 但沒有 mesh。

因此 `encryption 'sae'` 時，`omesh check` 要求 `/usr/sbin/wpa_supplicant -vmesh` 與 `-vsae` 都回傳 0，否則以 EX_PREREQ
拒絕，訊息中列出 `wpad-mesh-*` 套件名稱。`encryption 'none'` 時則大聲警告。

## 5. 套用、確認與自動回復

```
omesh apply
  ├─ 取得鎖
  ├─ 已有 /etc/omesh/pending ─────────────────────────► 拒絕（EX_PENDING）
  ├─ uci changes network wireless dhcp 不為空 ─────────► 拒絕（有未 commit 的修改，例如 LuCI）
  ├─ check（失敗 → EX_CONFIG／EX_PREREQ）
  ├─ 備份 /etc/config/{network,wireless,dhcp} 與狀態檔
  │    → /etc/omesh/backup/<YYYYmmdd-HHMMSS>/（umask 077，保留最近 3 份）
  ├─ 寫入 /etc/omesh/pending（token、備份目錄、期限）   ← 在 commit 之前
  ├─ 依狀態檔撤回上次的變更 → 執行本次 uci 操作 → 寫入狀態檔
  ├─ uci commit network / wireless / dhcp（只有這三個）
  │    任何一步失敗 → 從備份還原檔案（複製到暫存檔再 mv）、刪除 pending、EX_APPLY
  ├─ reload_config（--no-reload 時略過）
  └─ 啟動 init script 的 procd 實例（rollback-wait，預設 180 秒）
       並印出如何連回此節點與確認指令

omesh confirm  → 刪除 pending、停止等待程序                （沒有 pending → EX_NOBACKUP）
期限到了仍未確認 → omesh rollback --if-pending <token>
                   （token 相符才動作：還原最新備份、刪除 pending、
                    /etc/init.d/network restart、重新啟動 dnsmasq／odhcpd）
```

- 狀態檔 `/etc/omesh/state`（權限 600，以暫存檔加 `mv` 原子寫入）記錄 omesh 建立的每個 section，以及它改動過的每個
  外部選項／清單項目的**原值或原本不存在**。`remove` 依此精確還原，不會動到 omesh 沒碰過的設定。
- 記錄寫到 syslog（`logger -t omesh`，可用 `logread -e omesh` 查看）與 `/tmp/omesh/last-apply.log`，因為套用時 SSH
  連線可能中斷，終端機上的輸出會遺失。
- `remove` 也走相同的備份、pending、確認流程。

### 開機保護（boot guard）

`/etc/init.d/omesh` 是 procd init script，`START=19`，比 netifd 的 `/etc/init.d/network`（`START=20`）早。

- `boot`：若 `/etc/omesh/pending` 存在且其備份目錄存在，表示套用後尚未確認就重新開機了，於是在網路啟動**之前**還原備份；
  若 pending 指向的備份已不存在，刪除這個過期的 pending 並記錄。之後照常 `start`。
- `start_service`：只有在 pending 存在時才啟動一個 procd 實例執行 `omesh rollback-wait`（內部指令：等到期限，再執行
  `rollback --if-pending TOKEN`）。除此之外開機時不做任何網路變更。
- 等待程序、rollback 與開機保護在重複執行或與 `confirm` 同時發生時都必須安全（以 token 比對與鎖處理）。

這個設計的目的：一次錯誤的套用（例如 mesh 沒連上、IP 改了找不到）最多讓節點失聯一個回復期限，或一次重新開機。

## 6. 拒絕條件

`omesh check`（以及 `plan`、`apply`）會輸出 `ERROR`／`WARN`／`OK` 行。下列情況拒絕套用：

| 條件 | 結果 |
|---|---|
| `role` 不是 `gateway`／`node`；`mesh_id` 空白、超過 32 位元組或含控制字元 | EX_CONFIG |
| `encryption 'sae'` 但 `key` 不是 8–63 個可列印字元 | EX_CONFIG |
| 沒有任何 `radio` 也沒有任何 `eth_port` | EX_CONFIG |
| 節點沒設 `node_mgmt`，或 `static` 卻沒設 `node_ipaddr` | EX_CONFIG |
| 閘道的 `dhcp.<lan_network>.ignore=1`（閘道應提供 DHCP） | 拒絕 |
| `network.bat0` 已存在且不是 omesh 建立的 | 拒絕 |
| 兩個 radio 或埠轉成相同的安全名稱 | 拒絕 |
| 回程埠是其他介面（如 `wan`）的 `device`，且實作不採用 `disabled '1'` 的做法 | EX_CONFIG |
| 有 `eth_port` 且系統使用 swconfig（有 `switch_vlan` section） | 拒絕 |
| 某個 `bridge-vlan` section 列出了該 `eth_port` | 拒絕 |
| 移出回程埠後 LAN 橋接沒有任何有線埠（`--force` 可略過） | 拒絕 |
| 找不到 batman_adv 核心模組或 `batctl` | EX_PREREQ |
| `radio` 指定的 wifi-device 不存在，或頻道未固定（`auto`／空白） | 拒絕 |
| `encryption 'sae'` 但 `wpa_supplicant -vmesh` 或 `-vsae` 不成功 | EX_PREREQ |
| `eth_port` 不存在（`/sys/class/net/P`） | 拒絕 |
| `apply` 時已有待確認的套用 | EX_PENDING |
| `apply` 時 `network`／`wireless`／`dhcp` 有未 commit 的變更 | 拒絕 |

只發出警告（WARN）的情況：DFS 頻道（5 GHz 52–144）、沒有國家碼、`encryption 'none'`、無法確認 phy 支援 `mesh point`。

表中標「拒絕」的項目，規格只規定 `check` 的結束碼是 0、EX_CONFIG 或 EX_PREREQ 其中之一，確切對應以實作為準。

## 7. 迴圈注意事項

把多台都橋接了 `bat0` 的節點接到同一個有線 LAN，會形成「經由 mesh」與「經由有線 LAN」兩條路徑的二層迴圈。

- `bridge_loop_avoidance`（預設 `1`）啟用 batman-adv 的 Bridge Loop Avoidance（BLA），用來處理多個 batman-adv 節點
  橋接到同一個乙太網路的情況。openwrt.org 的說明：「In bridged LAN setups, this should be enabled in order to avoid
  broadcast loops that can completely flood the entire LAN」。除非確定沒有任何兩台節點的 LAN 接到同一個網路，否則不要關閉。
- **不要把回程埠接到同時承載 LAN 的交換器上。** 回程埠是 batman-adv 的硬體介面，不屬於 `br-lan`；如果它和其他節點的
  LAN 埠（屬於 `br-lan`，也就屬於 mesh 的二層網路）在同一個交換器上相通，batman-adv 的封包與一般 LAN 封包會混在同一個
  網段，形成難以預測的迴圈與重複轉送。回程應該是節點之間的專用網路線（或只連回程埠的專用交換器）。
- 節點的 LAN 埠可以接用戶端，但若兩台節點的 LAN 埠接到同一個交換器，就是上面第一點的情況，必須依賴 BLA；
  openwrt.org 頁面提到多台節點橋接到同一個有線網路「has not been deeply examined」，其中一次測試拔線後約 90 秒才切換完成。
- v0.1 不做 VLAN 回程，所以回程埠不能同時承載其他 VLAN。

## 8. 套件

- 套件名 `omesh`，`PKG_VERSION 0.1.0`、`PKG_RELEASE 1`，`PKGARCH:=all`，授權 GPL-2.0-only。
- 相依：`+kmod-batman-adv +batctl-default`。不相依 wpad（各版本互相衝突，由使用者選擇）。
- 只有 `/etc/config/omesh` 是 conffile；`/lib/upgrade/keep.d/omesh` 列出 `/etc/omesh/`，讓狀態與備份在 sysupgrade 後保留。
- 安裝與移除腳本不改動網路設定；移除前應先執行 `omesh remove`。
