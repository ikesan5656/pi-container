#!/bin/bash
# 母艦PC（macOS）で実行：ラズパイの状態を、決まった読み取りコマンドだけで確認する
# sudo パスワードはキーチェーンから scripts/keychain-become-pass.sh 経由で渡す
# 使い方: scripts/pi-status.sh <サブコマンド>
#   ufw tailscale incus-list incus-profile incus-storage incus-config incus-trust incus-docker services sshd ports
# incus-docker は scripts/lib/pi-status-incus-docker.sh（固定の読み取り）をラズパイに送り、root で実行する
set -euo pipefail

usage() {
  echo "使い方: scripts/pi-status.sh <ufw|tailscale|incus-list|incus-profile|incus-storage|incus-config|incus-trust|incus-docker|services|sshd|ports>" >&2
  exit 2
}

[ "$#" -eq 1 ] || usage

MODULE=ansible.builtin.command
case "$1" in
  ufw) CMD="ufw status verbose" ;;
  tailscale) CMD="tailscale status" ;;
  incus-list) CMD="incus list" ;;
  incus-profile) CMD="incus profile show default" ;;
  incus-storage) CMD="incus storage list" ;;
  incus-config) CMD="incus config show" ;;
  incus-trust) CMD="incus config trust list" ;;
  # 引数は取らない。インスタンス名はラズパイ側で incus から取る（pi-common.sh が cd "$ROOT" するので相対パスで届く）
  incus-docker) MODULE=ansible.builtin.script; CMD="scripts/lib/pi-status-incus-docker.sh" ;;
  services) CMD="systemctl show --property=Id,LoadState,ActiveState,SubState ssh tailscaled incus ssh2incus unattended-upgrades" ;;
  sshd) CMD="/usr/sbin/sshd -T" ;;
  ports) CMD="ss -tlnup" ;;
  *) usage ;;
esac

# shellcheck source=lib/pi-common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/pi-common.sh"

exec ansible all -i "$INVENTORY" -m "$MODULE" -a "$CMD" \
  --become --become-password-file "$PASS_SCRIPT"
