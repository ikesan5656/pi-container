#!/bin/bash
# 母艦PCで実行：Incus WebUI 用のクライアント証明書を作り、ラズパイに登録する
# 使い方: ./scripts/make-ui-cert.sh pi@raspberrypi.local
set -euo pipefail
umask 077

CRT=incus-ui.crt
KEY=incus-ui.key
PFX=incus-ui.pfx

# 作業用ディレクトリ。途中で止まっても certs/ に中途半端なファイルを残さない
WORK=""
cleanup() { if [ -n "$WORK" ]; then rm -rf "$WORK"; fi; }
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

TARGET="${1:?接続先を指定してください（例: pi@raspberrypi.local）}"
case "$TARGET" in
  -*)
    echo "接続先が - で始まっています: $TARGET" >&2
    exit 1
    ;;
esac

DIR="$(cd "$(dirname "$0")/.." && pwd)/certs"
mkdir -p "$DIR"
cd "$DIR"

# 既存の権限を絞る（新しく作るものは umask 077 で 0600 になる）
chmod 700 "$DIR"
for f in "$KEY" "$PFX"; do
  if [ -e "$f" ]; then chmod 600 "$f"; fi
done

# 証明書と秘密鍵を作る（.crt が完了の印。.crt があれば作り直さない）
if [ ! -s "$CRT" ] && [ -s "$PFX" ]; then
  echo "incus-ui.pfx だけが残っています。certs/ の incus-ui.* を消してから再実行してください" >&2
  exit 1
fi

if [ ! -s "$CRT" ]; then
  WORK="$(mktemp -d "$DIR/.work.XXXXXX")"
  openssl req -x509 -newkey rsa:4096 -sha384 -days 3650 -nodes \
    -keyout "$WORK/$KEY" -out "$WORK/$CRT" -subj "/CN=incus-ui"
  mv -f "$WORK/$KEY" "$KEY"
  mv -f "$WORK/$CRT" "$CRT"
fi

# .pfx がなければ作る（ブラウザ・キーチェーンに読み込む用）
if [ ! -s "$PFX" ]; then
  if [ ! -s "$KEY" ]; then
    echo "incus-ui.key がないため .pfx を作れません。certs/ の incus-ui.* を消して作り直してください（ラズパイに登録済みの古い証明書は incus config trust remove で消す）" >&2
    exit 1
  fi
  if [ -z "$WORK" ]; then
    WORK="$(mktemp -d "$DIR/.work.XXXXXX")"
  fi
  echo "これから .pfx のパスワードを 2 回聞かれます。ブラウザやキーチェーンに読み込むときに聞かれるので、控えておいてください（空にしないでください）。"
  openssl pkcs12 -export -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 \
    -name incus-ui -inkey "$KEY" -in "$CRT" -out "$WORK/$PFX"
  mv -f "$WORK/$PFX" "$PFX"
fi

# 証明書の指紋（SHA-256、小文字の16進64桁）
FP_LINE="$(openssl x509 -in "$CRT" -noout -fingerprint -sha256)"
FP="$(printf '%s' "${FP_LINE#*=}" | tr -d ':' | tr 'A-F' 'a-f')"
if [[ ! $FP =~ ^[0-9a-f]{64}$ ]]; then
  echo "証明書の指紋を取得できませんでした: $FP_LINE" >&2
  exit 1
fi

# ラズパイ側の処理。登録済みなら already を出して終わる。証明書は標準入力で受ける
REMOTE="$(
  cat <<'EOF'
if incus config trust show "$fp" >/dev/null 2>&1; then echo "already"; exit 0; fi
tmp=$(mktemp) || exit 1
trap 'rm -f "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cat > "$tmp"
incus config trust add-certificate --name incus-ui "$tmp"
EOF
)"

if ! out="$(ssh "$TARGET" "fp=$FP; $REMOTE" < "$CRT")"; then
  printf '%s\n' "$out"
  echo "ラズパイへの登録に失敗しました（ssh の接続、または incus config trust add-certificate）" >&2
  exit 1
fi
if [ -n "$out" ]; then
  printf '%s\n' "$out"
fi
if [ "$(printf '%s\n' "$out" | tail -n 1)" = "already" ]; then
  echo "登録済みのため登録を飛ばしました。"
else
  echo "登録しました。"
fi
echo "証明書の指紋: $FP"

echo "$DIR/$PFX をブラウザ（またはOSの証明書ストア）に読み込んでください。"
echo "  macOS: ダブルクリックしてキーチェーンに追加"
echo "  Firefox: 設定 → プライバシーとセキュリティ → 証明書を表示 → あなたの証明書 → インポート"
