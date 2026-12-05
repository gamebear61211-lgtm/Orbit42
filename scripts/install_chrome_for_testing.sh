#!/bin/zsh
# 裝／更新衛星無頭瀏覽器用的 Chrome for Testing（12-05 Green Boss「有修了嗎」：無頭瀏覽器不再借用他的 Google Chrome.app）。
# 為什麼要另裝：Google Chrome.app 複製一份改 bundle id 行不通（子程序寫死找 com.google.Chrome 的 rendezvous，實測全掛），
#   只能用另外編好、有自己身分（com.google.chrome.for.testing）的版本。Orbit42 找到它就自動改用（Sources/Orbit42/ChromeApp.swift）。
# 裝到：~/Library/Application Support/Orbit42/ChromeForTesting/<版本>/chrome-mac-<arm64|x64>/Google Chrome for Testing.app
# 來源：Google 官方 https://googlechromelabs.github.io/chrome-for-testing/（Stable 頻道）
# 用法：scripts/install_chrome_for_testing.sh            裝 Stable 最新版（已經裝了就什麼都不做）
#       CFT_VERSION=158.0.8127.107 scripts/install_chrome_for_testing.sh   指定版本
#       DRY=1 scripts/install_chrome_for_testing.sh       只說會裝哪一版
# 舊版本：新版裝好、驗過才把舊的資料夾 mv 到 ~/.Trash（不用 rm）。
set -euo pipefail
ROOT="$HOME/Library/Application Support/Orbit42/ChromeForTesting"
NEED_MB=1200     # zip 約 150 MB＋解開約 450 MB，留餘裕
say() { echo "[cft] $*"; }

case "$(uname -m)" in arm64) PLAT=mac-arm64 ;; x86_64) PLAT=mac-x64 ;; *) say "不認得的 CPU $(uname -m)"; exit 1 ;; esac

VER="${CFT_VERSION:-}"
if [[ -z "$VER" ]]; then
  VER=$(curl -fsSL https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions.json \
        | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["channels"]["Stable"]["version"])')
fi
[[ "$VER" =~ '^[0-9]+(\.[0-9]+){3}$' ]] || { say "版本號怪怪的：$VER"; exit 1; }
DEST="$ROOT/$VER"
APP="$DEST/chrome-$PLAT/Google Chrome for Testing.app"
if [[ -x "$APP/Contents/MacOS/Google Chrome for Testing" ]]; then say "已經裝了 $VER：$APP"; exit 0; fi
URL="https://storage.googleapis.com/chrome-for-testing-public/$VER/$PLAT/chrome-$PLAT.zip"
say "要裝 Chrome for Testing $VER（$PLAT）← $URL"
[[ -n "${DRY:-}" ]] && exit 0

free_mb=$(df -m "$HOME" | awk 'NR==2{print $4}')
(( free_mb >= NEED_MB )) || { say "磁碟只剩 ${free_mb} MB，至少要 ${NEED_MB} MB，先清出空間再裝"; exit 1; }

mkdir -p "$ROOT"
TMP=$(mktemp -d "$ROOT/.dl.XXXXXX")
curl -fL --retry 2 -o "$TMP/cft.zip" "$URL"
ditto -x -k "$TMP/cft.zip" "$TMP/x"
NEW="$TMP/x/chrome-$PLAT/Google Chrome for Testing.app"
# 驗：bundle id 對、版本對、跑得起來。
# 不驗 codesign：Mac 版 CfT 官方本來就只有 ad-hoc（linker-signed、沒有 Team ID），codesign --verify 一定失敗（12-05 實測）；
# 來源可信度靠 https 從 storage.googleapis.com（Google 官方）下載。
id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$NEW/Contents/Info.plist")
[[ "$id" == com.google.chrome.for.testing ]] || { say "bundle id 是 $id，不對"; mv "$TMP" "$HOME/.Trash/cft-bad-$(date +%s)"; exit 1; }
got=$("$NEW/Contents/MacOS/Google Chrome for Testing" --version) || { say "跑不起來"; mv "$TMP" "$HOME/.Trash/cft-bad-$(date +%s)"; exit 1; }
[[ "$got" == *" $VER"* ]] || { say "版本是「$got」，不是 $VER"; mv "$TMP" "$HOME/.Trash/cft-bad-$(date +%s)"; exit 1; }
say "驗過：$got"

mkdir -p "$DEST"
mv "$TMP/x/chrome-$PLAT" "$DEST/"
mv "$TMP" "$HOME/.Trash/cft-dl-$(date +%s)"       # 下載的 zip
say "裝好了：$APP"
# 舊版本移到垃圾桶（Orbit42 永遠挑版本最新的那支；正在跑的舊版 macOS 會等它結束才真的放掉檔案）
for d in "$ROOT"/<->.<->.<->.<->(N/); do
  [[ "${d:t}" == "$VER" ]] && continue
  mv "$d" "$HOME/.Trash/ChromeForTesting-${d:t}-$(date +%s)" && say "舊版 ${d:t} 移到垃圾桶"
done
say "衛星網頁下次開無頭 Chrome 就會用它；第一次要在 Orbit42 選單「在衛星的 Chrome 登入 Google⋯」重新登入一次（設定檔分開：Orbit42/ChromeTesting）"
