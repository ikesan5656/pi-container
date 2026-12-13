#!/bin/bash -p
# 母艦PC（macOS）で実行：キーチェーンから sudo（become）のパスワードを取り出し、標準出力にだけ出す
# 使い方: 直接は実行しない。scripts/pi-check.sh・scripts/pi-status.sh が --become-password-file に渡す
#   （ansible は、実行できるファイルならスクリプトとして実行し、標準出力をパスワードとして使う）
# 登録: security add-generic-password -s pi-container -a become -T /usr/bin/security -w
#   （-w を最後に値なしで付けると対話で聞かれ、履歴に残らない。更新は -U を足す）
set +x
set -euo pipefail

SECURITY=/usr/bin/security
SERVICE=pi-container
ACCOUNT=become

if [ ! -x "$SECURITY" ]; then
  echo "macOS でのみ使えます（$SECURITY がありません）。" >&2
  exit 1
fi

if ! secret="$("$SECURITY" find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w 2>/dev/null)"; then
  echo "キーチェーンに項目（サービス: $SERVICE／アカウント: $ACCOUNT）が見つからないか、読めませんでした。" >&2
  echo "登録: security add-generic-password -s $SERVICE -a $ACCOUNT -T /usr/bin/security -w" >&2
  exit 1
fi

printf '%s\n' "$secret"
