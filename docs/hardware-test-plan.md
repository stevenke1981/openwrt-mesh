# 第一次實機測試計畫

> **這份清單中的步驟目前一個都還沒有執行過。** omesh v0.1.0 沒有在任何路由器上跑過（只在 CI 中用官方 SDK 建置，並在 OpenWrt rootfs 容器中做過安裝測試）。
> 這是給第一次實機測試用的檢查表；請照順序做，把每一項的結果（通過／失敗／輸出）記錄下來，回報到 issue 或 CHANGELOG。

## 0. 實驗環境

- **2–3 台路由器**，同一個 OpenWrt 版本（24.10 或 25.12；最好兩個版本各做一輪）。
  - A：閘道（WAN 接上游網路）。
  - B：節點，與 A 之間有一條網路線（例如兩邊的 `lan4`）**和**無線。
  - C（可選）：只有無線的節點。
  - 至少一台要是 DSA 機型；radio 需支援 mesh point（`iw list` 的「Supported interface modes」中有 `* mesh point`）。
- **強烈建議準備序列埠主控台**，或其他不經過被測網路的管理途徑（例如一個不參與 mesh、也不會被 omesh 改動的埠）。
  套用錯誤時自動回復最多需要一個回復期限（預設 180 秒），但序列埠可以在任何情況下看到 `logread` 與手動救援。
- 一台測試用電腦，有線連到 A 或 B 的 LAN 埠（不要接回程埠）。
- 所有路由器先備份設定（`sysupgrade -b /tmp/backup.tar.gz` 並複製出來），並記下 failsafe 模式的進入方式。
- 安裝：照 README 換成 `wpad-mesh-*`（場景 8 例外），安裝 omesh 套件。記錄：

```sh
cat /etc/openwrt_release
opkg list-installed | grep -E 'omesh|batman|batctl|wpad'     # 24.10
apk list --installed | grep -E 'omesh|batman|batctl|wpad'    # 25.12
wpa_supplicant -vmesh; echo "vmesh=$?"
wpa_supplicant -vsae;  echo "vsae=$?"
iw list | grep -A 12 'Supported interface modes'
ip -d link show lan4 | grep -o 'maxmtu [0-9]*'
uci show wireless | grep -E 'channel|htmode|band|country'
```

## 1. 每個場景都要記錄的內容

在每台參與的路由器上：

```sh
omesh status
batctl if                 # bat0 的硬體介面與狀態
batctl n                  # 鄰居表（neighbors）
batctl o                  # originator 表與目前的下一跳
iw dev                    # 找出 mesh 介面名稱（例如 phy1-mesh0）
iw dev phy1-mesh0 station dump   # 換成實際的 mesh 介面名稱
logread -e omesh          # omesh 的 syslog 記錄
cat /tmp/omesh/last-apply.log
uci show network; uci show wireless; uci show dhcp
ls -l /etc/omesh /etc/omesh/backup
```

在測試電腦上：取得的 IP 與 DHCP 伺服器（應該是 A）、對 A 與 B 的 ping、可選的吞吐量（兩端安裝 `iperf3`）。
也請記錄用戶端收到的 IPv6 RA／DHCPv6 來自哪台路由器：節點已把 odhcpd 的 `ra`、`dhcpv6`、`ndp`（與 `dhcpv4`）設為 `disabled`，
應該只有閘道 A 會送出。節點上可用 `uci show dhcp.lan` 確認這些值。

## 2. 場景

每個場景前都先把所有路由器還原到「未套用 omesh」的狀態（`omesh remove` + `omesh confirm`，或還原備份）。

### 場景 1：只有無線

1. A：`role gateway`、`radio1`、不設 `eth_port`。B：`role node`、`radio1`、`node_mgmt static`。兩台 `channel`／`htmode`／`band` 相同。
2. 兩台依序執行 `omesh check`、`omesh plan`（保存輸出）、`omesh apply`，連回後 `omesh confirm`。
3. 記錄第 1 節的內容。

通過條件：

- `batctl if` 列出 mesh 介面且為 active；`batctl n` 在 A 看到 B、在 B 看到 A；`iw dev <mesh> station dump` 看到對方。
- 接在 B 的 LAN 上的電腦從 A 拿到 DHCP，能上網，能 ping A 與 B 的管理 IP。
- 加密確實生效：把第三台（或暫時把 B）的 `key` 改成錯的再套用，應**無法**與 A 建立鄰居（`batctl n`、`station dump` 都看不到對方）；改回正確金鑰後恢復。
- `omesh plan` 的內容與 [configuration.md](configuration.md) 的範例一致（若不一致，記錄差異）。

### 場景 2：只有有線

1. 兩台都不設 `radio`，只設 `eth_port 'lan4'`，用網路線連接兩台的 `lan4`。
2. `check` → `plan` → `apply` → `confirm`。

通過條件：

- `batctl if` 列出 `lan4`；`batctl n` 看到對方；電腦接 B 的 LAN 可從 A 拿到 DHCP。
- `lan4` 已不在 `br-lan` 的 `ports` 中，`bat0` 在。
- 記錄 `lan4` 的 MTU（`ip link show lan4`）；若 `eth_mtu` 為空應為 1500。可選：設定 `eth_mtu 1532`，在 `maxmtu` 允許時重新套用並記錄差異；
  `maxmtu` 不足時記錄 apply 的行為。

### 場景 3：同一對節點有線＋無線，以及拔線切換

1. A、B 都設 `radio1` 與 `eth_port 'lan4'`，網路線連接。
2. 套用並確認。記錄 `batctl o`：到對方的下一跳走哪個介面。
3. 在測試電腦上持續 ping A，**拔掉網路線**，記錄斷線多久、`batctl o` 何時改走 mesh 介面。
4. 插回網路線，記錄何時（是否）改回走 `lan4`。
5. 反過來：在 B 上停用無線（例如 `wifi down`），確認改走有線，再 `wifi up`。

通過條件：

- 兩種鏈路同時在 `batctl n` 中出現。
- 拔線後連線在合理時間內恢復且不需要人工介入；記錄實際中斷秒數。
- 插回後的路徑選擇：記錄即可（`BATMAN_IV` 不保證優先走有線，見 [design.md](design.md#路由演算法)）。
- 沒有廣播風暴（CPU 負載、`logread` 中沒有大量重複訊息）。

### 場景 4：節點使用 DHCP 管理 IP

1. B：`node_mgmt 'dhcp'`。
2. `apply` 後，在 A 的 DHCP 租約中找 B 的新 IP，在回復期限內連過去執行 `omesh confirm`。

通過條件：B 從 A 拿到位址；`apply` 印出的「如何連回」訊息正確；能在期限內確認。

### 場景 5：不確認，自動回復

1. 確認 `/etc/init.d/omesh enabled && echo enabled`。在 B 上 `omesh apply --rollback-timeout 60`（範圍 30–3600 秒）。
2. 期限內執行 `omesh status`，應顯示 `rollback timer: running (pid ...)`。
3. **不要**執行 `omesh confirm`，等期限過去。

通過條件：

- 期限到後 `logread -e omesh` 有回復記錄；`/etc/config/network`、`wireless`、`dhcp` 與套用前相同（事先保存一份比對，例如 `md5sum`）。
- `/etc/omesh/pending` 不存在；B 回到原本的 LAN IP，可以照原本的方式連回。
- 再次 `omesh apply` 不會被 EX_PENDING 擋下。
- 之後執行 `omesh rollback`（沒有待確認的變更）：應以結束碼 6 拒絕並列出最新備份；`omesh rollback --force` 會先建立一份安全備份再還原，
  記錄 `ls /etc/omesh/backup` 的變化（最多保留 3 份）。

### 場景 6：待確認期間重新開機

1. `omesh apply`，在期限內**不確認**，直接 `reboot`。
2. 開機後（用序列埠觀察更好）檢查狀態。

通過條件：

- 開機時在網路啟動前還原了備份（`logread -e omesh` 有記錄），設定與套用前相同，`/etc/omesh/pending` 已刪除。
- 不會在開機後又觸發第二次回復或卡住。
- 額外：刪掉 pending 指向的備份目錄後重開，確認 omesh 只記錄並清掉過期的 pending，不改動網路。
- 額外：把 `/etc/omesh/pending` 清成空檔（`: > /etc/omesh/pending`）後重開，確認還原的是最新的完整備份（`logread -e omesh`）。
- 額外：`/etc/init.d/omesh disable` 後 `omesh apply`，確認有「not enabled」警告；重開後**不會**還原（再 `enable` 並手動 `omesh rollback`）。

### 場景 7：sysupgrade 保留 `/etc/omesh`

1. 在已套用並確認的節點上，記錄 `/etc/omesh/state` 與備份清單，然後用**相同版本**的映像 sysupgrade（保留設定）。
2. 注意：sysupgrade 換成新映像後，事後才安裝的套件（omesh、`kmod-batman-adv`、`batctl-default`、`wpad-mesh-*`）
   不會自動回來，除非映像本身已包含它們。可用 `sysupgrade -k` 在備份中保存已安裝套件清單（`/etc/backup/installed_packages.txt`），
   但它不會自動重新安裝。分兩種情況記錄：
   - (a) 映像中**不含**這些套件：升級後網路狀態如何（LAN 是否還能連）、重新安裝套件後 mesh 是否恢復。
   - (b) 映像中**含**這些套件（例如用 Image Builder 自行建置）：升級後 mesh 是否直接恢復。

通過條件：`/etc/omesh/state`、`/etc/omesh/backup/` 與 `/etc/config/omesh` 都保留；之後 `omesh remove` 能正確還原。

### 場景 8：裝的是 wpad-basic-* 時拒絕加密

1. 在一台**仍是 `wpad-basic-*`** 的路由器上安裝 omesh，設定 `encryption 'sae'`、`radio1`。
2. `wpa_supplicant -vmesh; echo $?` 應為 1。
3. 執行 `omesh check; echo $?` 與 `omesh apply; echo $?`。

通過條件：

- `check` 輸出 ERROR，指出缺少 mesh／SAE 支援並列出 `wpad-mesh-*` 套件；結束碼 4（EX_PREREQ）。
- `apply` 同樣拒絕，`uci show wireless` 中沒有 `omesh_*` section，網路設定未被改動。
- 對照：`encryption 'none'` 時 `check` 只發出警告（記錄警告內容）；本場景不需要真的套用不加密設定。

## 3. 其他要順便檢查的項目

- `omesh plan` 中金鑰顯示為 `***`；`/etc/omesh/state` 與備份目錄權限（`ls -l`，應只有 root 可讀）。
- 在 LuCI 改了網路設定但未儲存時，`omesh apply` 拒絕執行。
- swconfig 機型（若有）：設定 `eth_port` 時 `omesh check` 拒絕；只用 `radio` 時可正常套用。
- `omesh remove` + `omesh confirm` 後，`uci show network`、`uci show wireless`、`uci show dhcp` 與套用前相同。
- 已確認、沒有待確認變更時移除套件（`opkg remove omesh`／`apk del omesh`）不會改動網路設定，並提醒先執行 `omesh remove`。
- **移除套件時仍有未確認的 apply**（從序列埠或用 `nohup` 執行）：prerm 應印出 rollback 訊息、還原備份並重新啟動網路；
  記錄 opkg 與 apk 的輸出差異。升級套件（安裝較新的 release）時則**不應**回復。

## 4. 回報

每個場景記錄：OpenWrt 版本、機型、wpad 版本、`omesh plan` 輸出、第 1 節的指令輸出、通過／失敗與實際觀察。
所有場景通過之前，README 的狀態標示維持「尚未在實機上測試」；只更新實際做過的部分。
