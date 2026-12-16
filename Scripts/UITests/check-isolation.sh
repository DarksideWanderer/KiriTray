#!/bin/zsh
# Live tests only. Read-only: never kill another app or reset its privacy grants.
set -eu
scope="${1:-all}"
case "$scope" in
  ibar) conflicts='iBar Pro|iBarPro|State|State Tool' ;;
  finder) conflicts='iRightMouse Pro|iRightMouse Pro Extension|KekaFinderIntegration|XAppTool' ;;
  capture) conflicts='iShot Pro|iShotProHelper' ;;
  windows) conflicts='iDock|iDockTool|iTab|FlyKey' ;;
  clipboard) conflicts='iCopy' ;;
  all) conflicts='iBar Pro|iBarPro|State|State Tool|iRightMouse Pro|iRightMouse Pro Extension|KekaFinderIntegration|XAppTool|iShot Pro|iShotProHelper|iDock|iDockTool|iTab|FlyKey|iCopy' ;;
  *) print -u2 'Usage: check-isolation.sh [all|ibar|finder|capture|windows|clipboard]'; exit 2 ;;
esac
processes="$(ps -axo pid=,comm=)"
blocked=0
if print -r -- "$processes" | grep -E "(/|[[:space:]]|[.])($conflicts)$"; then
    print -u2 '同类进程仍在运行，跳过真实桌面测试。'
    blocked=1
fi
if [[ "$scope" == finder || "$scope" == all ]]; then
    extensions="$(pluginkit -m -A -D -p com.apple.FinderSync)"
    if print -r -- "$extensions" | grep -E '^[+].*(cn\.better365\.|com\.aone\.keka\.KekaFinderIntegration)'; then
        print -u2 '同类 Finder 扩展仍获准加载，跳过真实 Finder 测试。'
        blocked=1
    fi
fi
if print -r -- "$processes" | grep -E '/(TAIO|KiriTray)\.app/Contents/MacOS/(TAIO|KiriTray)$'; then
    print -u2 '已有 KiriTray 或旧版 TAIO 正在运行，请勿将旧进程与待测包混用。'
    blocked=1
fi
exit "$blocked"
