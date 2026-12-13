#!/bin/bash
# 母艦PC用：pi-check.sh・pi-status.sh が source する共通の準備（単体では実行しない）
# 環境変数（ANSIBLE_*・GIT_* など）を消して PATH を固定し、ROOT・INVENTORY・PASS_SCRIPT を設定して、リポジトリのルートに移る
set -euo pipefail

# 環境変数で挙動（パスワードの渡し方・設定ファイル・読み込まれるコード・inventory の場所）を変えられないようにする
# （inventory の解決で git・cd を使うので、それより前に行う）
for v in $(compgen -e | grep '^ANSIBLE_' || true); do
  unset "$v"
done
unset BASH_ENV ENV PYTHONPATH CDPATH GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE
PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin
export PATH

ROOT="$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")/../.." >/dev/null && pwd -P)"
cd "$ROOT"

# inventory.yml は gitignore 対象。worktree でも常にメインのチェックアウトのものを使う
# （-i で渡すと、inventory の隣の group_vars/all.yml も読まれる）
COMMON_DIR="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
INVENTORY="$(dirname "${COMMON_DIR:-$ROOT/.git}")/inventory.yml"
if [ ! -f "$INVENTORY" ]; then
  echo "inventory.yml が見つかりません（探した場所: $INVENTORY）。inventory.example.yml をコピーして作ってください。" >&2
  exit 1
fi

if [ ! -x /usr/bin/security ]; then
  echo "macOS でのみ使えます。ドライランや状態の確認は、ansible-playbook を自分で実行してください。" >&2
  exit 1
fi

PASS_SCRIPT="$ROOT/scripts/keychain-become-pass.sh"

if ! command -v ansible-playbook >/dev/null 2>&1 || ! command -v ansible >/dev/null 2>&1; then
  echo "ansible が $PATH に見つかりません（Homebrew で導入してください）。" >&2
  exit 1
fi
