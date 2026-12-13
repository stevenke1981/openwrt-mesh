# 建置與測試

> 狀態：v0.1.0。GitHub Actions CI 已全部通過（首次全綠：run 49149837215，commit b6232b6）：官方 SDK 容器建出
> `omesh_0.1.0-r1_all.ipk`（24.10.8）與 `omesh-0.1.0-r1.apk`（25.12.6），並在 rootfs 容器中通過安裝測試。
> **本機的 `scripts/build-sdk.sh` 沒有實際執行過**（開發環境是 Windows，沒有 Docker／WSL）；它的 SDK 網址與 feed 語法
> 已對照官方來源查核（見 [verified-facts.md](verified-facts.md)）。第一次在本機建置時請記錄結果。

## 1. 套件概要

- 本 repo 是一個 OpenWrt 套件 feed：`net/omesh/Makefile` 加上 `net/omesh/files/`。
- `PKG_VERSION:=0.1.0`、`PKG_RELEASE:=1`、`PKGARCH:=all`（純 shell，與 CPU 架構無關），授權 GPL-2.0-only。
- 同一份 Makefile 給 24.10 SDK 產生 `.ipk`、給 25.12 SDK 產生 `.apk`：

| SDK | 輸出檔名 | 規則 |
|---|---|---|
| 24.10 | `omesh_0.1.0-r1_all.ipk` | `<名稱>_<VERSION>_<PKGARCH>.ipk` |
| 25.12 | `omesh-0.1.0-r1.apk` | `<名稱>-<VERSION>.apk`，`arch: noarch` |

  `VERSION` = `$(PKG_VERSION)-r$(PKG_RELEASE)`。apk 會驗證版本格式，所以 `PKG_RELEASE` 必須是整數，`PKG_VERSION`
  不可含 `-`（預發佈版本請用 `0.2.0_beta1` 這種寫法，不要用 `0.2.0-beta`）。
- 因為是 `all` 架構，用任何一個 target 的 SDK 建出來的套件都一樣；下面以 x86/64 為例。

## 2. 用 OpenWrt SDK 建置

### 用 `scripts/build-sdk.sh`

```sh
scripts/build-sdk.sh 24.10.8|25.12.6 [target/subtarget]     # 預設 x86/64
```

腳本會從 downloads.openwrt.org 下載該版本的 SDK（檔名取自該版本的 `sha256sums`，並驗證 checksum；`sha256sums` 本身的
GPG 簽章**不**檢查），解壓到 `sdk/<版本>-<target>-<subtarget>/`，以 `src-link omesh <repo>/net` 把本 repo 的 `net/` 目錄
加為 feed，`./scripts/feeds install omesh`（連同相依套件），`make defconfig`、`make package/omesh/compile V=s`，
最後把 `.ipk`（24.10）或 `.apk`（25.12）複製到 `out/<版本>/`。

需要 Linux x86_64 主機（SDK 檔名中的 `Linux-x86_64`），以及 OpenWrt 建置的一般相依工具（make、gcc、perl、python3、git、
rsync、unzip、zstd、file、wget 或 curl 等）。

### 手動步驟

SDK 下載網址（x86/64）：

- 24.10.8：<https://downloads.openwrt.org/releases/24.10.8/targets/x86/64/openwrt-sdk-24.10.8-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst>
- 25.12.6：<https://downloads.openwrt.org/releases/25.12.6/targets/x86/64/openwrt-sdk-25.12.6-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst>

檔名格式是 `openwrt-sdk-<版本>-<target>-<subtarget>_gcc-<gcc 版本>_musl.Linux-x86_64.tar.zst`，gcc 版本隨版本不同，
其他版本請到 `https://downloads.openwrt.org/releases/<版本>/targets/x86/64/` 查實際檔名。

```sh
# 解壓（需要 zstd）
tar --zstd -xf openwrt-sdk-24.10.8-x86-64_gcc-13.3.0_musl.Linux-x86_64.tar.zst
cd openwrt-sdk-24.10.8-x86-64_gcc-13.3.0_musl.Linux-x86_64

# 加入本 repo 的 net/ 目錄為 feed（見第 4 節）
cp feeds.conf.default feeds.conf
echo "src-link omesh /absolute/path/to/openwrt-mesh/net" >> feeds.conf

./scripts/feeds update -a
./scripts/feeds install omesh
make defconfig
make package/omesh/compile V=s
```

產生的套件在 `bin/packages/<arch>/<feed 名稱>/` 底下（上例為 `bin/packages/x86_64/omesh/`）。

`feeds update -a` 也會更新 `routing` feed，`kmod-batman-adv`、`batctl-default` 就在那裡（24.10 與 25.12 都還在 routing feed，
不在 packages feed）。

## 3. CI（GitHub Actions）

`.github/workflows/ci.yml`。它是對照所用 action 與容器的原始碼寫的，首次全部通過是 run 49149837215（commit b6232b6）。
所有 action 都以 commit 固定，rootfs 容器以 digest 固定。

| Job | 內容 |
|---|---|
| `test` | shellcheck＋主機端測試（`scripts/check.sh`），兩個 leg：`shells`（在 `dash` 與 `busybox sh` 下跑，搭配主機的 coreutils）；`busybox-applets`（`busybox sh`，並把所有 busybox applet 放在 PATH 最前面，讓 awk、sed、grep 等和 OpenWrt 上一樣是 busybox 版）。shellcheck 用 PyPI 的 `shellcheck-py==0.11.0.1`（`-s busybox` 需要 0.10.0 以上）。 |
| `sdk` | 用 `openwrt/gh-action-sdk`（固定在 commit f5813d30）在 `ghcr.io/openwrt/sdk:x86_64-24.10.8` 與 `x86_64-25.12.6` 建置，`FEED_DIR` 為 `net/`、`FEEDNAME: omesh`、`PACKAGES: omesh`；上傳 artifact `omesh-<版本>`（找不到套件檔就失敗）。**這是發佈用的建置路徑。** |
| `smoke` | 把 `sdk` 建出的套件裝進同版本的官方 rootfs 容器（`docker.io/openwrt/rootfs:x86-64-<版本>`），執行 `scripts/ci-smoke.sh`：`omesh help`，再用 DSA 範例設定與真正的 `uci` 跑 `omesh plan`，必須結束碼 0 並印出預期的 `bat0`／`omesh_m_radio0`／`omesh_radio0` 行。 |
| `nosdk` | 不用 SDK 的交叉檢查：`scripts/mkipk.py` 與 `scripts/get-apk-tools.sh`＋`scripts/mkapk.sh` 各建 r1 與 r2 兩個 release，上傳 artifact `omesh-nosdk`。 |
| `nosdk-install` | 在同樣的 rootfs 容器中執行 `scripts/test-install.sh`：安裝 r1、檢查檔案／權限／conffile、修改 conffile、升級到 r2（修改保留）、`sysupgrade -l`、ci-smoke plan、真正執行一次 `omesh apply`，最後移除套件：prerm 必須把未確認的 apply 回復。任何檢查都不能略過。 |

容器不是路由器：沒有 radio、沒有 procd、不能載入核心模組。所以 smoke 的範例只用無線、`encryption 'none'`；
batman-adv 的檢查是靠 `kmod-batman-adv` 安裝的 `batman-adv.ko` 檔案通過的（模組沒有載入）。這些 job 都不能取代實機測試。

`gh-action-sdk` 的要點（查核自其 `action.yml`、`entrypoint.sh`、`Dockerfile`、`README.md`）：

- 是 composite action，參數用 **`env:`** 傳，不是 `with:`。常用：`ARCH`、`FEED_DIR`、`FEEDNAME`（預設 `action`）、`PACKAGES`、
  `V`、`INDEX`、`KEY_BUILD`（ipk 套件庫簽章）、`PRIVATE_KEY`（apk 套件庫簽章）、`NO_SHFMT_CHECK`。
- `ARCH` 決定容器 `ghcr.io/openwrt/sdk:<ARCH>`。固定版本的標籤例如 `x86_64-24.10.8`、`x86_64-25.12.6`。
- feed 目錄會被加成 `src-link $FEEDNAME /feed/`；有設 `PACKAGES` 時會跑 `make package/<p>/check`，並對 `files/*.init`
  做 `shfmt` 格式檢查（omesh 的 init script 是 `files/etc/init.d/omesh`，不符合這個樣式）。這項檢查會在 `files` 目錄執行
  `git diff`，但 `FEED_DIR` 掛進容器時沒有 `.git`，會直接失敗，所以 CI 設了 `NO_SHFMT_CHECK: 1`；關掉它不會少檢查任何檔案。
- 套件在 `bin/packages/<arch>/<FEEDNAME>/`。

## 4. 把本 repo 加為 feed

OpenWrt 的 `scripts/feeds` 讀 `feeds.conf`（不存在時讀 `feeds.conf.default`），每行格式為
`src-<類型> <名稱> <網址或路徑>`。可用的類型包括：

```
# 本機目錄：以符號連結加入（絕對路徑；指向 repo 中的 net/ 目錄，與 build-sdk.sh、CI 相同）
src-link omesh /absolute/path/to/openwrt-mesh/net

# Git repo，可加 ;<分支> 或 ^<commit>
src-git omesh https://github.com/<owner>/openwrt-mesh.git
src-git omesh https://github.com/<owner>/openwrt-mesh.git;main
```

`src-link` 在 `scripts/feeds` 中的實作是 `ln -s '<路徑>' './feeds/<名稱>'`，`src-git` 是 `git clone --depth 1`（有指定分支時加
`--branch`）。官方的 `feeds.conf.default` 就是用 `src-git packages https://git.openwrt.org/feed/packages.git;openwrt-24.10`
這種寫法。加入後：

```sh
./scripts/feeds update omesh
./scripts/feeds install omesh
```

用 `src-git` 時 feed 的根目錄是整個 repo，套件在 `net/omesh/`；`src-link` 指向 `net/` 時套件在 `omesh/`。
`scripts/feeds update` 以 `include/scan.mk` 掃描 feed（`SCAN_DEPTH=5`，找含 `call BuildPackage` 的 `Makefile`），
所以兩種寫法都在掃描範圍內；但只有指向 `net/` 的寫法和 `build-sdk.sh`、CI 一致，`src-git` 的寫法尚未實際試過。

在完整的 OpenWrt 原始碼樹（buildroot）中也可以用同樣方式加入，然後在 `make menuconfig` 中把 `omesh` 選成 `<*>`
編進映像（這樣 sysupgrade 後套件仍在）。這個流程同樣尚未實際做過。

## 5. 不用 SDK 的交叉檢查（不是發佈路徑）

這些腳本用來在沒有 SDK 的情況下檢查打包是否正確。**正式套件一律來自 SDK**（`scripts/build-sdk.sh` 或 CI 的 `sdk` job）。
開發主機上沒有 Docker，這些腳本只在 CI（`nosdk`、`nosdk-install` job，Ubuntu runner 與 rootfs 容器）中實際執行並通過；
主機端測試另外檢查了它們的部分輸出。

| 腳本 | 用法 | 內容 |
|---|---|---|
| `scripts/mkipk.py` | `scripts/mkipk.py [--pkg-dir DIR] [--out DIR] [--release N]`；`--list` 列出安裝規則 | 讀 `net/omesh/Makefile`，依 24.10 `include/package-pack.mk` 與 `scripts/ipkg-build` 的格式（外層 gzip 壓縮的 GNU tar，內含 `debian-binary`、`data.tar.gz`、`control.tar.gz`）組出 `<pkg>_<ver>-r<N>_all.ipk`。權限直接寫進 tar header，Windows 與 Linux 結果相同。只需 Python 3 標準函式庫。 |
| `scripts/get-apk-tools.sh` | `APK="$(scripts/get-apk-tools.sh [DIR])"` | 從原始碼建置 apk-tools 3.0.5（OpenWrt 25.12 建套件用的版本），來源是 Alpine 的 GitHub 鏡像，tag 會比對 openwrt-25.12 `package/system/apk/Makefile` 固定的 commit；印出 `apk` 執行檔路徑。只支援 Linux（為 Ubuntu 撰寫，缺的工具與 fakeroot 用 apt-get 安裝）。預設目錄 `sdk/apk-tools-3.0.5`。 |
| `scripts/mkapk.sh` | `scripts/mkapk.sh [--release N] [--out DIR]`；`scripts/mkapk.sh [--release N] --stage-only DIR` | 由 `scripts/apkstage.py` 依 openwrt-25.12 `include/package-pack.mk` 準備檔案、`/lib/apk/packages/omesh.{list,conffiles,conffiles_static}`、post-install／post-upgrade／pre-deinstall 與 `apk mkpkg` 參數，再以 root 或 fakeroot 執行 `apk mkpkg`，並用 `apk adbdump` 讀回。建置需要 Linux、apk-tools 3（`$APK` 或 PATH 上的 `apk`）與 python3；`--stage-only` 只需 python3。 |
| `scripts/test-install.sh` | `docker run --rm -v "$PWD:/w" -w /w openwrt/rootfs:x86-64-24.10.8 sh scripts/test-install.sh OLD.ipk NEW.ipk`（25.12 用 `.apk`） | 在 OpenWrt rootfs 容器內：安裝 OLD（r1），檢查檔案、權限、conffile 登記、init script 已啟用；修改 `/etc/config/omesh`；升級到 NEW（r2），修改保留；`sysupgrade -l` 列出修改過的 conffile；ci-smoke plan；真正執行 `omesh apply`（真的 `uci commit` 與待確認標記）；移除套件，prerm 必須回復未確認的 apply。依賴套件從官方套件庫下載，需要網路。只在容器內執行（`/.dockerenv`），除非設 `OMESH_TEST_HERE=1`。 |

CI 中 rootfs 容器以 digest 固定（見 `ci.yml` 開頭）。

## 6. 主機端測試

```sh
SHELLCHECK=/path/to/shellcheck scripts/check.sh
```

需要：

- `shellcheck`：對 `net/`、`scripts/`、`tests/` 中所有非 `.py` 的 shell 檔執行 `shellcheck -s busybox`。
  `SHELLCHECK` 預設為 PATH 上的 `shellcheck`；設 `SHELLCHECK=skip` 可只跑測試（CI 不會這樣做）。
- `dash` 與 `sh`：測試預設在這兩個 shell 下各跑一次，找不到的會略過。`TEST_SHELLS` 可覆寫，例如 `TEST_SHELLS="dash busybox-ash"`
  （`busybox-ash` 表示 `busybox sh`，OpenWrt 用的 shell）；明確列出的 shell 找不到時會失敗。
- `python3`（3.6 以上）：測試用的假 `uci`（`tests/lib/fakeuci.py`）。`PYTHON` 可指定直譯器，否則自動找 `python3` 或 `python`。

只跑某幾個測試（`tests/run.sh` 接受測試檔路徑；`TEST_SHELL` 指定 shell，例如 `dash` 或 `'busybox sh'`）：

```sh
TEST_SHELL=dash tests/run.sh tests/cases/20_check.sh tests/cases/30_plan_golden.sh
```

測試檔在 `tests/cases/`：編號 `00`–`70` 測 omesh 本身（假 `uci` 的自我測試、CLI、`check` 的拒絕條件、`plan` 的標準輸出、
`apply` 的重複執行與 `remove`、rollback 與開機保護、備份、回復計時器、金鑰不外洩、init script），`80`–`93` 測打包
（Makefile、每個檔案都有安裝規則、prerm 行為、`mkipk.py`、CI smoke 的 plan、`mkapk.sh --stage-only`、各部分之間的約定）。

這些測試在暫存目錄（`$OMESH_ROOT`）中以假的 `uci`、`batctl`、`iw`、`wpa_supplicant` 等指令執行 omesh，
**只驗證 omesh 自身的邏輯**，不能代替實機測試（見 [hardware-test-plan.md](hardware-test-plan.md)）。完整跑一次在 Windows 的
Git Bash 上很慢（約 20 分鐘）。
