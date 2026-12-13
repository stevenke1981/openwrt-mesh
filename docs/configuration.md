# omesh 設定參考

> 狀態：v0.1.0，**尚未在實機或 OpenWrt SDK 上測試**。下面的「產生結果」範例是依設計規格寫出的預期內容，
> 不是從實機擷取的輸出；實際要執行的操作請以你自己裝置上 `omesh plan` 的輸出為準。

設定檔是 `/etc/config/omesh`（套件的 conffile，升級套件時保留你的修改），只有一個 section：`config mesh 'main'`。

## 1. `/etc/config/omesh` 選項

| 選項 | 型別 | 預設 | 說明 |
|---|---|---|---|
| `role` | `gateway` \| `node` | `node` | **必填**。`gateway`：接上游網路、提供 LAN 的 DHCP，LAN 設定不變。`node`：停用本機 DHCP 伺服器，LAN 介面改為 DHCP 用戶端或固定 IP。 |
| `mesh_id` | 字串 | `omesh` | **必填**。802.11s mesh ID，1–32 位元組，不可含控制字元。所有節點必須相同。 |
| `encryption` | `sae` \| `none` | `sae` | `sae`：WPA3-SAE 加密 mesh，需要支援 mesh 與 SAE 的 wpad（見 README）。`none`：不加密，`omesh check` 會大聲警告。 |
| `key` | 字串 | 空 | `encryption 'sae'` 時**必填**：8–63 個可列印字元，不可含換行或 tab。所有節點必須相同。`omesh plan` 顯示為 `***`。 |
| `radio` | list，wifi-device 名稱 | 無 | 每個列出的 radio（例如 `radio1`）建立一個 802.11s mesh 介面。0 到多個。 |
| `eth_port` | list，網路裝置名稱 | 無 | 做為有線回程的網路埠（例如 `lan4`），會從 LAN 橋接移出。0 到多個。只支援 DSA。 |
| `routing_algo` | `BATMAN_IV` \| `BATMAN_V` | `BATMAN_IV` | batman-adv 路由演算法。`BATMAN_V` 可用但**未測試**。所有節點必須相同。 |
| `bridge_loop_avoidance` | 布林 | `1` | batman-adv 的 Bridge Loop Avoidance。見 [design.md](design.md#7-迴圈注意事項)。 |
| `gw_mode` | `off` \| `server` \| `client` | `off` | batman-adv 的閘道選擇（只影響 batman 的 DHCP 閘道選擇功能），與 omesh 的 `role` 無關。 |
| `wifi_mtu` | 整數 | `1532` | 設在每個無線硬體介面上的 MTU。1532 是 open-mesh 建議的最小值（1500 加上 batman-adv 標頭）；不可超過驅動支援的上限。 |
| `eth_mtu` | 整數或空 | 空 | 空白：不改（維持 1500，batman-adv 會分片）。有值：設在每個有線硬體介面上。很多 DSA 埠的上限就是 1500，設定前用 `ip -d link show <埠>` 看 `maxmtu`。 |
| `lan_network` | 字串 | `lan` | 要把 `bat0` 加進去的 network 介面名稱（使用它的 `device` 所指的橋接）。 |
| `node_mgmt` | `dhcp` \| `static` | 空 | `role 'node'` 時**必填**：節點本身的管理 IP 取得方式。 |
| `node_ipaddr` | CIDR | 空 | `node_mgmt 'static'` 時**必填**，例如 `192.168.1.2/24`。 |
| `node_gateway` | IPv4 位址 | 空 | `node_mgmt 'static'` 時可選，通常是閘道的 LAN IP。 |
| `node_dns` | list，IP 位址 | 無 | `node_mgmt 'static'` 時可選。 |

規則：

- 至少要有一個 `radio` 或一個 `eth_port`。
- `radio` 指定的 wifi-device 必須存在，且 `channel` 必須是固定數字（不能是 `auto` 或空白）；所有節點的 `channel`、`band`、
  `htmode` 必須相同。另請設定 `country`。
- `bat0` 這個名稱固定，不可設定；`mesh_fwding` 固定為 `0`，不可設定（原因見 [design.md](design.md#3-為什麼固定-mesh_fwding-0)）。
- radio 與埠名稱會轉成只含 `[a-z0-9_]` 的安全名稱 `S`，用在產生的 section 名稱中；轉換後撞名會被拒絕。

預設檔大致如下（實際內容以套件中的 `/etc/config/omesh` 為準）：

```
config mesh 'main'
	option role 'node'
	option mesh_id 'omesh'
	option encryption 'sae'
	option key ''
	option routing_algo 'BATMAN_IV'
	option bridge_loop_avoidance '1'
	option gw_mode 'off'
	option wifi_mtu '1532'
	option eth_mtu ''
	option lan_network 'lan'
	option node_mgmt ''
```

用 `uci` 修改，例如：

```sh
uci set omesh.main.role='gateway'
uci add_list omesh.main.radio='radio1'
uci del_list omesh.main.eth_port='lan4'
uci commit omesh
```

## 2. 範例：閘道，`radio1` + `lan4`

`/etc/config/omesh`：

```
config mesh 'main'
	option role 'gateway'
	option mesh_id 'my-mesh'
	option encryption 'sae'
	option key 'correct-horse-battery'
	list radio 'radio1'
	list eth_port 'lan4'
	option routing_algo 'BATMAN_IV'
	option bridge_loop_avoidance '1'
	option gw_mode 'off'
	option wifi_mtu '1532'
	option lan_network 'lan'
```

假設原本的 `/etc/config/network`（DSA 機型，`config_generate` 產生的匿名橋接 section）有：

```
config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'lan2'
	list ports 'lan3'
	list ports 'lan4'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	...
```

`omesh apply` 之後預期的 `network` 相關內容：

```
config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'lan2'
	list ports 'lan3'
	list ports 'bat0'

config interface 'lan'          # 閘道：不變
	option device 'br-lan'
	option proto 'static'
	...

config interface 'bat0'
	option proto 'batadv'
	option routing_algo 'BATMAN_IV'
	option bridge_loop_avoidance '1'
	option gw_mode 'off'

config interface 'omesh_m_radio1'
	option proto 'batadv_hardif'
	option master 'bat0'
	option mtu '1532'

config interface 'omesh_e_lan4'
	option proto 'batadv_hardif'
	option master 'bat0'
	option device 'lan4'
```

`wireless`（新增一個 wifi-iface；`radio1` 本身的 `channel`、`htmode`、`country` 由你事先設定，omesh 不改）：

```
config wifi-iface 'omesh_radio1'
	option device 'radio1'
	option mode 'mesh'
	option mesh_id 'my-mesh'
	option encryption 'sae'
	option key 'correct-horse-battery'
	option mesh_fwding '0'
	option network 'omesh_m_radio1'
```

`dhcp`：閘道不改。

說明：

- `omesh_m_radio1` 沒有 `device`：無線介面是透過 wifi-iface 的 `network 'omesh_m_radio1'` 連到這個 interface 的
  （和 openwrt.org batman 頁面的範例相同）。`mtu` 寫在 interface section 中，netifd 會把它套用到該介面的裝置。
- `eth_mtu` 為空，所以 `omesh_e_lan4` 沒有 `mtu`，`lan4` 維持 1500，batman-adv 會對有線回程分片。
- 若 `lan4` 同時是其他介面（例如 `wan`）的 `device`，omesh 會停用該介面或拒絕套用，見 [design.md](design.md#2-產生的-uci-設定)。

## 3. 範例：節點，固定管理 IP

`/etc/config/omesh`：

```
config mesh 'main'
	option role 'node'
	option mesh_id 'my-mesh'
	option encryption 'sae'
	option key 'correct-horse-battery'
	list radio 'radio1'
	list eth_port 'lan4'
	option routing_algo 'BATMAN_IV'
	option bridge_loop_avoidance '1'
	option gw_mode 'off'
	option wifi_mtu '1532'
	option lan_network 'lan'
	option node_mgmt 'static'
	option node_ipaddr '192.168.1.2/24'
	option node_gateway '192.168.1.1'
	list node_dns '192.168.1.1'
```

`omesh apply` 之後，`network` 中 `bat0`、`omesh_m_radio1`、`omesh_e_lan4` 與橋接埠清單和閘道的範例相同；
另外 `lan` 介面改為：

```
config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.2/24'
	option gateway '192.168.1.1'
	list dns '192.168.1.1'
```

`dhcp`：

```
config dhcp 'lan'
	option interface 'lan'
	...
	option ignore '1'
```

`wireless` 與閘道範例相同（`mesh_id`、`key` 必須一致）。

說明：

- 預設 LAN 位址的寫法不同版本不一樣：24.10 的 `config_generate` 寫 `option ipaddr '192.168.1.1'` 加
  `option netmask '255.255.255.0'`，25.12 寫成 `list ipaddr '192.168.1.1/24'`。netifd 解析 `ipaddr` 時，位址中的
  `/前綴長度` 會覆蓋 `netmask`。omesh 對既有 `ipaddr`／`netmask` 的確切處理方式以 `omesh plan` 的輸出為準。
- 原本的值（例如 `proto 'static'`、`ipaddr '192.168.1.1'`、`dhcp.lan.ignore` 不存在）都記錄在 `/etc/omesh/state`，
  `omesh remove` 會把它們還原。

## 4. 範例：節點，DHCP 管理 IP

```sh
uci set omesh.main.node_mgmt='dhcp'
uci commit omesh
```

套用後 `network.lan.proto` 變成 `dhcp`，`dhcp.lan.ignore` 變成 `1`。節點的管理 IP 由閘道的 DHCP 伺服器分配，
要在閘道的 DHCP 租約清單（例如 LuCI 的狀態頁）中找節點的新 IP。第一次設定建議先用固定 IP，比較容易在回復期限內連回去確認。

## 5. 選項名稱對照

omesh 寫入或要求的 OpenWrt 選項，都已對照原始碼查核（多數見 [verified-facts.md](verified-facts.md)；`htmode`／`band`／`country` 與 dhcp `ignore` 另行查核，出處列在表中）：

| 設定 | 選項 | 出處 |
|---|---|---|
| `proto 'batadv'` | `routing_algo`、`bridge_loop_avoidance`、`gw_mode` | routing feed `batman-adv/files/lib/netifd/proto/batadv.sh` |
| `proto 'batadv_hardif'` | `master`（另有 `elp_interval`、`hop_penalty`、`throughput_override`，omesh 不使用） | `batadv_hardif.sh` |
| interface | `device`、`mtu` | netifd `interface.c`／`config.c`／`device.c` |
| wifi-iface | `device`、`mode 'mesh'`、`mesh_id`、`encryption`、`key`、`mesh_fwding`、`network` | 25.12 `wireless.wifi-iface.json`；24.10 `mac80211.sh`／`hostapd.sh` |
| wifi-device | `channel`、`htmode`、`band`、`country` | 25.12 `wireless.wifi-device.json`（`country` 是 `country_code` 的別名）；24.10 `mac80211.sh` |
| bridge device | `name`、`type 'bridge'`、`ports` | `config_generate` |
| dhcp | `ignore` | 24.10 `dnsmasq.init`：`ignore` → `--no-dhcp-interface=<ifname>`（只影響 dnsmasq；odhcpd master 的 `config.c` 不讀這個選項） |

`encryption` 在 mesh 模式下：除了 `none` 或空白以外的任何值都會變成 SAE，金鑰取自 `key`；omesh 只寫 `sae` 或 `none`。
