# pi-container

Raspberry Pi（Raspberry Pi OS Lite 64-bit、Debian 13 trixie、arm64）を、Tailscale 経由でだけ入れる「自宅用VPS」にする Ansible 構成。Incus を入れ（WebUI は `incus_package` が `incus` のときだけ）、コンテナ（Pi 5 では VM も）を払い出せるようにする。母艦PCから SSH で流すので、ラズパイ側に Ansible 関連は何も入れない。

## Language Preference

常に日本語で返答してください。すべての応答、説明、コメントは日本語で行ってください。

## 概要

- Ansible（`ansible-core`）のプレイブック 1 本（`site.yml`）と 5 つのロール（`roles/`）、補助スクリプト（`scripts/`）からなる。アプリのビルドや依存パッケージのロックファイルはない
- 依存は `requirements.yml` の Ansible コレクション（`community.general`。ufw モジュールのため）だけ
- README・タスク名・コメントは日本語で書く。新しいタスク・コメントも日本語にする（`.ansible-lint` で `name[casing]` を外しているのはこのため）
- `ansible.cfg` で `inventory = inventory.yml`、`roles_path = roles` を設定している。`inventory.yml` と `group_vars/all.yml` は `.example` をコピーした各自の環境の値で、gitignore 対象。`certs/`（`scripts/make-ui-cert.sh` が作る）も gitignore 対象

## コマンド

エージェントやスキルは、lint・構文チェック・フォーマットをここに書いたコマンドで実行する。

| 用途                     | コマンド                                                                                      |
| ------------------------ | --------------------------------------------------------------------------------------------- |
| 依存パッケージの導入     | `ansible-galaxy collection install -r requirements.yml`                                       |
| 開発サーバー             | なし                                                                                          |
| lint（ファイル指定）     | `.yml`: `ansible-lint <ファイル>`／`.sh`: `bash -n <ファイル>`（`shellcheck` があれば `shellcheck <ファイル>` も） |
| 型チェック（構文チェック）| `ansible-playbook site.yml --syntax-check`                                                    |
| フォーマット確認         | `.yml`: `ansible-lint <ファイル>`（yaml の整形ルールを含む）／`.md`・`.j2`・`.sh`: なし       |
| フォーマット修正         | `.yml`: `ansible-lint --fix=all <ファイル>`／それ以外: なし                                   |
| テスト                   | ドライラン: `scripts/pi-check.sh`／状態の読み取り: `scripts/pi-status.sh <サブコマンド>`（macOS＋キーチェーン登録済みのとき。下を参照） |

コマンドはリポジトリのルートから実行する（`cd` すると `.claude/settings.json` の許可パターンに当たらず、毎回確認が出るため）。

lint とフォーマットは**変更したファイルだけ**を引数に渡し、リポジトリ全体には実行しない（以前からある違反まで直してしまわないため）。`ansible-lint` に `group_vars/all.example.yml` や `.j2` を渡すと誤判定することがあるので、出力が変更と関係ないときは報告だけにとどめる。

**エージェントが実機に対して実行してよいコマンド**（次の 2 つのラッパーだけ。`.claude/settings.json` の allow に入れてある。実行するのは ⑤ のメインで、`implementer` などのサブエージェントは実行しない）:

- `scripts/pi-check.sh`（`--start-at-task <タスク名>` だけ付けてよい）: `ansible-playbook site.yml --check --diff` を固定で実行するドライラン。実機に書き込まない（`check_mode: false` のタスクなどは check モードでも実行されるので、「うっかり反映しない」ための仕組みで、乗っ取られたエージェントに対する境界ではない）。④ でレビュー済みの差分にだけ流す
- `scripts/pi-status.sh <サブコマンド>`: 固定の読み取りコマンドを 1 つ実行する（`ufw`・`tailscale`・`incus-list`・`incus-profile`・`incus-storage`・`incus-config`・`incus-trust`・`incus-docker`・`services`・`sshd`・`ports`）。任意のコマンドは渡せない
- どちらも、sudo パスワードをラッパーの中だけで macOS のキーチェーンから取り出す（登録は README を参照）。macOS でない、またはキーチェーン未登録のときは失敗するので、従来どおりユーザーに `ansible-playbook site.yml --check --diff -K` を頼む。ユーザーが反映している最中は実行しない。詳しい理由は `docs/architecture.md` の「エージェントによる実機の確認」

**エージェントに実行させないコマンド**（ユーザーが自分で実行する。`.claude/settings.json` の deny にも入れてある）:

- `ansible-playbook site.yml -K`（反映）。実機のラズパイに接続し、sudo パスワードを要する。`--syntax-check` だけはエージェントが実行してよい
- `ansible-playbook` の直接の `--check`、`-K`・`--ask-become-pass`・`--become-password-file` などのパスワードの直接指定、`ANSIBLE_BECOME_*` の環境変数
- `scripts/keychain-become-pass.sh` の直接実行、`security`（キーチェーンの読み取り）
- 次のファイルの編集（`implementer` を含むエージェントは Edit・Write しない。`.claude/settings.json` の deny に入れる。必要ならユーザーに頼む）: `scripts/pi-check.sh`・`scripts/pi-status.sh`・`scripts/lib/`・`scripts/keychain-become-pass.sh`・`ansible.cfg`。`inventory.yml`・`group_vars/all.yml`・`group_vars/all.yaml`・`group_vars/all.json`・`group_vars/all`（拡張子なし）・`group_vars/all/`・`host_vars/` は、読み書きとも deny（`group_vars/all.example.yml` は対象外）。グループ名のファイル（`group_vars/<グループ名>.yml`）や play・ロールの vars にも接続変数を書かない（④ のレビューで見る）。確認を通すために、これらを書き換えない。なお、Bash の `sed` などで書き換える経路は設定では塞ぎきれない（`docs/architecture.md` の残る弱点を参照）
- `ansible <ホスト> ...`（アドホック実行）、`ansible-console`、`ansible-pull`、`ssh`・`scp`、`scripts/make-ui-cert.sh`（ラズパイに証明書を登録する）
- ラズパイ上の書き込み操作、および上の 2 つのラッパー以外でのラズパイ上のコマンド（`incus`・`tailscale`・`ufw` など）

一部だけ流したいときは `--start-at-task` を使うか、一時的に `site.yml` を削る（タグは使っていない）。Tailscale の認証キーは `TS_AUTHKEY=tskey-... ansible-playbook site.yml -K` のように環境変数だけで渡し、ファイルには書かない。

## ブランチ運用

開発の起点は `develop`（以下「起点ブランチ」）。作業ブランチは起点ブランチから切り、PR も起点ブランチ向けに出す（`gh pr create --base develop`）。デプロイの仕組みはなく、ユーザーが手元から `ansible-playbook` で反映する。

作業ブランチは、通常はメインのチェックアウトで `git switch -c` して作る（ユーザーが自分のエディタで差分を見られるようにするため）。作業ブランチは起点ブランチを最新（`git pull --ff-only`。失敗したらユーザーに聞く）にしてから切る（詳細は `/issue` スキルの ③ 手順 2）。ただし、実装ブランチを作るとき（Issue を使わない作業も同じ）に、このセッションがまだ何も変更していないのに、メインのチェックアウトが起点ブランチ以外のブランチにいる、または追跡済みファイルに未コミットの変更がある（判定の直前に `git status -sb` を実行して見る。会話の冒頭の gitStatus は開始時点のスナップショットなので使わない。未追跡ファイルは数えない）場合は、ほかのセッションが作業中とみなす。そのときはユーザーに聞かず、メインのチェックアウトには触れずに（`git switch`・`git stash` などをしない）、次の手順で worktree を作る。このセッションがすでに変更を加えている（要件定義・設計や、先に編集した分がある）ときは、その変更を持ったまま、メインで `git switch -c` する（起点ブランチへの切り替えはせず、メインが起点ブランチにいることを確かめて、その場で最新にしてから切る。起点ブランチにいないときはユーザーに聞く）。自分の変更か判断できないときだけ、ユーザーに聞く。どちらの方式でも、push は `git push -u origin <ブランチ名>` とブランチ名を明示する。

- `git fetch origin` → `git worktree add --no-track -b <ブランチ名> .claude/worktrees/<ディレクトリ名> origin/develop`（ディレクトリ名は、ブランチ名の `/` を `-` に置き換えたもの。`--no-track` を付けないと upstream が `origin/develop` になり、素の `git push` が `develop` に届くおそれがある）
- `EnterWorktree` の `path` に worktree を渡してセッションを移す（`name` 指定は使わない）→ 依存パッケージの導入（コレクションはユーザー単位で入るので、導入済みなら省いてよい）
- worktree には git 管理外の `inventory.yml`・`group_vars/all.yml`・`certs/` がない。エージェントの作業には不要（`.example` を使う）。`scripts/pi-check.sh`・`scripts/pi-status.sh` は、worktree の有無にかかわらず常にメインのチェックアウトの `inventory.yml`（とその隣の `group_vars/all.yml`）だけを使う。ユーザーが worktree から `ansible-playbook` を直接実行するときは、自分で用意してもらう
- worktree の中でも、コマンドはその worktree のルートから実行する。差分は、その worktree のフォルダをエディタの別ウィンドウで開けば見られる
- PR を作成したあとは、`ExitWorktree`（action: keep）でメインに戻り、`git worktree remove <パス>` で worktree を消す（ブランチは消さない）。失敗したとき（変更や未追跡ファイルが残っているなど）は `--force` を使わず、ユーザーに報告して確認する
- メインのチェックアウトで作業して PR を作成したあとは、`git switch develop` でメインを起点ブランチに戻す（作業ブランチに残すと、次のセッションが「ほかのセッションが作業中」と誤判定して worktree を作る）。切り替えられない・切り替えるべきでないときは、`git stash` や `--force` で回避せず、戻さずにユーザーに知らせる
- マージ後の作業ブランチは、リモートもローカルも消す。リモートは、GitHub のリポジトリ設定「Automatically delete head branches」で、PR のマージ時に自動で消す。ローカルのマージ済みブランチ（追跡先が `[gone]` で `origin/develop` にマージ済みのもの）は、次に作業ブランチを作るときに `git branch -d` で片付ける（詳細は `/issue` スキルの ③ 手順 2）

## サブエージェントの使い方

Issue 対応は `/issue` スキルの流れ（① 要件定義 `doc-reviewer` → ② 設計 `planner` → ③ 実装 `implementer`・`doc-writer` → ④ レビュー `code-reviewer`・`quality-checker`（セキュリティに関わるときは `security-reviewer` も） → ⑤ 動作確認 → PR 作成）に従う。新規 Issue は、ユーザーが要件を了承してから起票する。計画（①②）の終わりにユーザーの了承を取り（③以降は、問題がなければ聞かずに進む。下の段落を参照）、進捗は Issue の工程ごとのコメントと本文最上部のステータス欄に記録する。サブ Issue が完了として閉じられたり開き直されたりすると、GitHub Actions（`.github/workflows/update-parent-issue.yml`）が、親 Issue の本文のチェックリストで行末に子の番号だけが並ぶ項目を、すべて完了なら `[x]`、そうでなければ `[ ]` に合わせる。番号の書き方と注意点は `/issue` スキルの「B. 新規起票」を参照。

Issue 対応を含むすべての作業で、計画（Issue 対応では①要件定義・②設計）の区切りは、結果をユーザーに見せ、了承を取ってから次に進む。実装を始めたあとの「実装 → レビュー → 動作確認」（Issue 対応では③〜⑤）は、問題がなければ、結果の要約を表示してユーザーに聞かずに次の工程へ進む。「問題がない」とは、次のすべてを満たすことをいう（この定義はここだけに書き、`/issue` スキルはここを参照する）。

- サブエージェントの「ユーザーの判断が必要な点」が「なし」
- レビューの指摘が残っていない（工程内の指摘 → 修正 → 再確認で解消済み）
- lint・構文チェック・フォーマット確認が失敗していない（解消できない `quality-checker` の失敗がない）
- 設計・要件から外れていない（外れる実装をしていない）
- `doc-writer` の「実装と照らし合わせて確認が必要」な点が、④ の `doc-reviewer` で解消している（③→④ では止めず、`doc-reviewer` に渡す。④ でも解消できなければ止まる）
- 上記以外でも、決める点・懸念（実装できないという報告、② への差し戻しが要るときなど）がない

軽微と判断してレビューを省いたときは、省いた理由を要約に含めるだけで、聞かずに進む。決めなければいけない点や問題点があるときは、必ず止めてユーザーに確認する（選択が要るものは AskUserQuestion）。動作確認では、ユーザーにしかできない・ユーザーが必要な動作確認（反映、WebUI など UI での確認、実機での接続確認など）だけを頼み（ドライランと状態の読み取りは、メインが `scripts/pi-check.sh`・`scripts/pi-status.sh` で行う）、頼む確認がなければその旨を書く。実機の確認が「あり」の変更（定義は `/issue` スキルの ⑤ 手順 2）では、作業ブランチの反映（ユーザーが行う）を必須として頼み、反映後にメインが再確認してから PR を作る（失敗時の扱いなど詳細は `/issue` スキルの ⑤ を参照）。動作確認のあとのコミット・push・PR 作成の了承は、問題がなければ 1 回だけ取る（Issue 対応では⑤の了承が PR 作成の了承を兼ねる）。動作確認で問題や決める点があるときは、先に問題の扱いを確認し、片付いてから了承を取る。Issue の進捗記録は、止まらずに進むときも同じように行う。同じ工程の中の「指摘 → 修正依頼 → 再確認」の繰り返しは、了承なしで進めてよい。

サブエージェントは、報告を要点のみにし、最後に「ユーザーの判断が必要な点」の見出しを設けて書く（`quality-checker` は対象外）。対象は次のもの。各項目に選択肢・推奨案・理由を短く添え、簡潔さより優先して省略しない。なければ「なし」と書く。

- 複数案があり選択が必要なもの
- 要件・設計にない判断や、要件・設計から外れるもの
- 既存の挙動や設計方針に影響するもの
- データの削除・移行を伴うもの、外部への公開範囲や権限を広げるもの、課金が発生しうるもの
- SSH・ufw・Tailscale の設定を変え、反映するとラズパイに入れなくなるおそれがあるもの（ロックアウト）
- 既に反映済みのラズパイで、再実行したときに既存のインスタンス・ストレージ・プロファイルを作り直す・上書きするもの
- 新しい外部の取得元（apt リポジトリ、ダウンロードする URL・スクリプト）や署名鍵を足すもの

メインは、この項目に「なし」以外があれば、次の工程や再依頼に進む前に止めて、項目を削らず、選択肢・推奨案・理由を保ったままユーザーに提示する（「なし」なら止まらない）。選択が必要なものは AskUserQuestion で示す（`/issue` スキルの「判断が必要なとき」と同じ形）。

ドキュメント（`*.md`、`docs/`、`.claude/` 配下など）の作成・更新は、メインや `implementer` では行わず `doc-writer` に任せる。コード（`site.yml`・`roles/`・`group_vars/*.example.yml`・`inventory.example.yml`・`scripts/` など。ただし、上の deny のファイル（`scripts/pi-check.sh`・`scripts/pi-status.sh`・`scripts/lib/`・`scripts/keychain-become-pass.sh`・`ansible.cfg`）を除く。これらは変更案を報告し、ユーザーが手で直す。Bash の `sed` などで回避しない）の変更もあるときは、`implementer` と `doc-writer` を**並行して**起動する。

`implementer`・`doc-writer` の作業が終わったら、`code-reviewer` と `quality-checker` を**並行して**起動し、両方が報告した変更ファイルの一覧を渡す。ドキュメントを変更していれば、`doc-reviewer` も同時に必ず起動する。変更が、次のどれかに触れるときは、`security-reviewer` も同時に起動する（迷ったら起動する。観点は `.claude/agents/security-reviewer.md`）。ドキュメントだけを変更したときも、フォーマットを確認・修正するため `quality-checker` を起動する（`code-reviewer` は、コードを変更していなければ起動しない）。

- SSH（`roles/base/`、sshd の設定・`authorized_keys` の確認）、ファイアウォール（`roles/firewall/`）、Tailscale（`roles/tailscale/`）
- apt リポジトリ・署名鍵・外部からのダウンロード（`roles/incus/` の Zabbly、`roles/tailscale/` のインストールスクリプト、`roles/ssh2incus/` の `.deb`）
- Incus の公開範囲・認証（`incus_https_address`、trust 証明書、`scripts/make-ui-cert.sh`）、インスタンスの cloud-init（ユーザー・鍵・sudo）
- 公開範囲・接続元に関わる変数（`ssh_allow_cidrs`、`ufw_extra_rules`、ポート、`admin_user`、`tailscale_authkey` など）の追加・既定値の変更
- ラズパイへの接続・become パスワードを扱うもの（`scripts/keychain-become-pass.sh`・`scripts/pi-*.sh`・`scripts/lib/`）
- Secrets・トークン・環境変数（`TS_AUTHKEY` など）、`no_log` の付け外し
- CI（`.github/workflows/`）、`.claude/settings*.json`・`.claude/hooks/`、依存（`requirements.yml`）の追加・更新

`quality-checker` はフォーマット修正のコマンドでファイルを書き換えることがあり、並行して動くレビューは整形前の内容を見ている。そのため、メインは、`quality-checker` を起動するたびに（修正後の再確認も含む）、その前に変更ファイルを `git add <ファイル>` でステージし直す（ファイルを個別に指定し、`-A`・`.` は使わない。ステージはコミットではないので、事前の許可は要らない）。整形のあとに `git diff`（ステージしていない分）を見れば、整形だけの差分になる。整形で書き換わったファイルの再レビューの要否は、軽微な修正の基準に従う。

- いずれかで指摘があれば、コードの指摘は `implementer`、ドキュメントの指摘は `doc-writer` に修正を依頼し（`security-reviewer` の指摘も同じ分け方。複数あれば並行して）、修正後に起動したエージェントすべてにもう一度確認させる（`quality-checker` の前には、上のとおり変更ファイルをステージし直す。軽微な修正なら再レビューを省ける。細かい条件は `.claude/skills/issue/SKILL.md` の④に従う）
- 指摘がなくなったら、lint とフォーマット確認を実行し、レビュー結果・チェック結果と、ユーザーがラズパイで確認すべき箇所を報告する

軽微な修正なら、レビュー（`code-reviewer`・`doc-reviewer`・`security-reviewer`）だけを省いてよい（`security-reviewer` を起動する変更のうち、挙動・設定・権限に関わるものは、下のとおり軽微として扱わない）。lint・構文チェック・フォーマットなどの機械的な確認は省かない。省くときは、軽微と判断した理由を要約に含めてユーザーに伝える（了承は要らない）。迷ったら軽微として扱わない。

- 軽微とするもの（次のどれかで、下の「含めないもの」に当たらないもの）: 誤字・脱字・文言・コメント・タスク名の修正／レビューの指摘を、指摘の修正案どおりに直しただけの修正（再レビューを省く）／挙動を変えない数行程度の変更（1 ファイル内で完結する register 変数名の変更、整形など）
- 軽微に含めないもの（必ずレビューする）: 設定・権限・フック（`.claude/settings*.json`、`.claude/hooks/`）とエージェントやスキルの定義（`.claude/agents/`、`.claude/skills/`）の変更（誤字の修正や、指摘を修正案どおりに直した修正も含む）、CLAUDE.md・`.claude/rules/`・`docs/architecture.md` の方針の変更、CI（`.github/workflows/`）の変更、`security-reviewer` を起動する変更のうち、挙動・設定・権限に関わるもの（誤字・コメント・文言の修正と、指摘を修正案どおりに直しただけの修正は軽微として、`security-reviewer` を含む再レビューを省ける。ただし、上に挙げた設定・権限・フック、エージェント・スキル定義、CI の変更は除く。これらは誤字や修正案どおりの修正でも軽微にしない）、`site.yml` のロールの順番の変更、設計や挙動に関わる変更
- 例外: `quality-checker` のフォーマット修正で書き換わっただけで、メインが、`quality-checker` の前にステージし直したあとの `git diff`（ステージしていない分）で整形だけの差分と確かめたものは、`.claude/` 配下・`.github/workflows/` のファイルを含め、再レビューを省ける

## アーキテクチャ

- 入口は `site.yml`。ロールを `base` → `tailscale` → `incus` → `ssh2incus` → `firewall` の順に適用する
- `roles/<名前>/{tasks,handlers,templates}/`。ロールに `defaults/` は置かない
- `group_vars/all.example.yml`: すべての変数の定義と既定値（日本語のコメント付き）
- `scripts/make-ui-cert.sh <user@host>`: 母艦PCで実行し、WebUI・API 用のクライアント証明書を `certs/` に作り、ラズパイで `incus config trust add-certificate` で登録する
- `scripts/pi-check.sh`・`scripts/pi-status.sh`・`scripts/keychain-become-pass.sh`（共通処理は `scripts/lib/pi-common.sh`）: エージェントが実機を確認するためのラッパー。`pi-check.sh` は `--check --diff` 固定のドライラン、`pi-status.sh` は固定の読み取りコマンドを 1 つ実行する。`keychain-become-pass.sh` は sudo パスワードをキーチェーンから取り出して stdout に出すだけで、2 つのラッパーが `--become-password-file` に渡す（直接は実行しない）
- `scripts/lib/pi-status-incus-docker.sh`: `pi-status.sh incus-docker` が `ansible.builtin.script` でラズパイに送り、root で実行する固定の読み取り（全インスタンスを列挙し、動いているコンテナ（VM と特権コンテナを除く）の中で実行する。`docker: true` かどうかは見ない。特権コンテナは `==` の行と skip の行だけ出す。引数なし）

設計の詳しい説明、各方針の理由は `docs/architecture.md` にある。設計に関わる変更をするときは先に読むこと。

### 設計方針

- **`firewall` は最後**: ufw は、許可すべきもの（Tailscale・Incus・ssh2incus）がそろってから有効にする。`site.yml` の順番を変えない
- **変数は `group_vars/all.example.yml` にだけ置く**: 変数を足すときはそこに日本語のコメント付きで足し、ユーザーが設定するものなら README にも書く。ユーザーが設定しない定数（例: `incus_docker_packages`）は、ロールの先頭付近（入力の assert のあと）の `set_fact`（`roles/incus/tasks/main.yml`）に置いてよい。ロールどうしは互いの変数を参照してよい（例: `firewall` は `incus_https_address` から WebUI のポートを取り出し、`ssh2incus_port` を使う）
- **ロックアウトを防ぐ**: `base` は、`admin_user` の `authorized_keys` が空でないことを assert してから、パスワードを無効にして `AllowUsers` を設定する sshd の drop-in（`sshd_config.d/00-hardening.conf`、`sshd -t` で検証）を置く。`firewall` は 22・WebUI・ssh2incus を `tailscale0` でだけ許可し、LAN からの予備として `ssh_allow_cidrs` からの SSH を許可する。さらに、`base` は sshd の設定を置く前に接続ユーザーが `admin_user` と一致するかを、`firewall` は ufw を有効にする前に、接続先ポートが 22 で、かつ接続元 IP が IPv4 の `ssh_allow_cidrs` に入るか、接続先 IP が `tailscale0` のアドレスと一致する（Tailscale 経由）かを確かめ、外れていれば中止する（ほかの IPv6 や接続元が取れないときも中止）（`ssh_lockout_check: false` で飛ばせる）。SSH・ファイアウォールの挙動を変えるときは、これらの守りを保つ。ただし、`ufw_extra_rules` にユーザーが書いたルールは、この方針（`tailscale0` だけ＋`ssh_allow_cidrs`）の例外で、ロックアウトの確認には使わない
- **管理外の受信の許可ルールは警告する（消さない）**: `firewall` は、ufw を有効にする前に読み直した `ufw show added` と、プレイブックが入れるルール（固定のルールと `ufw_extra_rules`）を `ufw show added` と同じ書式に直したものを比べ、管理外の `allow`・`limit` の受信のルールを、消すコマンド（`sudo ufw delete ...`）付きの debug で警告する。自動では消さず、中止もしない。残すルールは変数 `ufw_extra_rules`（既定は空。書けるのは `allow`・`limit`。書き方の誤りは `roles/firewall/tasks/extra_rules_validate.yml` の assert で、`base` と `firewall` の先頭で止める。`interface` は `port` と一緒にだけ書ける）に書かせる。詳細は `docs/architecture.md` の「管理外の受信の許可ルール」
- **コンテナへの転送**: `incusbr0` への転送は `tailscale0` からだけ許可する。入口を限らない古いルール（`ufw route allow out on incusbr0`）は、`ufw show added` で見てから消す（`tailscale_advertise_incus_subnet` に関係なく行う）。戻りの通信は ufw の before.rules の conntrack で通す。Incus のファイアウォールドライバが nftables であることを確かめ、外れていれば中止する（xtables だと FORWARD の先頭で `incusbr0` が通り、ufw で止められない）。さらに、`iptables -S FORWARD`・`ip6tables -S FORWARD` に `incusbr0` への無条件の ACCEPT がないことも確かめ、あれば中止する。サブネットの Tailscale での広告は、`tailscale_advertise_incus_subnet` が true のとき、ufw を有効にしたあとの `firewall` の末尾で行う
- **check モードで動く**: `--check --diff` が手順の前提なので、状態を読むだけのコマンドは `check_mode: false` ＋ `changed_when: false` にし、check モードでは存在しないもの（入れたパッケージ・取得した `.deb`）に依存する手順は `when: not ansible_check_mode` で守る。check モードで skipping になる作成・更新は、check モードだけ動く debug で changed として見せる
- **`command` は状態を見てから実行する（冪等性）**: `incus storage show default` で `incus admin init --preseed` の要否を決める／default プロファイルの今の `cloud-init.vendor-data` と `vendor-data.yml.j2` の描画結果を比べてから設定する／`incus list` で既存のインスタンス名を見て、`incus_instances` のうちまだないものだけ作る／`tailscale status --json` の `BackendState` で `tailscale up` の要否を決める（広告の前にも `firewall` で読み直し、ログイン済みのときだけ広告する）／`tailscale debug prefs` の `AdvertiseRoutes` を読んで、`incusbr0` のサブネットがなければ（既存のルートとの和集合で）`tailscale set` を実行する／`ufw show added` に古いルール `ufw route allow out on incusbr0` の行があるときだけ delete する／Tailscale のインストールは `/usr/bin/tailscale` の有無で判定する／`docker: true` の既存のコンテナは、中の状態（パッケージ・`docker.service`・`docker` グループ）を `incus exec` で読み、足りないものだけを直す（2 回目は changed 0。check モードでは changed の debug で予定を見せる）
- **`incus` ロール**: 署名鍵を取得して指紋（assert に直書き）を確かめ、一致したときだけ鍵を置いて Zabbly の apt リポジトリを足し、`incus_package`（`incus-base` はコンテナのみ、`incus` は VM も）を入れ、`incus` のときだけ `incus-ui-canonical` も入れる（WebUI は `incus` 本体に依存するため）。default プロファイルの cloud-init vendor-data（`instance_*` の値でユーザー・SSH 鍵・タイムゾーン・ロケール）が効くのは `images:.../cloud` のイメージだけ。同じ vendor-data で `openssh-server` も入れ、sshd の drop-in で鍵認証だけにする（docker の user-data にも `packages` を重ねる）。最後に、`incus_instances`（既定は空）にあってまだないものだけを `incus launch` で作り、既存には触れない（作り直し・設定変更・起動・削除をしない）。`docker: true` の新規インスタンスだけに、user-data で Debian 公式の `docker.io`・`docker-compose` を入れ、container には `security.nesting=true` を付ける。作成後の Docker の管理（`instances_docker.yml`）は、`docker: true` の既存のコンテナの中身だけをそろえる例外（config は変えず、起動もしない）：ラズパイ上の root の `incus exec <名前> -- ...`（`command` の argv）で、足りないパッケージ（`incus_docker_packages`）・`docker.service`・`docker` グループだけを直す。VM、Running 以外、`image.variant` が cloud でない・`image.os` が debian でない、`security.nesting` が true でない、`security.privileged` が true 相当、一覧の取得失敗・中の読み取り失敗（タイムアウトを含む）・cloud-init が running・not started のものは、警告して飛ばす。この回に作ったものは cloud-init の apt と取り合うので次の回から。失敗は `ignore_errors` で警告にして続け（`firewall` まで進めるため）、最後にまとめて警告する。`docker: true` を外しても Docker は消さず、`docker.service` が mask されていれば unmask せず、有効化・起動だけしないで警告する（パッケージ・グループはそろえる）。ロケールは vendor-data の `write_files` で `/etc/locale.gen` に追記して生成する（Debian の locale-gen は引数を無視するため）。入力の検証（`incus_instances`・`locale`・`timezone`・`instance_user`・`instance_ssh_keys`。`instance_ssh_keys` のパス（`.pub`）は母艦PCで読む。`config` の自分の `cloud-init.user-data`（`#cloud-config` で始まるもの）の行頭の `write_files`・`ssh_pwauth` と、`config` の `cloud-init.vendor-data`・`user.user-data`・`user.vendor-data` も止める）は先頭（Zabbly の鍵の取得より前）で assert する
- **`ssh2incus` ロール**: `ssh2incus_deb_url` が空なら丸ごと飛ばす
- **ラズパイ本体に Docker を入れない**: iptables を自分で書き、ufw を通らずにポートが届くため。コンテナは Incus のインスタンスの中で動かす（理由は `docs/architecture.md`）
- **sudo はパスワード必須**: `base` が、`/etc/sudoers.d/` の `admin_user` の NOPASSWD の行だけを消す（行だけを消し、ほかのユーザーの行と `/etc/sudoers` 本体は書き換えない）。外す前に、パスワードの状態・`sudo` グループ・`-K` のパスワード（su で確認）を確かめ、本体やグループ指定など自動で直すと危ない NOPASSWD があれば中止する。外したあとに、root で `sudo -n -l -U <admin_user>` の出力に `NOPASSWD`・`!authenticate`・`exempt_group` が残っていないことと、`admin_user` として実際に `sudo -k -n true` を試してパスワードを求められることも確かめる。変数での切り替えはなく、反映は初回から `-K` が必須。下の「秘密の値はファイルに書かない」の `NOPASSWD` にしない方針と同じ向き
- **秘密の値はファイルに書かない**: `tailscale_authkey` は `lookup('env', 'TS_AUTHKEY')` で読み、使うタスクには `no_log: true` を付ける。sudo パスワードもファイルに書かず、キーチェーンからラッパーの中だけで `--become-password-file` に渡す（`ansible.cfg` には書かず、`NOPASSWD` にもしない）

### 現状と方針の差

移行前の暫定実装で、設計方針と食い違うものを挙げる。ほかに見つけたり、やむを得ず加えたりしたときはここに書く。既存の挙動を保つタスクであればそのまま使ってよいが、新しいコードでは同じ書き方を広げないこと。

- 現在、食い違うものはない。
