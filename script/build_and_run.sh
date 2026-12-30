#!/bin/zsh
set -eu
cd "$0:A:h/.."
app="$PWD/.build/Touken Validation.app"
exe="$app/Contents/MacOS/TokenPreview"
mode=${1:-run}
case "$mode" in
  run|--debug|--logs|--verify) ;;
  *) echo "用法  ./script/build_and_run.sh [--debug|--logs|--verify]";exit 2;;
esac
running() {
  for pid in $(pgrep -x TokenPreview || true); do
    if [[ "$(ps -p "$pid" -o comm=)" == "$exe" ]]; then return 0; fi
  done
  return 1
}
if running; then echo "请先退出本目录的验证版"; exit 1; fi
./build.sh "$PWD/.build"
if [[ "$mode" = --debug ]]; then exec lldb -- "$exe"; fi
open -n "$app"
case "$mode" in
  --verify)
    sleep 2
    running || { echo "未找到验证版进程"; exit 1; }
    echo "验证版进程正在运行" ;;
  --logs) exec /usr/bin/log stream --style compact --predicate "processImagePath == \"$exe\"" ;;
esac
