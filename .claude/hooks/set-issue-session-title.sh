#!/usr/bin/env bash
# /issue のセッション名を「<番号>-<要約>」にする（Claude Code の UserPromptSubmit フック）
#
# 名前の決め方は 2 通り。名前ファイルのほうを先に処理する。
#
# 1. 名前ファイル: .claude/session-titles/<セッションID> に名前を 1 行書いておくと、
#    次のユーザー発言のときに、その先頭行をセッション名にしてファイルを消す
#    （スキルが番号と要約を決めた時点で作る）。
#    制御文字は空白にし、前後の空白を除き、100 文字までに切る。空ならファイルだけ消して 2. へ進む。
#    セッション ID が ^[A-Za-z0-9_-]{1,128}$ に合わないとき、名前ファイルか session-titles ディレクトリがシンボリックリンクのときは無視する。
#    毎回の発言で jq を起動しないよう、session-titles に通常ファイルがあるときだけ session_id を取り出す。
#    7 日（10080 分）より古いファイルは掃除する（失敗しても無視）。
# 2. /issue の引数: プロンプトが「/issue <引数>」のときだけ動く（/issue の直後が空白・改行のときに限る）。
#    最初の引数だけを見て、Issue 番号（12 / #12 / このリポジトリの Issue URL）なら
#    gh で Issue のタイトルを取得し、「<番号>-<タイトル>」（タイトルが空なら「<番号>」）を
#    sessionTitle として出す。要約が決まるまでの仮の名前で、あとで名前ファイルで置き換わる。
#    タイトル先頭の「[Feature]」のような接頭辞 1 つと直後の空白（半角・全角）は除く。
#
# 出力は stdout に sessionTitle を含む JSON を 1 行だけ。
# このフックはプロンプトの送信を止めてはいけないので、どんな失敗（gh / jq がない、
# 未認証、ネットワークエラー、存在しない番号、入力が JSON でないなど）でも
# 何も出力せず exit 0 で終える。そのため set -e / set -euo pipefail は使わず、
# 各コマンドの失敗を個別に判定して抜ける。
#
# macOS 標準の bash 3.2 でも動くように書く（連想配列・${var,,}・wait -n は使わない）。

# 対象リポジトリ（owner/name）。空なら、プロジェクトのディレクトリで gh repo view を実行して求める
# （そのぶん gh の呼び出しが 1 回増えるので、速くしたいときはここに直書きする）
REPO='ikesan5656/pi-container'
# 受け付ける URL: https://github.com/<REPO>/issues/<番号>
#   末尾の「/」、クエリ（?...）、アンカー（#...）は無視する。<REPO> 以外のリポジトリの URL は無視する
re_url='^https://github\.com/([^/]+/[^/]+)/issues/([1-9][0-9]{0,8})/?([?#].*)?$'
# 受け付ける番号: 12 / #12
re_num='^#?([1-9][0-9]{0,8})$'
# 「/issue」の直後が空白（改行を含む）のときの最初の引数
re_cmd='^/issue[[:space:]]+([^[:space:]]+)'

# gh の実行上限（秒）。REPO が空だと gh を 2 回呼ぶため、2 回分がフックの timeout（10 秒）に収まる値にする
GH_TIMEOUT=4

command -v jq >/dev/null 2>&1 || exit 0

# 指定秒数でコマンドを打ち切る（macOS には timeout コマンドが無いため bash だけで実装する）
# 見張り役のサブシェルは stdout / stderr を /dev/null に向ける。そうしないと $(...) が
# 見張り役の sleep の終了まで待ってしまい、毎回 secs 秒遅れる。
# 見張り役を止めるときは trap で sleep も片付ける。
# 打ち切るときは対象の直接の子プロセスも止める（孫以降は対象外）
run_with_timeout() {
  local secs="$1"
  shift
  "$@" &
  local pid=$!
  (
    # sleep より先に trap を設定する（間に TERM が届くと sleep だけが残るため）
    sp=""
    trap '[ -n "$sp" ] && kill "$sp" 2>/dev/null; exit 0' TERM
    sleep "$secs" &
    sp=$!
    wait "$sp"
    # 子プロセスが stdout を握ったまま残ると $(...) が終わらないため、先に子も止める
    pkill -TERM -P "$pid" 2>/dev/null
    kill -TERM "$pid" 2>/dev/null
  ) >/dev/null 2>&1 &
  local wd=$!
  wait "$pid"
  local rc=$?
  kill -TERM "$wd" 2>/dev/null
  wait "$wd" 2>/dev/null
  return "$rc"
}

input="$(cat)"

# 名前ファイルの処理（/issue の引数の処理より先に行う）
titles_dir=""
[ -n "$CLAUDE_PROJECT_DIR" ] && titles_dir="$CLAUDE_PROJECT_DIR/.claude/session-titles"
has_file=""
if [ -n "$titles_dir" ] && [ -d "$titles_dir" ] && [ ! -L "$titles_dir" ]; then
  for f in "$titles_dir"/*; do
    if [ -f "$f" ] && [ ! -L "$f" ]; then
      has_file=1
      break
    fi
  done
fi

if [ -n "$has_file" ]; then
  # 古いファイルの掃除（失敗しても無視）
  find "$titles_dir" -maxdepth 1 -type f -mmin +10080 -delete >/dev/null 2>&1

  sid="$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
  if [[ $sid =~ ^[A-Za-z0-9_-]{1,128}$ ]]; then
    tfile="$titles_dir/$sid"
    if [ -f "$tfile" ] && [ ! -L "$tfile" ]; then
      # 先頭行だけを読む（極端に長い行に備えて先に 4096 バイトで切る）
      st="$(head -c 4096 "$tfile" 2>/dev/null | head -n 1 | jq -Rr '
        gsub("[\\x01-\\x1f\\x7f]"; " ") | sub("^\\s+"; "") | sub("\\s+$"; "") | .[0:100]
      ' 2>/dev/null)"
      rm -f "$tfile" 2>/dev/null
      if [ -n "$st" ]; then
        jq -cn --arg t "$st" \
          '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", sessionTitle: $t}}' 2>/dev/null
        exit 0
      fi
    fi
  fi
fi

command -v gh >/dev/null 2>&1 || exit 0

# /issue を含まないプロンプトは jq を起動せずに抜ける
case "$input" in
  *'/issue'*) ;;
  *) exit 0 ;;
esac

prompt="$(jq -r '.prompt // empty' <<<"$input" 2>/dev/null)" || exit 0

[[ $prompt =~ $re_cmd ]] || exit 0
arg="${BASH_REMATCH[1]}"

num=""
url_repo=""
if [[ $arg =~ $re_num ]]; then
  num="${BASH_REMATCH[1]}"
elif [[ $arg =~ $re_url ]]; then
  url_repo="${BASH_REMATCH[1]}"
  num="${BASH_REMATCH[2]}"
fi
[ -n "$num" ] || exit 0

if [ -z "$REPO" ]; then
  [ -n "$CLAUDE_PROJECT_DIR" ] && { cd "$CLAUDE_PROJECT_DIR" 2>/dev/null || exit 0; }
  REPO="$(run_with_timeout "$GH_TIMEOUT" \
    env GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 \
    gh repo view --json nameWithOwner -q .nameWithOwner \
    2>/dev/null </dev/null)" || exit 0
  [ -n "$REPO" ] || exit 0
fi

# URL で指定されたときは、このリポジトリの Issue だけを受け付ける（大文字小文字は区別しない）
if [ -n "$url_repo" ]; then
  lower_url_repo="$(printf '%s' "$url_repo" | tr '[:upper:]' '[:lower:]')"
  lower_repo="$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')"
  [ "$lower_url_repo" = "$lower_repo" ] || exit 0
fi

issue_json="$(run_with_timeout "$GH_TIMEOUT" \
  env GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 \
  gh issue view "$num" -R "$REPO" --json title,url \
  2>/dev/null </dev/null)" || exit 0

# URL が /issues/<番号> で終わることを確かめる（PR 番号を指定したときの対策）
output="$(jq -c --arg n "$num" '
  select((.url | type) == "string" and (.url | endswith("/issues/" + $n)))
  | select((.title | type) == "string")
  | (.title | sub("^\\[[^\\]]*\\][\\s　]*"; "") | gsub("[\\x01-\\x1f\\x7f]"; " ") | sub("\\s+$"; "") | .[0:100]) as $t
  | {
      hookSpecificOutput: {
        hookEventName: "UserPromptSubmit",
        sessionTitle: (if $t == "" then "\($n)" else "\($n)-\($t)" end)
      }
    }
' <<<"$issue_json" 2>/dev/null)" || exit 0

[ -n "$output" ] || exit 0
printf '%s\n' "$output"
exit 0
