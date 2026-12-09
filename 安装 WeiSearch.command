#!/bin/bash
root="$(cd "$(dirname "$0")" && pwd -P)" || exit 1
/bin/bash "$root/scripts/install.sh"
result=$?
if [[ $result != 0 && -t 0 ]]; then
  printf '\n安装未完成。按回车关闭窗口。'
  read -r _
fi
exit "$result"
