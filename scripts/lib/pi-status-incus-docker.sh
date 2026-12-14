#!/bin/bash
# ラズパイで実行（scripts/pi-status.sh incus-docker が ansible.builtin.script で root として送って実行する。単体では使わない）
# インスタンスの種類・状態・Docker に関わる設定と、動いているコンテナ（特権コンテナを除く）の中の Docker の状態を読むだけ。書き込みはしない
# インスタンス名は incus から取る（引数は取らない）。値と中の出力は信用せず、決まった文字・形の行だけを通す
set -euo pipefail

clean() { tr -cd 'A-Za-z0-9._() -' | cut -c1-40; }
get() { incus config get --expanded "$1" "$2" </dev/null 2>/dev/null | clean; }

incus list --format csv --columns nts </dev/null | while IFS=, read -r name type status; do
  case "$name" in
    '' | -* | *[!A-Za-z0-9-]*) echo "skip: 想定外のインスタンス名"; continue ;;
  esac
  type="$(printf '%s' "$type" | clean)"
  status="$(printf '%s' "$status" | clean)"
  priv="$(get "$name" security.privileged)" || { echo "skip: $name の設定を読めないので中は読みません"; continue; }
  echo "== $name type=$type status=$status nesting=$(get "$name" security.nesting) privileged=$priv os=$(get "$name" image.os) variant=$(get "$name" image.variant)"
  case "$type" in CONTAINER*) ;; *) continue ;; esac
  [ "$status" = RUNNING ] || continue
  case "$priv" in
    [Tt][Rr][Uu][Ee] | 1 | [Yy][Ee][Ss] | [Oo][Nn]) echo "  skip: 特権コンテナなので中は読みません"; continue ;;
  esac
  # shellcheck disable=SC2016  # 中の $(...) はコンテナの中で展開させる
  timeout 30 incus exec "$name" -- sh -c '
    dpkg-query -W -f="pkg \${Package} \${db:Status-Abbrev}\n" "docker*" 2>/dev/null
    printf "enabled %s\n" "$(systemctl is-enabled docker.service 2>/dev/null)"
    printf "active %s\n" "$(systemctl is-active docker.service 2>/dev/null)"
    printf "dockergroup %s\n" "$(getent group docker | cut -d: -f4)"
    printf "cloudinit %s\n" "$(cloud-init status 2>/dev/null | sed -n "s/^status: //p")"
  ' </dev/null 2>/dev/null \
    | grep -E '^(pkg [a-z0-9.+-]{1,40} [a-zA-Z ]{0,3}|enabled [a-z-]{0,20}|active [a-z-]{0,20}|dockergroup [A-Za-z0-9_,.-]{0,200}|cloudinit [a-z ]{0,20})$' \
    | head -n 30 | sed 's/^/  /' || echo "  read: 失敗（incus exec が通らない、または想定の行がない）"
done
