---
paths:
  - "scripts/**"
  - ".claude/hooks/**"
---

# シェルスクリプトの書き方

- 先頭は `#!/bin/bash`（または `#!/usr/bin/env bash`）。冒頭のコメントに、どこで実行するか（母艦PC／ラズパイ）と使い方を日本語で書く
- `scripts/` は `set -euo pipefail` を付ける（`.claude/hooks/` は、フックごとの方針がファイル冒頭に書いてあればそれに従う）
- macOS 標準の bash 3.2 でも動くように書く（連想配列・`${var,,}`・`wait -n` は使わない）。母艦PCが macOS のことがあるため
- 変数は `"$VAR"` とダブルクォートで囲む。必須の引数は `${1:?メッセージ}` で受ける
- 秘密鍵・証明書は `certs/` など gitignore 済みの場所にだけ作る
