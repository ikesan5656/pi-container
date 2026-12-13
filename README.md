# pi-vm

Raspberry Pi を、Tailscale 経由でだけ入れる「自宅用VPS」にする Ansible 構成です。
[Incus](https://linuxcontainers.org/incus/) の WebUI からコンテナ（対応機種では VM も）を払い出せます。

母艦PCからSSHで設定を流すので、ラズパイ側に Ansible は不要です。

## 構成

| ロール | 内容 |
|---|---|
| base | セキュリティ更新の自動適用、SSH強化（鍵認証のみ・root禁止） |
| tailscale | Tailscale のインストールとログイン |
| incus | Zabbly リポジトリから Incus + WebUI、初期化、cloud-init 付き default プロファイル |
| ssh2incus | インスタンスへ直接SSHで入るためのツール（任意） |
| firewall | ufw：SSH / WebUI / ssh2incus は Tailscale 経由のみ許可 |

## 前提

- Raspberry Pi OS Lite (64-bit)、Debian 13 (trixie) ベース
- Raspberry Pi Imager で、ホスト名・ユーザー・**SSH（公開鍵認証）** を設定済み
- 母艦PCに Ansible（`brew install ansible`。Homebrew がなければ `pip install ansible-core`）

| 機種 | `incus_package` |
|---|---|
| Pi 3B+ / 4（メモリ少なめ） | `incus-base`（コンテナのみ） |
| Pi 5（8GB以上） | `incus`（VM も可） |

## 使い方（母艦PC）

```bash
git clone https://github.com/<you>/pi-vm.git && cd pi-vm
ansible-galaxy collection install -r requirements.yml

cp inventory.example.yml inventory.yml
cp group_vars/all.example.yml group_vars/all.yml
# ↑ 2つを自分の環境に合わせて編集

ansible-playbook site.yml --check --diff -K   # 変更内容の確認だけ
ansible-playbook site.yml -K                  # 反映（-K は sudo パスワード）
```

Tailscale の認証キーを使う場合は、`TS_AUTHKEY=tskey-... ansible-playbook site.yml -K` のように環境変数で渡します（ファイルには書きません）。

### sudo パスワードをキーチェーンに登録する（任意）

`scripts/pi-check.sh`（ドライラン）と `scripts/pi-status.sh`（状態の読み取り）は、macOS のキーチェーンに登録した sudo パスワードを使います。Claude Code に実機の確認をさせるときに必要で、自分で使うだけなら不要です。

```bash
security add-generic-password -s pi-container -a become -T /usr/bin/security -w
```

`-w` を最後に値なしで付けると、パスワードを対話で聞かれ、シェルの履歴に残りません。登録し直すときは `-U` を足します。項目名（サービス `pi-container`、アカウント `become`）は固定です。Ansible は、パスワードを取り出すスクリプトの出力から末尾の改行だけを取り除きます（前後のスペースはそのままパスワードの一部になります）。`-T /usr/bin/security` 付きで作った項目は、確認ダイアログなしで読めます。ダイアログが出るのは、キーチェーンがロック中のときと、`-T` なしで作った項目のときです。ロック中ならロックを解除し、`-T` なしで作ったなら、「常に許可」を選ぶか、`-U` を付けて登録し直します。

前提として、`admin_user` の sudo がパスワード必須である必要があります。Raspberry Pi OS の既定では、`/etc/sudoers.d/010_pi-nopasswd` などで NOPASSWD になっていることがあるので、先に外してください。ラズパイで `sudo -k; sudo -n true` を実行して失敗すれば、パスワード必須です。

ラッパーは、呼び出し元の `ANSIBLE_*` 環境変数を無視します（自分で `ANSIBLE_SSH_ARGS` などを設定していても、ラッパーでは効きません）。

```bash
scripts/pi-check.sh                  # ドライラン（--check --diff 固定）
scripts/pi-status.sh ufw             # 状態の読み取り（サブコマンドは scripts/pi-status.sh の usage を参照）
```

引数は固定で、不正な引数は usage を出して終了コード 2 で止まります。`scripts/pi-status.sh services` は各ユニットの状態を表示し、止まっているユニットがあっても失敗にはなりません。出力は `Id=`・`LoadState=`・`ActiveState=`・`SubState=` のブロックがユニットごとに出ます。入っていないユニットは `LoadState=not-found` と出るので、「止まっている」と「ない」を区別できます（ssh2incus を使わない構成では `not-found` になります）。キーチェーンから取り出せないときは、`scripts/keychain-become-pass.sh` の日本語のエラーメッセージ（登録コマンド）が Ansible のエラー文に含まれます。

## 反映後に手作業でやること

1. **Tailscale**：認証キーを使わなかった場合はラズパイで `sudo tailscale up` を実行します。そのあと管理画面で、このマシンの「Disable key expiry」を選びます
2. **WebUI の証明書**：母艦PCで `./scripts/make-ui-cert.sh pi@<ラズパイ>` を実行し、できた `certs/incus-ui.pfx` をブラウザに読み込みます（詳細は下）
3. **以降の作業は Tailscale 経由で**：`inventory.yml` の `ansible_host` を Tailscale のホスト名に変えます

WebUI は `https://<ラズパイのTailscale名>:8443` で開けます。

### WebUI の証明書

スクリプトは `certs/` に証明書（`incus-ui.crt`）・秘密鍵（`incus-ui.key`）・ブラウザ用の `incus-ui.pfx` を作り、証明書をラズパイの Incus に登録します。ラズパイへは ssh 1 回で送ります（接続先が `-` で始まると中止します）。

- **パスワード**：`.pfx` を守るためのもので、作成時に確認入力のため 2 回聞かれ、ブラウザや macOS に読み込むときにも聞かれます。控えておき、空にしないでください
- **読み込み方**：macOS は `.pfx` をダブルクリックしてログインキーチェーンに入れます（Safari・Chrome が使います）。Firefox は 設定 → プライバシーとセキュリティ → 証明書を表示 → あなたの証明書 → インポート
- **再実行**：`.pfx` だけ消して再実行すると、既存の証明書と鍵から `.pfx` だけ作り直します。証明書がラズパイに登録済みなら登録は飛ばします。途中で止めても、再実行すれば復旧できます（`.key` だけ残ることがありますが、再実行で作り直します）
- **証明書ごと作り直す**：`certs/incus-ui.*` を消して再実行します。作り直すと同じ名前 `incus-ui` の項目が並ぶので、ラズパイで `incus config trust list` の指紋（先頭 12 桁）で見分け、今の証明書と違う方を `incus config trust remove <指紋>` で消します（以前のスクリプトで登録したものは `incus-ui.crt` という名前のことがあります）。今の証明書の指紋は、スクリプトの最後に表示される「証明書の指紋」か、`openssl x509 -in certs/incus-ui.crt -noout -fingerprint -sha256` で確かめます（コロン区切り・大文字で出ることがあるので、trust list の小文字と見比べます）。新しい方を消すと古い方が残るので、取り違えないでください
- **壊れた状態**：`.crt` がなく `.pfx` がある、または `.crt` はあるのに `.key` も `.pfx` もない場合は、直し方を表示して中止します
- **`.pfx` の扱い**：macOS のキーチェーンと Firefox の両方で読めるよう、古い暗号方式（PBE-SHA1-3DES）で作るため保護は弱めです。置きっぱなしにしないでください。読み込んだあとは消してもかまいません（`.key`・`.crt` があれば再実行で作り直せます）
- **秘密鍵と権限**：この証明書は Incus のすべての操作ができます（ラズパイの root 相当）。`.key`（暗号化されていない平文）は `certs/` の外に出さず、`.key`・`.pfx` は他人に渡さないでください。漏れたら、上の「証明書ごと作り直す」の手順で、漏れた古い方を消して作り直します（新しい方を消さないこと）。スクリプトは実行のたびに `certs/` を 700、`.key`・`.pfx` を 600 に絞ります（以前のスクリプトで作ったファイルも）

## インスタンスの払い出し

WebUI から作るか、ラズパイ上で次のように実行します。

```bash
incus launch images:debian/13/cloud sandbox0 -c boot.autostart=true
```

cloud-init が効くのは `/cloud` 付きのイメージだけです。ユーザー・鍵・タイムゾーンは `group_vars/all.yml` の `instance_*` で決まります。

ssh2incus を入れた場合の接続方法：

```bash
ssh -p 2222 <インスタンス内ユーザー>@<インスタンス名>~<ホストのユーザー>@<ラズパイ>
```

## 注意

- `ssh_allow_cidrs` は、Tailscale が動く前にロックアウトされないための保険です。Tailscale での接続を確認できたら空にしても構いません
- 反映の前に、締め出されないかを 3 つ確かめ、危ないときは中止します。メッセージに直し方が出ます。確認は既定で有効なので、既存の `group_vars/all.yml` に何も足さなくて構いません
  - 接続しているユーザーが `admin_user` と違う（`base`）: `group_vars/all.yml` の `admin_user` か、`inventory.yml` の `ansible_user`（`~/.ssh/config` の `User` でも可）を合わせます
  - 接続先ポートが 22 でない（`firewall`）: ufw が SSH に許可するのは 22 番だけです。sshd を 22 番で動かして 22 番で流し直すか、`ssh_lockout_check: false` にします
  - 接続元が `ssh_allow_cidrs`（IPv4 のみ）にも Tailscale 経由（接続先がラズパイの `tailscale0` のアドレス）にも当たらない（`firewall`）: `ssh_allow_cidrs` に接続元の範囲を足すか、`inventory.yml` の `ansible_host` を Tailscale のホスト名にします。IPv6 の LAN からの接続や、接続元が取れないときも中止するので、IPv4 か Tailscale 経由で流し直してください。`tailscale0` がない（未ログイン）ときは Tailscale 経由とはみなしません
- 確認が誤判定で止まるときは、`group_vars/all.yml` に `ssh_lockout_check: false` を書くと確認を飛ばせます（既定は `true`）。ufw の今のルールは見ない点に注意してください
- ssh2incus はベータ版です。`ssh2incus_deb_url` には [Releases](https://github.com/mobydeck/ssh2incus/releases) にある arm64 の `.deb` の URL を指定します
- SD カードは遅く、壊れやすいです。長く使うなら USB SSD から起動するのがおすすめです
- `inventory.yml`・`group_vars/all.yml`・`certs/` は `.gitignore` 済みです。コミットしないでください

## 開発（Claude Code）

`.claude/` に Claude Code の設定一式（エージェント・`/issue` スキル・フック・権限）があります。

- `/issue 12` で既存の Issue に着手し、`/issue` だけなら新規起票から始めます。要件定義 → 設計 → 実装 → レビュー → 動作確認 → PR 作成の順に進みます
- Claude が実機に対して実行するのは、ドライラン（`scripts/pi-check.sh`）と固定の読み取り（`scripts/pi-status.sh`）だけです。macOS で、上のキーチェーン登録が済んでいることが前提です。反映（`ansible-playbook site.yml -K`）、WebUI などの UI の確認、`ssh` は権限で拒否しているので、自分で行います
- 手元に `ansible-lint`（`brew install ansible-lint`。Homebrew がなければ `pip install ansible-lint`）、`gh`（認証済み）、`jq` を入れておきます。`shellcheck`（`brew install shellcheck`）は任意で、あれば `.sh`（`scripts/`・`.claude/hooks/`）の lint にも使います
- 方針と手順は [.claude/CLAUDE.md](.claude/CLAUDE.md)、設計の理由は [docs/architecture.md](docs/architecture.md) にあります

## License

MIT
