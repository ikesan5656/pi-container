#!/bin/bash
# 母艦PC（macOS）で実行：ラズパイへのドライラン（--check --diff）だけを行う。反映はしない
# sudo パスワードはキーチェーンから scripts/keychain-become-pass.sh 経由で渡す
# 使い方: scripts/pi-check.sh
#         scripts/pi-check.sh --start-at-task "<タスク名>"
set -euo pipefail

usage() {
  echo "使い方: scripts/pi-check.sh [--start-at-task <タスク名>]" >&2
  exit 2
}

START_ARGS=()
if [ "$#" -eq 2 ] && [ "$1" = "--start-at-task" ] && [ -n "$2" ]; then
  START_ARGS=("--start-at-task=$2")
elif [ "$#" -ne 0 ]; then
  usage
fi

# shellcheck source=lib/pi-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/pi-common.sh"

exec ansible-playbook site.yml -i "$INVENTORY" --check --diff \
  --become-password-file "$PASS_SCRIPT" ${START_ARGS[@]+"${START_ARGS[@]}"}
