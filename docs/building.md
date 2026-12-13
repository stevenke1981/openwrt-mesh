# 建置與測試

> 狀態：v0.1.0。**本專案從未在 OpenWrt SDK 中實際建置過，GitHub Actions CI 也從未執行過**（開發環境是 Windows，沒有 Docker／WSL）。
> 下面的 SDK 網址、容器標籤、feed 語法都已對照官方來源查核（見 [verified-facts.md](verified-facts.md)），
> 但整個流程尚未實際跑過一次。第一次建置時請記錄結果。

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

`scripts/build-sdk.sh` 會下載對應版本的 SDK、把本 repo 加為 feed 並編譯 omesh。參數、預設的 SDK 版本與輸出位置
以腳本開頭的說明為準。需要 Linux x86_64 主機（SDK 檔名中的 `Linux-x86_64`），以及 SDK 本身的建置相依工具。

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

# 加入本 repo 為 feed（見第 4 節）
cp feeds.conf.default feeds.conf
echo "src-link omesh /absolute/path/to/openwrt-mesh" >> feeds.conf

./scripts/feeds update -a
./scripts/feeds install -p omesh -f omesh
make defconfig
make package/omesh/compile V=s
```

產生的套件在 `bin/packages/<arch>/<feed 名稱>/` 底下（上例為 `bin/packages/x86_64/omesh/`）。

`feeds update -a` 也會更新 `routing` feed，`kmod-batman-adv`、`batctl-default` 就在那裡（24.10 與 25.12 都還在 routing feed，
不在 packages feed）。

## 3. CI（GitHub Actions）

`.github/workflows/` 中的工作流程使用 [openwrt/gh-action-sdk](https://github.com/openwrt/gh-action-sdk)。**尚未執行過。**

這個 action 的要點（查核自其 `action.yml`、`entrypoint.sh`、`Dockerfile`、`README.md`）：

- 是 composite action，參數用 **`env:`** 傳，不是 `with:`。常用：`ARCH`、`FEEDNAME`（預設 `action`）、`PACKAGES`、
  `V`、`INDEX`、`KEY_BUILD`（ipk 套件庫簽章）、`PRIVATE_KEY`（apk 套件庫簽章）、`NO_SHFMT_CHECK`。
- `ARCH` 決定容器 `ghcr.io/openwrt/sdk:<ARCH>`。固定版本的標籤例如 `x86_64-24.10.8`、`x86_64-25.12.6`
  （也有 `x86_64-24.10-SNAPSHOT`、`x86_64-openwrt-24.10` 等，追蹤的內容未確認，建議用固定版本）。
- repo 會被加成 `src-link $FEEDNAME /feed/`；有設 `PACKAGES` 時會跑 `make package/<p>/check`，並對 `files/*.init`
  做 `shfmt` 格式檢查。
- 輸出的 `bin/` 會搬到 `$ARTIFACTS_DIR/bin/`，套件在 `bin/packages/<arch>/<FEEDNAME>/`。

範例（示意；實際內容以 repo 中的 workflow 檔為準）：

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    strategy:
      matrix:
        arch: [x86_64-24.10.8, x86_64-25.12.6]
    steps:
      - uses: actions/checkout@v4
      - uses: openwrt/gh-action-sdk@main
        env:
          ARCH: ${{ matrix.arch }}
          FEEDNAME: omesh
          PACKAGES: omesh
```

若 workflow 有用 `actions/upload-artifact` 上傳 `bin/packages/...`，建好的 `.ipk`／`.apk` 就能從該次執行的 artifact 下載。

## 4. 把本 repo 加為 feed

OpenWrt 的 `scripts/feeds` 讀 `feeds.conf`（不存在時讀 `feeds.conf.default`），每行格式為
`src-<類型> <名稱> <網址或路徑>`。可用的類型包括：

```
# 本機目錄：以符號連結加入（路徑請用絕對路徑）
src-link omesh /absolute/path/to/openwrt-mesh

# Git repo，可加 ;<分支> 或 ^<commit>
src-git omesh https://github.com/<owner>/openwrt-mesh.git
src-git omesh https://github.com/<owner>/openwrt-mesh.git;main
```

`src-link` 在 `scripts/feeds` 中的實作是 `ln -s '<路徑>' './feeds/<名稱>'`，`src-git` 是 `git clone --depth 1`（有指定分支時加
`--branch`）。官方的 `feeds.conf.default` 就是用 `src-git packages https://git.openwrt.org/feed/packages.git;openwrt-24.10`
這種寫法。加入後：

```sh
./scripts/feeds update omesh
./scripts/feeds install -p omesh -f omesh
```

在完整的 OpenWrt 原始碼樹（buildroot）中也可以用同樣方式加入，然後在 `make menuconfig` 中把 `omesh` 選成 `<*>`
編進映像（這樣 sysupgrade 後套件仍在）。這個流程同樣尚未實際做過。

## 5. `scripts/mkipk.py`：只用於煙霧測試

`scripts/mkipk.py` 在沒有 SDK 的主機上，依 24.10 `scripts/ipkg-build` 的格式（外層是 gzip 壓縮的 GNU tar，內含
`debian-binary`、`data.tar.gz`、`control.tar.gz`）組出一個 `.ipk`，用來在開發時快速檢查檔案清單與權限。

**它不是發佈用的建置方式**：不經過 OpenWrt 的套件建置流程，不產生 `.apk`，也不保證與 SDK 產出的套件完全相同。
正式的套件一律用 SDK 或 CI 建置。用法見腳本本身的說明。

## 6. 主機端測試

```sh
SHELLCHECK=/path/to/shellcheck scripts/check.sh
```

需要：

- `shellcheck`：對 `net/`、`scripts/`、`tests/` 中所有非 `.py` 的 shell 檔執行 `shellcheck -s busybox`。
  `SHELLCHECK` 預設為 PATH 上的 `shellcheck`；設 `SHELLCHECK=skip` 可只跑測試（CI 不會這樣做）。
- `dash` 與 `sh`：測試預設在這兩個 shell 下各跑一次（`TEST_SHELLS` 可覆寫，例如 `TEST_SHELLS="dash"`）；找不到的 shell 會略過。
- `python3`（3.6 以上）：測試用的假 `uci`（`tests/lib/fakeuci.py`）。`PYTHON` 可指定直譯器，否則自動找 `python3` 或 `python`。

只跑某幾個測試：

```sh
TEST_SHELL=dash tests/run.sh tests/cases/01_cli_skeleton.sh
```

這些測試在暫存目錄（`$OMESH_ROOT`）中以假的 `uci`、`batctl`、`iw`、`wpa_supplicant` 等指令執行 omesh，
**只驗證 omesh 自身的邏輯**，不能代替實機測試（見 [hardware-test-plan.md](hardware-test-plan.md)）。
