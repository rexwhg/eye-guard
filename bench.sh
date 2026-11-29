#!/bin/bash
# 实测运行中的 EyeGuard 的 CPU / 内存 / 能耗（静置采样，可复现）
set -euo pipefail
PID=$(pgrep -f 'EyeGuard.app/Contents/MacOS/EyeGuard' | head -1)
if [ -z "${PID:-}" ]; then
  echo "EyeGuard 没在跑：先 open dist/EyeGuard.app" >&2
  exit 1
fi
echo "PID $PID · 静置采样 30 秒（每 2 秒一次）…"
top -l 16 -s 2 -pid "$PID" -stats pid,cpu,mem,power 2>/dev/null \
  | awk -v pid="$PID" '$1==pid {printf "  cpu %-5s mem %-6s power %-5s\n", $2, $3, $4}'
ps -o rss= -p "$PID" | awk '{printf "RSS %.1f MB · ", $1/1024}'
printf "线程 %s\n" "$(ps -M -p "$PID" | tail -n +2 | wc -l | tr -d ' ')"
printf "对照：Chrome/Electron 类同功能 App 通常 100-300 MB RSS、0.5-3%% CPU\n"
