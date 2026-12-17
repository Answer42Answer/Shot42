#!/bin/bash
cd "$(dirname "$0")" || exit 1
./script/build_and_run.sh || { echo "构建或启动未完成，请查看上方日志。"; read -r; exit 1; }
