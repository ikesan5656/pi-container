#!/bin/bash
# 母艦PCで実行：Incus WebUI 用のクライアント証明書を作り、ラズパイに登録する
# 使い方: ./scripts/make-ui-cert.sh pi@raspberrypi.local
set -euo pipefail

TARGET="${1:?接続先を指定してください（例: pi@raspberrypi.local）}"
DIR="$(cd "$(dirname "$0")/.." && pwd)/certs"
mkdir -p "$DIR"
cd "$DIR"

if [ ! -f incus-ui.crt ]; then
  openssl req -x509 -newkey rsa:4096 -sha384 -days 3650 -nodes \
    -keyout incus-ui.key -out incus-ui.crt -subj "/CN=incus-ui"
  openssl pkcs12 -export -inkey incus-ui.key -in incus-ui.crt -out incus-ui.pfx
fi

scp incus-ui.crt "$TARGET:/tmp/incus-ui.crt"
ssh "$TARGET" 'incus config trust add-certificate /tmp/incus-ui.crt && rm /tmp/incus-ui.crt'

echo "登録しました。$DIR/incus-ui.pfx をブラウザ（またはOSの証明書ストア）に読み込んでください。"
