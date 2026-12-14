# omesh 設定參考

> 狀態：v0.1.0，**尚未在實機上測試**（CI 的 SDK 建置與容器安裝測試已通過）。下面的 `omesh plan` 輸出取自主機端的自動測試
> （`tests/cases/30_plan_golden.sh`，以假的 `uci` 執行，設定檔仿照 24.10 DSA 機型的預設值），不是從實機擷取的輸出；
> 實際要執行的操作請以你自己裝置上 `omesh plan` 的輸出為準。

設定檔是 `/etc/config/omesh`（套件的 conffile，升級套件時保留你的修改），只有一個 section：`config mesh 'main'`。

## 1. `/etc/config/omesh` 選項

「程式預設」是選項沒寫在設定檔時 omesh 使用的值；「—」表示沒有預設。套件附的設定檔另外寫了一些值，列在第 2 節。

| 選項 | 型別 | 程式預設 | 說明 |
|---|---|---|---|
| `role` | `gateway` \| `node` | — | **必填**。`gateway`：接上游網路、提供 LAN 的 DHCP，LAN 位址與 DHCP 不變。`node`：停用本機的 DHCP／RA／DHCPv6，LAN 介面改為 DHCP 用戶端或固定 IP。 |
| `mesh_id` | 字串 | — | 有 `radio` 時**必填**。802.11s mesh ID，1–32 位元組，不可含控制字元。所有節點必須相同。 |
| `encryption` | `sae` \| `none` | `sae` | `sae`：WPA3-SAE 加密 mesh，需要支援 mesh 與 SAE 的 wpad（見 README）。`none`：不加密，`omesh check` 會警告。只在有 `radio` 時檢查。 |
| `key` | 字串 | — | 有 `radio` 且 `encryption 'sae'` 時**必填**：8–63 個可列印 ASCII 字元（不可含 tab、換行或非 ASCII）。所有節點必須相同。`omesh plan` 顯示為 `***`。 |
| `radio` | list，wifi-device section 名稱 | 無 | 每個列出的 radio（例如 `radio1`）建立一個 802.11s mesh 介面。0 到多個。名稱只能含 `[A-Za-z0-9_]`。 |
| `eth_port` | list，網路裝置名稱 | 無 | 做為有線回程的網路埠（例如 `lan4`），會從 LAN 橋接移出。0 到多個；1–15 個 `[A-Za-z0-9._-]` 字元。只支援 DSA。 |
| `routing_algo` | `BATMAN_IV` \| `BATMAN_V` | `BATMAN_IV` | batman-adv 路由演算法。`BATMAN_V` 可用但**未測試**（`check` 會警告）。所有節點必須相同。 |
| `bridge_loop_avoidance` | `0` \| `1` | `1` | batman-adv 的 Bridge Loop Avoidance。見 [design.md](design.md#7-迴圈注意事項)。 |
| `gw_mode` | `off` \| `server` \| `client` | `off` | batman-adv 的閘道選擇（只影響 batman 的 DHCP 閘道選擇功能），與 omesh 的 `role` 無關。 |
| `wifi_mtu` | 整數 1280–2304 | `1532` | 設在每個無線硬體介面上的 MTU。1532 是 open-mesh 建議的最小值（1500 加上 batman-adv 標頭）；低於 1532 時 `check` 會警告。不可超過驅動支援的上限。 |
| `eth_mtu` | 空，或整數 1280–9000 | 空 | 空白：不改（維持 1500，batman-adv 會分片）。有值：設在每個有線硬體介面上；高於 1500 時 `check` 會警告，因為很多 DSA 埠上限就是 1500（用 `ip -d link show <埠>` 看 `maxmtu`）。 |
| `lan_network` | network interface 名稱 | `lan` | 要把 `bat0` 加進去的 interface。它必須有 `option device`，且該 device 是 `type 'bridge'` 的 `config device`。DHCP section 必須叫 `dhcp.<lan_network>`。 |
| `node_mgmt` | `dhcp` \| `static` | — | `role 'node'` 時**必填**：節點本身的管理 IP 取得方式。 |
| `node_ipaddr` | IPv4 CIDR | — | `node_mgmt 'static'` 時**必填**，含前綴長度（1–32），例如 `192.168.1.2/24`。 |
| `node_gateway` | IPv4 位址 | 空 | `node_mgmt 'static'` 時可選，通常是閘道的 LAN IP。空白時刪除 LAN 介面原有的 `gateway`。 |
| `node_dns` | list，IPv4 或 IPv6 位址 | 無 | `node_mgmt 'static'` 時可選；LAN 介面的 `dns` 會換成這個清單。 |

規則：

- 至少要有一個 `radio` 或一個 `eth_port`。
- `radio` 指定的 wifi-device 必須存在，且 `channel` 必須是固定數字（空白、`auto`、`0` 都視為未固定而拒絕）；
  所有節點的 `channel`、`band`、`htmode` 必須相同。另請設定 `country`。
- `bat0` 這個名稱固定，不可設定；`mesh_fwding` 固定為 `0`，不可設定（原因見 [design.md](design.md#3-為什麼固定-mesh_fwding-0)）。
- radio 與埠名稱會轉成只含 `[a-z0-9_]` 的安全名稱 `S`，用在產生的 section 名稱中；轉換後撞名會被拒絕。
- 完整的拒絕條件見 [design.md](design.md#6-拒絕條件)。

## 2. 套件附的設定檔

```
config mesh 'main'
	# required: gateway (has the uplink, serves DHCP) or node; omesh refuses
	# to run until it is set, e.g.
	#option role 'gateway'
	#option role 'node'
	option role ''
	# required with radios, same on every node (as are encryption, key and
	# the radios' channel/band), 1..32 bytes, e.g.
	#option mesh_id 'omesh'
	option mesh_id ''
	# sae (needs a wpad-mesh-* or full wpad-* package) or none
	option encryption 'sae'
	# 8..63 printable ASCII characters
	option key ''
	# wifi-device sections that get an 802.11s mesh interface
	#list radio 'radio1'
	# Ethernet ports used as wired backhaul (taken out of the LAN bridge)
	#list eth_port 'lan4'
	option routing_algo 'BATMAN_IV'
	option bridge_loop_avoidance '1'
	option gw_mode 'off'
	option wifi_mtu '1532'
	# empty: leave the Ethernet MTU at 1500 (batman-adv fragments)
	option eth_mtu ''
	option lan_network 'lan'
	# node only: how the node gets its LAN address: dhcp or static
	option node_mgmt ''
	# node_mgmt static: address with prefix length, optional gateway and DNS
	option node_ipaddr ''
	option node_gateway ''
	#list node_dns '192.168.1.1'
```

注意：套件附的檔案中 `role` 與 `mesh_id` 是空的，`omesh check`／`plan`／`apply` 在兩者設定前都會以結束碼 3 拒絕執行，
避免閘道因為忘了改 `role` 而被設定成節點。請把 `mesh_id` 設成你自己的名稱（所有節點相同），閘道設 `role 'gateway'`、其他設 `role 'node'`。

用 `uci` 修改，例如：

```sh
uci set omesh.main.role='gateway'
uci add_list omesh.main.radio='radio1'
uci del_list omesh.main.eth_port='lan4'
uci commit omesh
```

## 3. 範例：閘道，`radio1` + `lan4`

`/etc/config/omesh` 的重點：

```
config mesh 'main'
	option role 'gateway'
	option mesh_id 'testmesh'
	option encryption 'sae'
	option key '<8–63 個字元>'
	list radio 'radio1'
	list eth_port 'lan4'
```

假設原本的 `/etc/config/network` 是 24.10 DSA 機型的預設（`config_generate` 產生的匿名橋接 section）：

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
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'
	option ip6assign '60'
```

`omesh plan` 的輸出（`cfg030f15` 是橋接 section 在這個測試中的匿名名稱，你的裝置上會不同）：

```
# omesh plan: role gateway, 1 radio(s), 1 Ethernet port(s)
# LAN bridge 'br-lan' is network.cfg030f15
# apply
uci set network.bat0=interface
uci set network.bat0.proto='batadv'
uci set network.bat0.routing_algo='BATMAN_IV'
uci set network.bat0.bridge_loop_avoidance='1'
uci set network.bat0.gw_mode='off'
uci set network.omesh_m_radio1=interface
uci set network.omesh_m_radio1.proto='batadv_hardif'
uci set network.omesh_m_radio1.master='bat0'
uci set network.omesh_m_radio1.mtu='1532'
uci set wireless.omesh_radio1=wifi-iface
uci set wireless.omesh_radio1.device='radio1'
uci set wireless.omesh_radio1.mode='mesh'
uci set wireless.omesh_radio1.mesh_id='testmesh'
uci set wireless.omesh_radio1.encryption='sae'
uci set wireless.omesh_radio1.key='***'
uci set wireless.omesh_radio1.mesh_fwding='0'
uci set wireless.omesh_radio1.network='omesh_m_radio1'
uci set network.omesh_e_lan4=interface
uci set network.omesh_e_lan4.proto='batadv_hardif'
uci set network.omesh_e_lan4.master='bat0'
uci set network.omesh_e_lan4.device='lan4'
uci del_list network.cfg030f15.ports='lan4'
uci add_list network.cfg030f15.ports='bat0'
uci commit network
uci commit wireless
uci commit dhcp
```

套用後 `network` 中相關的部分：

```
config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'lan1'
	list ports 'lan2'
	list ports 'lan3'
	list ports 'bat0'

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

`wireless` 新增：

```
config wifi-iface 'omesh_radio1'
	option device 'radio1'
	option mode 'mesh'
	option mesh_id 'testmesh'
	option encryption 'sae'
	option key '<金鑰>'
	option mesh_fwding '0'
	option network 'omesh_m_radio1'
```

`radio1` 本身的 `channel`、`htmode`、`band`、`country` 由你事先設定，omesh 不改。`dhcp`：閘道不改。

說明：

- `omesh_m_radio1` 沒有 `device`：無線介面是透過 wifi-iface 的 `network 'omesh_m_radio1'` 連到這個 interface 的
  （和 openwrt.org batman 頁面的範例相同）。`mtu` 寫在 interface section 中，netifd 會把它套用到該介面的裝置。
- `eth_mtu` 為空，所以 `omesh_e_lan4` 沒有 `mtu`，`lan4` 維持 1500，batman-adv 會對有線回程分片。
- 橋接的 `ports` 若是 option 形式（`option ports 'lan1 lan2 lan3 lan4'`），plan 會改成一行
  `uci set network.cfg030f15.ports='lan1 lan2 lan3 bat0'`，保持 option 形式。

### 把 `wan` 埠當回程

`eth_port 'wan'` 時，`wan` 與 `wan6` 都以 `wan` 為 `device`，所以兩者都會被停用。`omesh check` 會先警告
`WARN: interface 'wan' uses eth_port 'wan'; apply sets network.wan.disabled=1`，plan 中則有：

```
uci set network.wan.disabled='1'
uci set network.wan6.disabled='1'
```

`omesh remove` 會把 `disabled` 還原為原值（原本沒有就刪除）。

## 4. 範例：節點，固定管理 IP

`/etc/config/omesh` 的重點：

```
config mesh 'main'
	option role 'node'
	option mesh_id 'testmesh'
	option encryption 'sae'
	option key '<與閘道相同>'
	list radio 'radio0'
	list eth_port 'lan3'
	list eth_port 'lan4'
	option node_mgmt 'static'
	option node_ipaddr '192.168.1.2/24'
	option node_gateway '192.168.1.1'
	list node_dns '192.168.1.1'
	list node_dns '9.9.9.9'
```

`omesh plan` 中 `bat0`、`omesh_m_radio0`、`wireless.omesh_radio0`、`omesh_e_lan3`、`omesh_e_lan4` 的部分與閘道相同，之後是：

```
uci del_list network.cfg030f15.ports='lan3'
uci del_list network.cfg030f15.ports='lan4'
uci add_list network.cfg030f15.ports='bat0'
uci set network.lan.ipaddr='192.168.1.2/24'
uci delete network.lan.netmask
uci set network.lan.gateway='192.168.1.1'
uci add_list network.lan.dns='192.168.1.1'
uci add_list network.lan.dns='9.9.9.9'
uci delete network.lan.ip6assign
uci set dhcp.lan.ignore='1'
uci set dhcp.lan.ra='disabled'
uci set dhcp.lan.dhcpv6='disabled'
uci set dhcp.lan.ndp='disabled'
uci set dhcp.lan.dhcpv4='disabled'
uci commit network
uci commit wireless
uci commit dhcp
```

套用後 LAN 介面：

```
config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.2/24'
	option gateway '192.168.1.1'
	list dns '192.168.1.1'
	list dns '9.9.9.9'
```

說明：

- `proto` 原本就是 `static`，所以沒有 `set proto`；值已相同的選項不會重寫。
- `dhcpv4 'disabled'` 只在 dhcp section 原本有 `dhcpv4` 選項（且不是 `disabled`）時才寫。
- 24.10 的 `config_generate` 寫 `option ipaddr '192.168.1.1'` 加 `option netmask '255.255.255.0'`；25.12 寫成
  `list ipaddr '192.168.1.1/24'`，沒有 `netmask`。omesh 一律寫成單一 option 的 CIDR，並刪除 `netmask`（若存在），
  所以兩種格式都適用；在 25.12 格式下 plan 中只會有 `uci set network.lan.ipaddr='192.168.1.2/24'`，沒有刪除 `netmask` 那行。
- 原本的值（例如 `ipaddr '192.168.1.1'`、`netmask`、`ip6assign '60'`、dhcp 的 `ra`／`dhcpv6`／`ndp`／`dhcpv4`，
  以及 `ignore` 原本不存在）都記錄在 `/etc/omesh/state`，`omesh remove` 會把它們還原。

## 5. 範例：節點，DHCP 管理 IP

```sh
uci set omesh.main.node_mgmt='dhcp'
uci commit omesh
```

plan 中與 LAN 相關的部分（24.10 預設的 LAN）：

```
uci set network.lan.proto='dhcp'
uci delete network.lan.ipaddr
uci delete network.lan.netmask
uci delete network.lan.ip6assign
uci set dhcp.lan.ignore='1'
uci set dhcp.lan.ra='disabled'
uci set dhcp.lan.dhcpv6='disabled'
uci set dhcp.lan.ndp='disabled'
uci set dhcp.lan.dhcpv4='disabled'
```

（`gateway`、`broadcast`、`dns` 存在的話也會被刪除。）節點的管理 IP 由閘道的 DHCP 伺服器分配，要在閘道的 DHCP
租約清單（例如 LuCI 的狀態頁）中找節點的新 IP。第一次設定建議先用固定 IP，比較容易在回復期限內連回去確認。

## 6. 選項名稱對照

omesh 寫入或要求的 OpenWrt 選項都已對照原始碼查核（多數見 [verified-facts.md](verified-facts.md)；其餘出處列在表中）：

| 設定 | 選項 | 出處 |
|---|---|---|
| `proto 'batadv'` | `routing_algo`、`bridge_loop_avoidance`、`gw_mode` | routing feed `batman-adv/files/lib/netifd/proto/batadv.sh` |
| `proto 'batadv_hardif'` | `master`（另有 `elp_interval`、`hop_penalty`、`throughput_override`，omesh 不使用） | `batadv_hardif.sh` |
| interface | `device`、`mtu` | netifd `interface.c`／`config.c`／`device.c` |
| interface | `disabled`（值 `1` 時 netifd 不建立該介面） | netifd `config.c` `config_parse_interface()`，24.10 commit 7901e66c、25.12 commit cbb83a18 |
| interface（節點 LAN） | `proto`、`ipaddr`、`netmask`、`gateway`、`broadcast`、`dns`、`ip6assign` | `config_generate`；netifd 解析 `ipaddr` 時 `/前綴長度` 優先於 `netmask` |
| wifi-iface | `device`、`mode 'mesh'`、`mesh_id`、`encryption`、`key`、`mesh_fwding`、`network` | 25.12 `wireless.wifi-iface.json`；24.10 `mac80211.sh`／`hostapd.sh` |
| wifi-device | `channel`、`htmode`、`band`、`country`、`disabled` | 25.12 `wireless.wifi-device.json`（`country` 是 `country_code` 的別名）；24.10 `mac80211.sh` |
| bridge device | `name`、`type 'bridge'`、`ports` | `config_generate` |
| dhcp | `ignore` | 24.10 `dnsmasq.init`：`ignore` → `--no-dhcp-interface=<ifname>`（只影響 dnsmasq） |
| dhcp | `ra`、`dhcpv6`、`ndp`、`dhcpv4`（`disabled`／`server`／`relay`／`hybrid`） | odhcpd `src/config.c`，24.10 commit b14cf98c、25.12 commit 5d7be43f；odhcpd 不讀 `ignore` |

`encryption` 在 mesh 模式下：除了 `none` 或空白以外的任何值都會變成 SAE，金鑰取自 `key`；omesh 只接受 `sae` 或 `none`。
