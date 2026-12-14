# omesh 設計說明

> 狀態：v0.1.0，**尚未在實機上測試**（CI 的 SDK 建置與容器安裝測試已通過）。本文件描述設計（與實作共用的規格）；
> 引用的 OpenWrt／batman-adv 行為已對照原始碼或官方文件查核，出處見 [verified-facts.md](verified-facts.md) 或文中標註。
> 描述的行為取自 `net/omesh/` 中的程式碼。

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

所有寫入都透過 `uci`，每個值都是單一參數（從不把使用者字串送進 `uci batch`）。`omesh plan` 會逐行印出這些操作
（金鑰顯示為 `***`）。名稱規則：

- radio 名稱 `R`、乙太網路埠 `P` 先轉成只含 `[a-z0-9_]` 的「安全名稱」`S`（大寫轉小寫、其他字元轉 `_`）；
  兩個來源轉成同一個 `S` 時拒絕。
- omesh 自己建立的 section 都帶 `omesh_` 前綴，`bat0` 除外。

| 設定檔 | Section | 內容 |
|---|---|---|
| network | `bat0`（interface） | `proto 'batadv'`、`routing_algo`、`bridge_loop_avoidance`、`gw_mode` |
| network | `omesh_m_S`（interface，每個 radio 一個） | `proto 'batadv_hardif'`、`master 'bat0'`、`mtu <wifi_mtu>`；**沒有** `device`（無線裝置經由 wifi-iface 的 `network` 連進來） |
| wireless | `omesh_S`（wifi-iface，每個 radio 一個） | `device R`、`mode 'mesh'`、`mesh_id`、`encryption`、`key`（只有 sae）、`mesh_fwding '0'`、`network 'omesh_m_S'` |
| network | `omesh_e_S`（interface，每個乙太網路埠一個） | `proto 'batadv_hardif'`、`master 'bat0'`、`device P`、有設定 `eth_mtu` 時加 `mtu` |
| network | 以 `P` 為 `device` 的其他 interface（通常是 `wan`、`wan6`） | `disabled '1'` |
| network | LAN 橋接的 `config device` | 回程埠移出 `ports`，加入 `bat0` |
| network | `<lan_network>`（只有節點） | 見下方「節點的 LAN」 |
| dhcp | `<lan_network>`（只有節點） | `ignore '1'`、`ra 'disabled'`、`dhcpv6 'disabled'`、`ndp 'disabled'`；原本有 `dhcpv4` 且不是 `disabled` 時也設為 `disabled` |

說明：

- LAN 橋接是以「`type 'bridge'` 且 `name` 等於 `network.<lan_network>.device`」來找，而不是 `@device[0]`；OpenWrt 的
  `config_generate` 產生的橋接裝置是匿名 section，順序不可靠。`ports` 若是 list（`list ports 'lan1'`，`config_generate`
  的寫法），用 `del_list`／`add_list` 修改；若是單一 option（`option ports 'lan1 lan2'`），會以空白切開、保持 option
  的形式寫回（例如 `option ports 'lan1 lan2 bat0'`）。
- `mtu` 寫在 `batadv_hardif` 的 interface section 中，netifd 會把它套用到該介面的裝置（包括經由 `network` 連進來的無線裝置）。
  `wifi_mtu` 預設 1532（open-mesh 建議的最小值，讓 1500 位元組的封包加上 batman-adv 標頭後不必分片）。
- 閘道角色只動 LAN 橋接的埠清單（以及下一點的 `disabled`），LAN 的位址與 DHCP 都不變。
- **回程埠同時是其他介面的 `device`**（例如把 `wan` 埠拿來當回程）：omesh 一律對那些介面設 `option disabled '1'`
  （`omesh check` 會先發出 WARN 說明），原值記錄在狀態檔，`remove` 時還原。依據：netifd 的 `config_parse_interface()`
  一開始就讀 `disabled`，值為 `"1"` 時直接 `return`，不建立這個介面：
  `disabled = uci_lookup_option_string(uci_ctx, s, "disabled"); if (disabled && !strcmp(disabled, "1")) return;`
  （netifd `config.c`，OpenWrt 24.10 固定的 commit 7901e66c 與 25.12 的 cbb83a18 都相同；
  原始碼 <https://git.openwrt.org/project/netifd.git>，GitHub 鏡像 `https://raw.githubusercontent.com/openwrt/netifd/<commit>/config.c`；
  commit 取自兩個分支的 `package/network/config/netifd/Makefile` 的 `PKG_SOURCE_VERSION`）。
- 每次 `apply` 都會先依狀態檔把上一次的變更撤回，再重新套用，所以重複執行結果一致。

### 節點的 LAN

節點把 LAN 介面交給閘道管理，自己不再提供任何位址分配服務：

- `node_mgmt 'dhcp'`：`proto 'dhcp'`，並刪除 `ipaddr`、`netmask`、`gateway`、`broadcast`、`dns`、`ip6assign`（存在的才刪）。
- `node_mgmt 'static'`：`proto 'static'`、`ipaddr '<node_ipaddr>'`（含前綴長度的 CIDR，寫成單一 option），刪除 `netmask`、
  `broadcast`、`ip6assign`；有 `node_gateway` 就設 `gateway`，沒有就刪除；`dns` 換成 `node_dns` 的清單（沒有就刪除）。
- dhcp：`ignore '1'` 停掉 dnsmasq 在這個介面上的 DHCP（24.10 `dnsmasq.init`：`ignore` → `--no-dhcp-interface`）。
  但 odhcpd 不讀 `ignore`：它的介面選項只有 `ra`、`dhcpv6`、`ndp`、`dhcpv4` 這類模式（`disabled`／`server`／`relay`／`hybrid`），
  只要其中一個不是 `disabled`，該介面就不會被忽略（odhcpd `src/config.c`，24.10 固定的 commit b14cf98c 與 25.12 的
  5d7be43f，取自各分支 `package/network/services/odhcpd/Makefile` 的 `PKG_SOURCE_VERSION`）。因此 omesh 同時把 `ra`、`dhcpv6`、`ndp`（以及存在時的 `dhcpv4`）設為 `disabled`，避免節點在共用的
  LAN 上送出 IPv6 RA 或提供 DHCPv6。
- 所有被改動或刪除的選項，原值（或「原本不存在」）都記錄在狀態檔，`remove` 時還原。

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
  ├─ 取得鎖（等最多 30 秒；拿不到 → 結束碼 1）
  ├─ 已有 /etc/omesh/pending ─────────────────────────► 拒絕（7，EX_PENDING）
  ├─ uci changes network/wireless/dhcp 不為空 ─────────► 拒絕（3；有未 commit 的修改，例如 LuCI）
  ├─ check（失敗 → 3 或 4）
  ├─ 備份 /etc/config/{network,wireless,dhcp} 與狀態檔 → /etc/omesh/backup/<NNNNNN>-<YYYYmmddTHHMMSSZ>/
  ├─ 寫入 /etc/omesh/pending（token、backup、deadline、op）
  ├─ sync（備份與標記先寫到 flash，才開始改任何東西）
  ├─ 依狀態檔撤回上次的變更 → 執行本次 uci 操作 → 寫入狀態檔
  ├─ uci commit network / wireless / dhcp（只有存在的這三個）
  │    任何一步失敗 → uci revert、從備份還原檔案、刪除 pending、結束碼 5（EX_APPLY）
  ├─ 啟動回復計時（init script 的 procd 實例 rollback-wait；預設 180 秒）
  ├─ 釋放鎖
  └─ reload_config（--no-reload 時略過；沒有 reload_config 時改用 /etc/init.d/network reload）
       並印出如何連回此節點與確認指令
```

回復計時在重新載入**之前**就啟動，鎖也在重新載入之前釋放：重新載入可能切斷 SSH 連線、也可能很久，
這兩個順序確保連線斷掉時計時器已在跑，而且 `omesh confirm` 或計時器不必等重新載入結束。

- `--rollback-timeout N`：N 為 30–3600 秒，不接受前導 0（例如 `0300`）。`--no-rollback`：commit 後直接刪除 pending，不計時。
- 回復計時器優先由 procd 啟動（`/etc/init.d/omesh start`），並以它自己寫的 `/tmp/omesh/waiter.<token>`（內含 pid）確認真的在跑；
  procd 沒啟動成功時改在背景直接執行。`omesh status` 會顯示計時器是否在跑。
- init script 沒有 `enable` 時，`apply` 會警告：這種情況下在確認前重新開機**不會**還原。
- 計時器以倒數計算（不每次比對系統時間），避免套用後 NTP 校時讓回復提早觸發；最長 3600 秒。
- `omesh confirm`：刪除 pending、停止計時器（沒有 pending → 結束碼 6）。
- 期限到了仍未確認 → `rollback --if-pending <token>`：token 仍是目前的 pending 才動作（舊的計時器不會撤銷較新的套用）。
- 記錄寫到 syslog（`logger -t omesh`，可用 `logread -e omesh` 查看）與 `/tmp/omesh/last-apply.log`，因為套用時 SSH
  連線可能中斷，終端機上的輸出會遺失。
- `remove` 走相同的備份、pending、確認流程，選項也相同（`--no-reload`、`--rollback-timeout N`、`--no-rollback`）。
  沒有狀態檔時印出 "nothing to remove" 並以 0 結束。

### 狀態檔

`/etc/omesh/state`（權限 600，以暫存檔加 `mv` 原子寫入），第一行是 `omesh-state<TAB>1`，之後每行以 TAB 分隔，記錄：
omesh 建立的每個 section、它改動過的每個外部選項原本的形式（不存在／option／list）與原值，以及 LAN 橋接 `ports`
原本與套用後的內容（橋接以 `name` 識別，因為匿名 section 的 `cfgXXXXXX` 名稱會變）。`remove` 依此精確還原；
若使用者在套用後又改了橋接的埠，只撤回 omesh 自己做的部分。

狀態檔格式不認得（例如其他版本留下的）時，`apply` 與 `remove` 都以結束碼 3 拒絕，**不使用也不覆寫**它。

### 備份

- 目錄名稱 `/etc/omesh/backup/<NNNNNN>-<YYYYmmddTHHMMSSZ>/`：前面是 6 位數序號（存在 `/etc/omesh/backup.seq`，只增不減，
  不受系統時間影響），後面是 UTC 時間，只給人看。
- 內容：存在的 `network`、`wireless`、`dhcp` 與 `state`，加上 `manifest`（每行 `<檔名><TAB><位元組數>`）。目錄權限 700、檔案 600。
- 保留最新 3 份；修剪時**絕不刪除**剛建立的那一份，也不刪 pending 標記指向的那一份。
- 還原時逐檔檢查：空檔或大小與 manifest 不符的檔案**不還原**（其他檔案照常還原），並回報失敗。還原以暫存檔加 `mv`，完成後 `sync`。
- 「完整的備份」指 manifest 列出的每個檔案都存在且大小相符。

### `omesh rollback`

用法：`rollback [--force] [--if-pending TOKEN]`。

- 有 pending：還原該次套用的備份，`uci revert` 三個設定，`/etc/init.d/network restart`，存在的話也重新啟動 dnsmasq 與 odhcpd，刪除 pending。
- pending 標記存在但讀不出來（空檔、被改過，例如寫入時斷電）：視為「有套用進行到一半」，還原**最新的完整備份**。
- 沒有 pending：拒絕（結束碼 6），並印出最新備份的名稱與時間；加 `--force` 才還原，而且會先把目前的設定另存成一份新備份，
  訊息中會列出這份安全備份的名稱。
- 部分檔案還原失敗：仍會重新啟動網路（已還原的部分要生效），但以結束碼 1 結束，**保留** pending 標記，所以重新開機時會再試一次。

### 開機保護（boot guard）

`/etc/init.d/omesh` 是 procd init script，`START=15`：在 log（12）之後，在 dnsmasq、firewall、dropbear（19）、
netifd 的 network（20）與 odhcpd（35）之前；24.10 與 25.12 的這些數字相同（各 init script 的 `START=`）。

- `boot`：執行內部指令 `omesh boot-guard`，然後照常 `start`。
  - pending 有效且其備份存在 → 在網路啟動**之前**還原該備份（套用後尚未確認就重新開機了），刪除 pending。
  - pending 有效但備份已不存在 → 刪除這個過期的 pending，只記錄，不改網路。
  - pending 讀不出來 → 還原最新的完整備份；沒有完整備份時保留標記並記錄。
  - 還原只有部分成功 → 保留 pending 並記錄。
- `start_service`：只有在 pending 存在且有 token 時才啟動 procd 實例 `rollback` 執行 `omesh rollback-wait <token>`。
  除此之外開機時不做任何網路變更。
- 計時器、rollback 與開機保護都在同一把鎖下比對 token，重複執行或與 `confirm` 同時發生時最多還原一次。

這個設計的目的：一次錯誤的套用（例如 mesh 沒連上、IP 改了找不到）最多讓節點失聯一個回復期限，或一次重新開機。

### 金鑰

SAE 金鑰只在執行 `uci set wireless.omesh_S.key=<金鑰>` 的那一刻從 `/etc/config/omesh` 讀出，不寫進記錄檔、`plan` 輸出或狀態檔。
但它是 `uci` 的指令列參數，所以在 `apply` 執行期間會短暫出現在 `/proc/<pid>/cmdline`；該檔案對所有本機使用者可讀（Linux `fs/proc/base.c`：
`REG("cmdline", S_IRUGO, proc_pid_cmdline_ops)`，v6.6），root 與路由器上其他本機帳號在那一刻都讀得到。
寫入後它就存在 `/etc/config/wireless` 中（OpenWrt 的一般做法），也會出現在 `/etc/omesh/backup/` 的備份裡（權限 600）。

### 移除套件

- 一般移除（不是升級）時，若還有未確認的 `apply` 或 `remove`，套件的 prerm 會執行 `omesh rollback --if-pending <token>`
  把它撤銷，**網路會重新啟動**。所以請從序列埠主控台、或用 `nohup` 執行移除，避免 SSH 斷線讓移除中斷。升級套件時不會這樣做。
- 若有狀態檔，prerm 會提醒：omesh 套用的設定仍留在 `/etc/config/{network,wireless,dhcp}`，要撤銷請在移除前執行 `omesh remove`。

## 6. 拒絕條件

`omesh check`（以及 `plan`、`apply`）輸出 `ERROR`／`WARN`／`OK` 行。只要有任何設定類 ERROR，結束碼就是 3（EX_CONFIG）；
否則有前置條件類 ERROR 時是 4（EX_PREREQ）。

設定類（結束碼 3）：

| 條件 |
|---|
| `/etc/config/omesh` 不存在、無法解析，或沒有 `config mesh 'main'` |
| `role` 沒設或不是 `gateway`／`node` |
| 沒有任何 `radio` 也沒有任何 `eth_port` |
| 有 radio 時：`mesh_id` 空白、超過 32 位元組或含控制字元；`encryption` 不是 `sae`／`none`；`sae` 時 `key` 不是 8–63 個可列印 ASCII 字元 |
| `routing_algo`、`bridge_loop_avoidance`、`gw_mode`、`wifi_mtu`（1280–2304）、`eth_mtu`（空或 1280–9000）、`lan_network` 的值無效 |
| 節點沒設 `node_mgmt`；`static` 卻沒設 `node_ipaddr`，或它不是含前綴長度的 IPv4；`node_gateway`、`node_dns` 不是 IP |
| 兩個 radio 或兩個埠轉成相同的安全名稱；`eth_port` 是 `bat0` 或 LAN 裝置本身 |
| `network.<lan_network>` 不存在、沒有 `device`，或 `device` 不是 `type 'bridge'` 的 `config device` |
| LAN 橋接使用 VLAN filtering（LAN 的 device 是 `br-lan.N` 這種形式，或有 `bridge-vlan` section 屬於這個橋接）——**即使只用無線也拒絕** |
| 有 `eth_port` 且系統使用 swconfig（有 `switch_vlan` section）；只用無線時可以 |
| `eth_port` 不存在（`/sys/class/net/P`）、列在某個 `bridge-vlan` 中，或屬於 LAN 以外的另一個橋接 |
| 移出回程埠後 LAN 橋接沒有任何有線埠（`--force` 可改為 WARN） |
| radio 指定的 wifi-device 不存在；`channel` 空白、`auto` 或 `0`，或不是數字 |
| `network.bat0`、`network.omesh_*`、`wireless.omesh_*` 已存在且不是 omesh 建立的 |
| 有服務 LAN 的 `config dhcp` section，但名稱不是 `dhcp.<lan_network>`；閘道的 `dhcp.<lan_network>.ignore` 為真 |
| LAN 介面、橋接或 DHCP section 中有多行值的選項（omesh 無法記錄） |
| `network`、`wireless`、`dhcp` 無法解析；狀態檔格式不認得 |
| `apply`／`remove` 時這三個設定有未 commit 的變更 |

前置條件類（結束碼 4）：找不到 batman_adv 核心模組（`/sys/module/batman_adv` 或 `batman-adv.ko`）、找不到 `batctl`、
有 radio 且 `encryption 'sae'` 但 `/usr/sbin/wpa_supplicant -vmesh` 或 `-vsae` 不成功。

只發出警告（WARN）：DFS 頻道（非 6 GHz 的 52–144）、沒有國家碼、radio 被停用（`disabled '1'`）、`encryption 'none'`、
`BATMAN_V`、`wifi_mtu` 低於 1532、`eth_mtu` 高於 1500、無法以 `iw list` 確認有 phy 支援 `mesh point`（不檢查 radio 與 phy 的對應）、
有 interface 以回程埠為 `device`（會被設為 `disabled`）、閘道沒有 `dhcp.<lan_network>`、節點沒有 `dhcp.<lan_network>`、清單中重複的項目。

其他結束碼：`apply`／`remove` 時已有待確認的套用 → 7；拿不到鎖 → 1。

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
- v0.1 不做 VLAN 回程，回程埠不能同時承載其他 VLAN；使用 bridge VLAN filtering 的 LAN 橋接整個不支援。

## 8. 套件

- 套件名 `omesh`，`PKG_VERSION 0.1.0`、`PKG_RELEASE 1`，`PKGARCH:=all`，授權 GPL-2.0-only。
- 相依：`+kmod-batman-adv +batctl-default`。不相依 wpad（各版本互相衝突，由使用者選擇）。
- 只有 `/etc/config/omesh` 是 conffile；`/lib/upgrade/keep.d/omesh` 列出 `/etc/omesh/`，讓狀態與備份在 sysupgrade 後保留。
- 安裝與升級不改動網路設定；移除時只有在有未確認的變更時才回復（見上方「移除套件」）。
