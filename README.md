# pi-vm

Raspberry Pi を、Tailscale 経由でだけ入れる「自宅用VPS」にする Ansible 構成です。
[Incus](https://linuxcontainers.org/incus/) でコンテナ（対応機種では VM も）を払い出せます。`incus_package` を `incus` にすると WebUI も入り、WebUI から払い出せます。

母艦PCからSSHで設定を流すので、ラズパイ側に Ansible は不要です。

## 構成

| ロール | 内容 |
|---|---|
| base | セキュリティ更新の自動適用、SSH強化（鍵認証のみ・root禁止）、sudo のパスワード必須化（NOPASSWD を外す） |
| tailscale | Tailscale のインストールとログイン（コンテナのサブネットの広告は、ufw を有効にしたあとに `firewall` が行う） |
| incus | Zabbly リポジトリから Incus（`incus_package` が `incus` のときは WebUI も）、初期化、cloud-init 付き default プロファイル |
| ssh2incus | インスタンスへ直接SSHで入るためのツール（任意） |
| firewall | ufw：SSH / Incus（API・WebUI、:8443）/ ssh2incus は Tailscale 経由のみ許可。コンテナ（`incusbr0`）への転送も `tailscale0` からだけ許可し、有効化のあとに `incusbr0` のサブネットを Tailscale で広告する（サブネットルーター）。変数 `ufw_extra_rules` で受信の許可を足せる。プレイブックが入れていない受信の許可ルールは警告する（消さない） |

## 前提

- Raspberry Pi OS Lite (64-bit)、Debian 13 (trixie) ベース
- Raspberry Pi Imager で、ホスト名・ユーザー・**SSH（公開鍵認証）** を設定済み
- 母艦PCに Ansible（`brew install ansible`。Homebrew がなければ `pip install ansible-core`）

| 機種 | `incus_package` | WebUI |
|---|---|---|
| Pi 3B+ / 4（メモリ少なめ） | `incus-base`（コンテナのみ） | 入らない |
| Pi 5（8GB以上） | `incus`（VM も可） | 入る |

WebUI（`incus-ui-canonical`）は `incus` 本体に依存するため、`incus` のときだけ入れます。WebUI を使うなら `incus` を選んでください（`incus`＋WebUI にすると、VM 用の qemu などを含め `incus-base` だけの場合より約 650 MB 増えます）。`incus_package` は `incus-base`・`incus` 以外だとプレイブックが止まります。すでに反映済みのラズパイで `incus-base` に変えても、以前の反映で入った `incus`・`incus-ui-canonical` は消えず、そのまま残ります（プレイブックはパッケージを消しません）。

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

`-K` には `admin_user` のログインパスワードを渡します。Raspberry Pi OS の既定では `/etc/sudoers.d/010_pi-nopasswd` などで NOPASSWD になっていることがありますが、プレイブック（`base`）が `/etc/sudoers.d/` にある `admin_user` の NOPASSWD の行を外します。そのため、初回の反映から `-K` が必須です。付け忘れや、パスワードが違うときは、sudoers を変えずに中止します。反映後に、ラズパイで `sudo -k; sudo -n true` を実行して失敗すれば、パスワード必須です。

### sudo パスワードをキーチェーンに登録する（任意）

`scripts/pi-check.sh`（ドライラン）と `scripts/pi-status.sh`（状態の読み取り）は、macOS のキーチェーンに登録した sudo パスワード（`admin_user` のログインパスワード）を使います。Claude Code に実機の確認をさせるときに必要で、自分で使うだけなら不要です。

```bash
security add-generic-password -s pi-container -a become -T /usr/bin/security -w
```

`-w` を最後に値なしで付けると、パスワードを対話で聞かれ、シェルの履歴に残りません。登録し直すときは `-U` を足します。項目名（サービス `pi-container`、アカウント `become`）は固定です。Ansible は、パスワードを取り出すスクリプトの出力から末尾の改行だけを取り除きます（前後のスペースはそのままパスワードの一部になります）。`-T /usr/bin/security` 付きで作った項目は、確認ダイアログなしで読めます。ダイアログが出るのは、キーチェーンがロック中のときと、`-T` なしで作った項目のときです。ロック中ならロックを解除し、`-T` なしで作ったなら、「常に許可」を選ぶか、`-U` を付けて登録し直します。

ラッパーは、呼び出し元の `ANSIBLE_*` 環境変数を無視します（自分で `ANSIBLE_SSH_ARGS` などを設定していても、ラッパーでは効きません）。

```bash
scripts/pi-check.sh                  # ドライラン（--check --diff 固定）
scripts/pi-status.sh ufw             # 状態の読み取り（サブコマンドは scripts/pi-status.sh の usage を参照）
```

引数は固定で、不正な引数は usage を出して終了コード 2 で止まります。`scripts/pi-status.sh services` は各ユニットの状態を表示し、止まっているユニットがあっても失敗にはなりません。出力は `Id=`・`LoadState=`・`ActiveState=`・`SubState=` のブロックがユニットごとに出ます。入っていないユニットは `LoadState=not-found` と出るので、「止まっている」と「ない」を区別できます（ssh2incus を使わない構成では `not-found` になります）。`scripts/pi-status.sh incus-docker` は、`docker: true` のインスタンスの中の Docker の状態を表示します。インスタンスごとに `== <名前> type= status= nesting= privileged= os= variant=` の行が出て、動いているコンテナだけ、2 文字下げで `pkg <名前> <状態>`・`enabled`・`active`・`dockergroup <メンバー>`・`cloudinit <状態>` が続きます（中が読めなければ `  read: 失敗…`）。中の出力は、インスタンスの中の root が偽れるので、自己申告として見てください。キーチェーンから取り出せないときは、`scripts/keychain-become-pass.sh` の日本語のエラーメッセージ（登録コマンド）が Ansible のエラー文に含まれます。

## 反映後に手作業でやること

1. **Tailscale**：認証キーを使わなかった場合はラズパイで `sudo tailscale up` を実行します。そのあと管理画面で、このマシンの「Disable key expiry」を選びます
2. **クライアント証明書（WebUI・API 用）**（WebUI は `incus` のとき）：母艦PCで `./scripts/make-ui-cert.sh pi@<ラズパイ>` を実行し、できた `certs/incus-ui.pfx` をブラウザに読み込みます（詳細は下）
3. **以降の作業は Tailscale 経由で**：`inventory.yml` の `ansible_host` を Tailscale のホスト名に変えます
4. **サブネットルートの承認**（`tailscale_advertise_incus_subnet` を `true` にしたとき）：Tailscale の管理画面でルートを承認します（手順は「Mac からコンテナに届かせる（サブネットルーター）」）

`incus` のとき、WebUI は `https://<ラズパイのTailscale名>:8443` で開けます。`incus-base` では WebUI は入りませんが、Incus の API は `incus_https_address`（:8443）で待ち受け、ufw も `tailscale0` からの 8443 を許可します。`make-ui-cert.sh` で登録した証明書は、母艦PCからの `incus remote add` などにも使えます。

### クライアント証明書（WebUI・API 用）

WebUI は `incus` のときだけ使えます。証明書の作成・登録は、どちらの場合も同じ手順です。`incus-base` では WebUI は使えませんが、証明書は API（`incus remote add` など）用として同じように登録できます。スクリプトは `certs/` に証明書（`incus-ui.crt`）・秘密鍵（`incus-ui.key`）・ブラウザ用の `incus-ui.pfx` を作り、証明書をラズパイの Incus に登録します。ラズパイへは ssh 1 回で送ります（接続先が `-` で始まると中止します）。

- **パスワード**：`.pfx` を守るためのもので、作成時に確認入力のため 2 回聞かれ、ブラウザや macOS に読み込むときにも聞かれます。控えておき、空にしないでください
- **読み込み方**：macOS は `.pfx` をダブルクリックしてログインキーチェーンに入れます（Safari・Chrome が使います）。Firefox は 設定 → プライバシーとセキュリティ → 証明書を表示 → あなたの証明書 → インポート
- **再実行**：`.pfx` だけ消して再実行すると、既存の証明書と鍵から `.pfx` だけ作り直します。証明書がラズパイに登録済みなら登録は飛ばします。途中で止めても、再実行すれば復旧できます（`.key` だけ残ることがありますが、再実行で作り直します）
- **証明書ごと作り直す**：`certs/incus-ui.*` を消して再実行します。作り直すと同じ名前 `incus-ui` の項目が並ぶので、ラズパイで `incus config trust list` の指紋（先頭 12 桁）で見分け、今の証明書と違う方を `incus config trust remove <指紋>` で消します（以前のスクリプトで登録したものは `incus-ui.crt` という名前のことがあります）。今の証明書の指紋は、スクリプトの最後に表示される「証明書の指紋」か、`openssl x509 -in certs/incus-ui.crt -noout -fingerprint -sha256` で確かめます（コロン区切り・大文字で出ることがあるので、trust list の小文字と見比べます）。新しい方を消すと古い方が残るので、取り違えないでください
- **壊れた状態**：`.crt` がなく `.pfx` がある、または `.crt` はあるのに `.key` も `.pfx` もない場合は、直し方を表示して中止します
- **`.pfx` の扱い**：macOS のキーチェーンと Firefox の両方で読めるよう、古い暗号方式（PBE-SHA1-3DES）で作るため保護は弱めです。置きっぱなしにしないでください。読み込んだあとは消してもかまいません（`.key`・`.crt` があれば再実行で作り直せます）
- **秘密鍵と権限**：この証明書は Incus のすべての操作ができます（ラズパイの root 相当）。`.key`（暗号化されていない平文）は `certs/` の外に出さず、`.key`・`.pfx` は他人に渡さないでください。漏れたら、上の「証明書ごと作り直す」の手順で、漏れた古い方を消して作り直します（新しい方を消さないこと）。スクリプトは実行のたびに `certs/` を 700、`.key`・`.pfx` を 600 に絞ります（以前のスクリプトで作ったファイルも）

## インスタンスの払い出し

WebUI（`incus` のとき）か、ラズパイ上の `incus` コマンドで作ります。たとえば次のように実行します。

```bash
incus launch images:debian/13/cloud sandbox0 -c boot.autostart=true
```

cloud-init が効くのは `/cloud` 付きのイメージだけです。ユーザー・鍵・タイムゾーン・ロケールは `group_vars/all.yml` の `instance_*` で決まります。ロケール（`locale`）に書けるのは、`ja_JP.UTF-8` のような `言語_地域.UTF-8`（`sr_RS.UTF-8@latin` のような @修飾も可）か `C.UTF-8` だけで、`ja_JP.utf8`・`en_US` などは反映が中止されます。Debian がサポートするロケールだけ書けます。ほかの変数も、書ける値は次のとおりで、外れると反映が中止されます（Incus のパッケージを入れる前に止まります）。

- `timezone`：`Asia/Tokyo` のような `地域/都市`（英数字・`_`・`+`・`-` と `/` だけ）で、ラズパイの `/usr/share/zoneinfo/` に同名のファイルがあるものだけ（`UTC`・`Japan` のような別名（シンボリックリンク）も、リンク先が通常ファイルなら可。ディレクトリや壊れたリンクは不可。`localtime` など、タイムゾーンでない名前も不可）
- `instance_user`：英小文字か `_` で始まり、英小文字・数字・`_`・`-` で 32 文字まで。`y`・`n`・`yes`・`no`・`on`・`off`・`true`・`false`・`null`・`root` は書けません
- `instance_ssh_keys`：文字列のリスト（文字列 1 つも可。空リストも可）。1 要素が 1 行の公開鍵で、`ssh-ed25519 AAAA... コメント` のように鍵の種類から始めます。`from="..."` などの options から始まる行は書けません。印字できる ASCII 文字（半角の英数字・記号・半角スペース）だけで、日本語・絵文字のコメント、タブ、改行は書けません。空リストのときは、cloud-init に鍵の設定を渡しません
  - 鍵の行の代わりに、母艦PC（Ansible を流す PC）の公開鍵ファイルのパスも書けます（`~/.ssh/xxx.pub`）。パスと鍵の行は 1 つのリストに混ぜられます。パス 1 つだけなら、リストにせず `instance_ssh_keys: ~/.ssh/xxx.pub` と文字列でも書けます
  - `~/` か `/` で始まる要素がパスとして扱われ、`.pub` で終わるものだけ書けます（秘密鍵のパスを書き間違えても、ファイルを読まずに止まります）。`~ユーザー名`・`$` や制御文字を含むパスは書けません（相対パスはパスとして扱われず、鍵の形のエラーで止まります）
  - ファイルは母艦PCで読みます（`~` は母艦PCのホーム）。別の PC から流すときは、その PC に同じパスのファイルが要ります。空行と `#` で始まる行を除き、1 行ずつ鍵として読み（複数行可）、上の鍵の規則にかけます
  - 次のときは反映が中止されます（どの場合も鍵の中身は表示しません）：パスの形が違う、ファイルがない、鍵が 1 つもない（空・コメントだけ）、秘密鍵の中身（`PRIVATE KEY`・`PuTTY-User-Key-File`）が入っている

### 変数で作る

`group_vars/all.yml` の `incus_instances` に書いたコンテナ（VM）を、プレイブックで作って起動します。一覧にあって、まだないものだけを `incus launch` で作ります。

```yaml
incus_instances:
  - name: sandbox0
  - name: dev1
    cpu: 2
    memory: "2GiB"
    config:
      limits.processes: "500"
```

| 項目        | 必須 | 内容・既定値                                                                 |
| ----------- | ---- | ---------------------------------------------------------------------------- |
| `name`      | 必須 | インスタンス名。英字で始まり、英数字とハイフンだけ（末尾のハイフン不可、63 文字まで）。重複不可 |
| `image`     | 任意 | 空でない文字列。既定 `images:debian/13/cloud`                                |
| `type`      | 任意 | `container`（既定）か `virtual-machine`。VM は `incus_package: incus` のときだけ |
| `cpu`       | 任意 | `limits.cpu`。文字列か数値（真偽値は不可）                                   |
| `memory`    | 任意 | `limits.memory`。文字列か数値（真偽値は不可）。引用符なしの数値はバイト数として扱われるので、`"1GiB"` のように単位付きの文字列で書く |
| `autostart` | 任意 | 真偽値。既定 `true`（`boot.autostart`）。省いて `config` に `boot.autostart` があればそれを使う |
| `profiles`  | 任意 | 空でない文字列の一覧。既定 `[default]`。指定すると default は自動では付かない。default の設定（ルートディスク・ネットワーク・cloud-init）が要るなら default も並べる |
| `docker`    | 任意 | 真偽値。既定 `false`。`true` なら、中に Docker と Compose（`docker-compose` パッケージ）を入れる。作るときに入れ、既存のコンテナにも毎回そろえる（下の「コンテナの中で Docker を動かす」） |
| `config`    | 任意 | Incus の config キーと値の辞書。値は文字列か数値（空（null）は不可）。`cloud-init.vendor-data`・`user.user-data`・`user.vendor-data` は書けない（下の「cloud-init」）        |

- **書き間違いは作る前に中止します**：知らない項目、名前の規則違反、名前の重複、VM と `incus-base` の組み合わせ、`docker` の型違反（真偽値でない）、`docker: true` と `config` の `cloud-init.user-data` の併用、`docker: true` で `config` の `security.privileged` が「書かない」か小文字の `"false"` 以外であること、`docker: true` の container で `security.nesting` が小文字の `"true"` でないこと、`docker: true` で `image` の名前が `/cloud` で終わらないことなどは、Incus のパッケージを入れる前に止まります。`config` の値に引用符なしの `true`・`false` は書けません（`"true"` と書く）。`cpu`・`memory`・`autostart` を書いたときは、`config` に同じキー（`limits.cpu`・`limits.memory`・`boot.autostart`）を重ねて書けません
- **既存には反映しません**：すでにあるインスタンスは作り直さず、設定も変えず、止まっていても起動しません。一覧から消しても削除しません。変えたい・消したいときは `incus` コマンドか WebUI で行います。例外として、`docker: true` の既存のコンテナは、設定を変えずに中の Docker だけをそろえます（下の「コンテナの中で Docker を動かす」）。
  - `instance_user`・`instance_ssh_keys`・`timezone`・`locale` を変えて反映すると、default プロファイルの cloud-init の設定（vendor-data）が書き換わります。プロファイルの設定として効くのは、そのあとに新しく作るインスタンス（`incus copy` で作ったものも含みます。ただし中身は元のインスタンスのものを引き継ぎます）にだけです
  - すでにあるインスタンスは、再起動しても cloud-init に初回扱いされません（インスタンスの再起動で確かめました）。ユーザー・鍵・sudo・タイムゾーン・SSH のホスト鍵は変わりません
  - SSH サーバー（`openssh-server`）も、すでにあるインスタンスには入りません。入れたいときは、中で `sudo apt install openssh-server` するか、作り直してください（中で入れただけでは drop-in は置かれませんが、パスワードのないユーザーなので、パスワードでは入れません）
  - 既定値のままでも、この変更の最初の反映で default プロファイルが 1 回書き換わります（新しく作るインスタンスにだけ効きます）
  - 既存のインスタンスに反映したいときは、インスタンスの中で直すか、作り直してください
  - `instance_ssh_keys` から外した鍵も、既存のインスタンスには残ります。鍵を失効させるときは、各インスタンスの中で `~/.ssh/authorized_keys` から消してください
  - 既存のインスタンスから `incus copy`・スナップショットで作ったものには、元の `authorized_keys` の鍵も引き継がれます。失効させる鍵は、コピー元からも消してください
  - `instance_ssh_keys` にファイルのパスを書いていた環境で、以前の版で作ったインスタンスには、正しい鍵が入っていません（パスの文字列を 1 文字ずつ鍵として渡していました。sshd は 1 文字の行を無視するので害はありませんが、その鍵では入れません）。各インスタンスの中で `~/.ssh/authorized_keys` に鍵を足すか、作り直してください。反映すると vendor-data が 1 回書き換わり、そのあとに新しく作るインスタンスには正しい鍵が入ります
  - これは `images:debian/13/cloud` で確かめた結果です。ほかのイメージは確かめていません
  - ドライラン（`--check --diff`）では、vendor-data を書き換える予定のとき、「default プロファイルの cloud-init を書き換える予定（check モード）」の debug が、効くのは新しく作るインスタンスだけで、既存は再起動しても初回扱いにならないことを案内します
- **権限を広げる config キーに注意**：`security.privileged`・`raw.lxc`・`raw.apparmor`・`security.syscalls.intercept.*` は、コンテナの隔離を外し、ホスト（ラズパイ）の権限に近づけます。`security.nesting`（コンテナの中で Docker を動かすときなどに使う）も隔離を弱めます（`docker: true` の container には自動で付きます）。必要なインスタンスだけに、理由をわかったうえで書いてください
- **`config` に秘密の値を書かない**：`environment.*`・`cloud-init.user-data` のパスワードや鍵などは書かないでください。`incus launch` が失敗したときや `-v` を付けたときは、引数（`config` を含む）が出力に出ます（`group_vars/all.yml` にも平文で残ります）
- **取得元と時間**：イメージは images.linuxcontainers.org から取得します（HTTPS と simplestreams の sha256 で確かめますが、GPG 署名は確かめません）。初回は取得に時間がかかります。`images:` 以外のリモートは、先に手で `incus remote add` してください
- **SSH サーバー**：default プロファイルの vendor-data で `openssh-server` を入れるので、新しく作るインスタンス（`/cloud` のイメージで、`profiles` に default を含むとき）には SSH サーバーが入ります。`images:debian/13/cloud` には `openssh-server` が入っておらず、鍵が入っていても SSH で入れなかったためです（変数での切り替えはなく、常に入れます）。
  - 入り方：母艦PCから、ラズパイを踏み台にして入ります。`<インスタンスの IP>` は `incus list <名前> -c n4` の incusbr0 側の IP（コンテナは eth0）です（`docker: true` でも、docker0 の 172.17.0.1 ではありません）

    ```bash
    ssh -J <admin_user>@<ラズパイ> <instance_user>@<インスタンスの IP>
    ```

  - ssh2incus との使い分け：ssh2incus は、ラズパイ本体のユーザーで認証してインスタンスに入る別の経路です。ここで入れる sshd は、インスタンスの中のユーザー（`instance_user`）と `instance_ssh_keys` の鍵で直接入る経路です
  - 鍵認証だけです（パスワード認証・キーボードインタラクティブ認証は無効、root では入れません）。vendor-data の `write_files` で、sshd の drop-in `/etc/ssh/sshd_config.d/00-pi-container.conf` を置いて設定します
  - 作成時に apt で取得します（Debian 公式ミラー。`docker: true` の取得元と同じ）。ネットワークが要り、Raspberry Pi では cloud-init の完了が延びます。オフラインだと package のモジュールが error になります（ユーザー・鍵などは済みます）
  - 届く範囲：sshd はインスタンスの incusbr0 側の IP（コンテナは eth0）の 22 番で待ち受け、ラズパイ本体・ほかのインスタンス・tailnet の端末（サブネットルーターとして広告し、承認したとき。下の「Mac からコンテナに届かせる」）から届きます。LAN からは、コンテナへの転送が止まっているので届きません。`instance_ssh_keys` の鍵は NOPASSWD の sudo を持つユーザーのものなので、漏れるとインスタンスの中の root を取られます
  - ホスト鍵は cloud-init の ssh モジュールか、openssh-server のインストール時に作られます（`images:debian/13/cloud` で、新しく作ったときにホスト鍵が作られ sshd が起動することを確かめました。ほかのイメージは確かめていません）
- **cloud-init**：`/cloud` でないイメージでは、`instance_*` のユーザー・鍵・タイムゾーン・ロケールが効かず、SSH サーバーも入りません（`profiles` に default を含めないときも、`openssh-server` は入りません）。`config` に自分の `cloud-init.user-data` を書いて `packages` を使うと、vendor-data の `packages` が負けるので、`openssh-server` も自分で書いてください（プレイブックは確かめません）。`#cloud-config` で始まる（先頭の空白・空行を除き、大文字・小文字も区別しません）user-data の行頭（インデントなし）に `write_files` キーか `ssh_pwauth` キーを書くと、反映の最初で止まります。`write_files` は、cloud-init がトップレベルのキー単位で user-data を勝たせるので、vendor-data の sshd の drop-in とロケールの設定が消え、パスワード認証が有効な Debian 既定の sshd が開きうるためです。`ssh_pwauth` は、cloud-init が openssh-server より先に sshd_config を 1 行で作り、標準の設定（Include）が入らず drop-in が読まれなくなるためです（`true` ならパスワード認証が開きます）。ファイルを書きたいときは `runcmd` などで書いてください。`#cloud-config` 以外の形式（`#include`・multipart・シェルスクリプトなど）や、`{write_files: ...}`・YAML のアンカー、マージキー（`<<`）、明示キー（`?`）など行頭以外でキーを作る書き方は検証の対象外で、その場合も drop-in などが消えうるので注意してください。また、`config` に `cloud-init.vendor-data` と、Incus の旧形式のキー `user.user-data`・`user.vendor-data` は書けません（値を見ずに、反映の最初で止まります）。`cloud-init.vendor-data`・`user.vendor-data` は、default プロファイルの vendor-data を丸ごと上書きし、ユーザー・鍵・sshd の drop-in・ロケール・タイムゾーンが消えるためです。`user.user-data` は、上の `write_files` の検証を迂回できるためです（user-data は `cloud-init.user-data` に書いてください）。代わりに `instance_*` の変数で設定するか、`cloud-init.user-data` に（`write_files`・`ssh_pwauth` 以外で）書いてください。なお、cloud-init で作られるユーザーは、既存の vendor-data の設定で NOPASSWD の sudo を持ちます（`profiles` に default を含むとき（既定）は、変数で作ったコンテナも同じです）
- **初回は一覧を空で反映するのがおすすめ**：`incus_instances` は空のまま反映し、ufw が有効になってから足して、もう一度反映してください。作成が失敗すると `firewall` まで進まず、ufw が無効のまま残るためです。失敗したときは直して流し直せば、残りのインスタンスと以降のロールが適用されます。プロファイルやイメージが見つからないときは、事前には確かめず `incus launch` の失敗で止まります。作れた分は残ります
- **ドライラン**：`--check --diff` では、作る予定のインスタンスが「作成・起動します」と changed で出ます。2 回目以降は、作成が changed になりません

#### コンテナの中で Docker を動かす

`docker: true` を書くと、新しく作るインスタンスの中に Debian 公式の `docker.io` と `docker-compose`（Compose）を入れます（cloud-init の user-data で、初回起動時に入ります）。`profiles` に default を含むとき（既定）は、SSH サーバー（`openssh-server`）も一緒に入ります。ラズパイ本体には Docker を入れません。

```yaml
incus_instances:
  - name: app1
    docker: true
    memory: "2GiB"
```

- **作ったあとも、毎回そろえます**：作るときは cloud-init の user-data で入れ、そのあとの実行では、`docker: true` の既存のコンテナの中を `incus exec` で調べ、足りないもの（パッケージ・`docker.service` の有効化と起動・`instance_user` の `docker` グループ）だけを入れ直します。そろっていれば、2 回目は changed が 0 です。あとから `docker: true` を足した既存のコンテナにも効きます。ドライラン（`--check --diff`）では、足りないものがあれば changed で予定が出ます
- **次のものは、警告して飛ばします**（中身も設定も変えず、起動もしません）：VM、動いていない（Running 以外）、`image` が Debian の `/cloud` でない、`security.nesting` が `true` でない、`security.privileged` が true 相当、中の状態が読めない（タイムアウトを含む）・インスタンスの一覧を取得できない・cloud-init が実行中か未開始のもの。`security.nesting` などの設定の後付けと再起動はしません。直してから、もう一度流してください
- **この回に作ったものは、次の回からです**：作った直後は cloud-init が apt を実行中で、取り合うため、そろえません。cloud-init が終わったあとに、もう一度流してください
- **失敗しても全体は止まりません**：インスタンスごとの失敗は警告にして続け（`firewall` まで進めるため）、最後にまとめて警告します。適用が 15 分でタイムアウトしたときも、失敗の警告になります。もう一度流すと、やり直します
- **適用が dpkg の途中で止まったとき**は、コンテナの中で `dpkg --configure -a` を実行してください（自動では直しません）
- **`docker: true` を外しても Docker は消えません**。`docker.service` を mask している（止めたままにしている）コンテナは、勝手に unmask せず、「mask されているので有効化・起動はしません」と警告するだけです（パッケージと `docker` グループはそろえます）。使わないときは、中で手で消してください
- **Debian 13 の `/cloud` イメージが前提です**（既定のイメージ）。`image` は名前が `/cloud` で終わるものだけ許し、それ以外は中止します。検査するのは名前が `/cloud` で終わるかだけで、Debian 13 以外の `/cloud` イメージ（パッケージ名が違う Ubuntu など）は検査されず、Docker が入らないことがあります
- **container には `security.nesting=true` が自動で付きます**。`config` に `security.nesting` を書くときは小文字の `"true"` だけ許され（`"True"` などは中止）、重ねて付けません。`config` の `security.privileged` は、書かないか小文字の `"false"` だけ許し、それ以外（`"true"`・`"1"`・`"yes"`・`"on"`・数値の `1`・`"True"` など）はすべて中止します（特権コンテナで nesting を付けて Docker を動かすと、隔離がほぼなくなるため）。VM には付けません。mknod・setxattr の intercept は付けません
- **プロファイルは確認しません**：確認するのは `config` だけで、`profiles` に付けたプロファイルの `security.privileged`・`raw.lxc` などは確認しません。`docker: true` には特権のプロファイルを付けないでください
- **`config` の `cloud-init.user-data` とは同時に書けません**（中止します）。ほかの設定を足したいときは、`docker: true` を使わず、自分で user-data を書いてください
- **cloud-init の完了は待ちません**：作成直後はまだ入れている途中です。Raspberry Pi では数分かかります。確認は次の順で行います（パッケージ・`docker.service`・`docker` グループ・cloud-init の状態は `scripts/pi-status.sh incus-docker` で見られます。compose・hello-world・Storage Driver は見られないので、下のコマンドで確かめてください）

```bash
incus exec <name> -- cloud-init status --wait
incus exec <name> -- docker compose version
incus exec <name> -- docker run --rm hello-world
incus exec <name> -- docker info | grep 'Storage Driver'
```

- **Compose のコマンド名**：実機（Docker Compose 2.26.1）で `docker compose version` と `docker-compose version` の両方が通ることを確かめました。`docker compose` を使ってください
- **Storage Driver**：試し用コンテナで overlay2 になることを確かめました（dir プールの入れ子でも overlay2 でした）。環境によって vfs になったときは、容量・書き込みが増えるので注意してください
- **`hello-world` の注記**：Docker Hub からイメージを取得し、署名は確かめません。取得するのはインスタンスの中だけで、プレイブックは取得しません
- **`instance_user` がいれば `docker` グループに入ります**。このグループは中で root 相当です。default プロファイル（既定）の vendor-data で作ったユーザーは、もともと NOPASSWD の sudo を持つので、権限は増えません。default を含めないプロファイルで sudo なしの同名ユーザーを作った場合は、`docker` グループでインスタンス内の root 相当になります
- **失敗したとき**：まず `incus exec <name> -- cloud-init status --long` で、失敗したモジュールを見ます。ロケールの修正より前に作ったインスタンスで、errors が locale だけなら Docker は入っています。中で `/etc/locale.gen` の該当行のコメントを外し（例：`sudo sed -i 's/^# *\(ja_JP\.UTF-8 UTF-8\)$/\1/' /etc/locale.gen`）、`sudo locale-gen` と `sudo update-locale LANG=ja_JP.UTF-8` を実行すれば済みます（`ja_JP.UTF-8` は `group_vars/all.yml` の `locale` の値に読み替えます。status は error のまま残ります）。パッケージの失敗なら、`cloud-init status` が `error` や `degraded` のとき、中で `sudo apt-get install docker.io docker-compose` を実行し、続けて `sudo usermod -aG docker <instance_user>` も実行します（手でパッケージを入れただけでは、グループへの追加が済んでいないことがあります）。作り直すほうが確実で、作り直してよいなら、`incus delete --force <name>` のあとでプレイブックを流し直します（中のデータは消えます）
- **ラズパイ本体の ufw は回避されません**（設計上。実機では未確認）：インスタンスの中の Docker の iptables は、インスタンスのネットワーク名前空間の中にとどまり、本体の ufw のルールは書き換えません。ただし、Docker で公開したポート（`-p 8080:80` など）は、インスタンスの incusbr0 側の IP で待ち受けるので、ラズパイ本体とほかのインスタンスから届きます。さらに、サブネットルーターとして広告して承認していれば、tailnet の端末（Mac など）からも届きます。ufw の転送は `tailscale0` からだけ許可していて、LAN からは届きません（インスタンスの sshd も同じで、incusbr0 の IP の 22 番で待ち受け、同じ範囲から届きます。鍵認証だけです）。Docker で公開したポートを Mac などから届かせる方法は、「Mac からコンテナに届かせる（サブネットルーター）」を参照してください
- **イメージの取得は書き込みが多い**ので、SD カードより USB SSD と、十分な電源を使うのが望ましいです
#### ssh2incus で入る

ssh2incus を入れた場合の接続方法：

```bash
ssh -p 2222 <インスタンス内ユーザー>@<インスタンス名>~<ホストのユーザー>@<ラズパイ>
```

## Mac からコンテナに届かせる（サブネットルーター）

ラズパイを Tailscale のサブネットルーターにし、コンテナのネットワーク（`incusbr0` の IPv4 のサブネット）を tailnet に広告します。承認すると、Tailscale につないだ Mac から、コンテナの IP に SSH でも Web でも（任意のポートで）届きます。コンテナの中で Docker を動かして `-p 8080:80` と公開したポートも、コンテナの IP の 8080 番でそのまま届きます。

### 変数

`group_vars/all.yml` に次を書きます。

```yaml
tailscale_advertise_incus_subnet: true
```

- `group_vars/all.example.yml` の値は `true` ですが、プレイブックは未定義なら `false` として扱います。すでに反映済みの `group_vars/all.yml` には自分で書き足してください（書き足すまで広告しません）
- この変数が制御するのは、Tailscale での広告だけです。`false`・未定義のときは、広告のタスクは何もしません。広告の停止は手作業です（下の「広告を止める」）。ufw の転送のルールの入れ替え（LAN からコンテナへの転送を止める）は、この変数に関係なく、反映のたびに行います。LAN からコンテナに届かせていた使い方は、届かなくなります
- 広告するのは IPv4 だけです。広告するのは、プレフィックス長が 16〜30 で、RFC1918 の範囲（10.0.0.0/8・172.16.0.0/12・192.168.0.0/16）の中にあるサブネットだけです。外れたときは、理由を表示して広告を飛ばします
- `incusbr0` の IPv4 が取れないとき（Incus が未導入の初回のドライランなど）と、Tailscale が未ログインのときも、広告を飛ばして理由を表示します。ログインの判定は、`firewall` の中で `tailscale status --json` を読み直して行うので、同じ実行でログインした直後でも広告します（ドライランでは、この実行でログインする予定のときは飛ばします。ログインしたあとに流し直します）
- `tailscale debug prefs` が読めない、または出力の形が違うときは、`tailscale set` を実行せずに中止し、手動のコマンドを案内します
- 反映（`ansible-playbook site.yml -K`）で、ufw の転送のルールを入れ替え、`tailscale set --advertise-routes=<サブネット>` を実行します。すでに広告しているほかのルートは残します。ドライランでは「<サブネット> を広告します」と changed で出ます
- Incus のファイアウォールドライバが nftables でないと、反映を中止します（ドライバが xtables だと、Incus が `incusbr0` への転送を ufw より先に通し、LAN からコンテナに届いてしまうため）。確認は、ラズパイで `incus info | grep firewall` を実行し、`firewall: nftables` と出ることを見ます。この確認は変数に関係なく、ufw を有効にしたあとに行います。`firewall:` の値が取れないときや、反映のときに `incus info` が失敗したときも中止します。ドライランで Incus が未導入のときだけ飛ばします
- ラズパイを再起動したあとは、`incus info | grep firewall` で nftables のままか確かめるか、ドライランを流し直してください
- 広告したあとに Tailscale にログインし直す（鍵の期限切れなど）ときは、`tailscale up` が既定でない設定をすべて指定しないと止まるので、`sudo tailscale up --advertise-routes=<サブネット>` を使います（ほかに既定でない設定があれば、それも付けます）。`TS_AUTHKEY` で流し直すときも、`tailscale` ロールの `tailscale up` が止まることがあります。そのときは、手で上のコマンドでログインしてから、もう一度反映します

### 管理画面での承認

広告しただけでは使えません。Tailscale の管理画面（Machines）で、このラズパイの「Edit route settings」を開き、サブネットにチェックを入れて承認します。Mac 側は、Tailscale の設定で「Use Tailscale subnets」が有効であることを確かめてください。

### コンテナの IP を調べる・固定する

ラズパイで `incus list` を実行すると、各コンテナの IPv4 が出ます。Mac から `ssh <instance_user>@<コンテナの IP>`、Web なら `curl http://<コンテナの IP>:8080` のように届きます。

IP は DHCP で配られるので変わることがあります。固定するときは、ラズパイで次を実行します（プレイブックでは扱いません）。

```bash
incus config device override <名前> eth0 ipv4.address=10.x.y.z
```

`10.x.y.z` は `incusbr0` のサブネットの中の、使っていない IP にします。

### 届く範囲

- 届くのは tailnet の端末だけです。LAN の端末や、`ssh_allow_cidrs` の範囲からは届きません。コンテナへの転送は `tailscale0` から入ってくる通信だけを許可し、LAN から `incusbr0` への転送は止めます。これまで LAN から届いていたコンテナへの通信は止まります。コンテナから外への通信、DHCP・DNS、ラズパイ本体からコンテナへの通信は変わりません
- 承認すると、Tailscale の ACL が許す範囲の端末から、すべてのコンテナのすべてのポートに届きます。既定のポリシー（`"src": ["*"]` から `"dst": ["*:*"]`）のままだと、tailnet の全端末が対象です。承認の前に確認してください
- ポートを絞るのは、ufw ではできません（Tailscale を既定の設定で使っている場合。tailscaled の netfilter が `ts-forward` で `tailscale0` からの転送を先に通すため。詳しくは [docs/architecture.md](docs/architecture.md)）。必要なら Tailscale の ACL で絞ります。絞るときは、既定の全許可のルールを外すか狭めたうえで、次のようなルールに置き換えます。管理画面の Access controls で、たとえば次のように書きます（`10.x.y.0/24` は `incusbr0` のサブネット、`<Mac のタグまたはユーザー>` は自分の環境の値に読み替えます）。ACL の変更は任意です。次の 2 つは、ポリシーの `"acls": [ ... ]` の配列に並べる要素です（配列の囲みは書いていません）

```json
{
  "action": "accept",
  "src": ["<Mac のタグまたはユーザー>"],
  "dst": ["10.x.y.0/24:22,8080"]
},
{
  "action": "accept",
  "src": ["<Mac のタグまたはユーザー>"],
  "dst": ["<ラズパイのタグ、Tailscale の IP、または hosts の別名>:22,8443,2222"]
}
```

2 つ目はラズパイ本体への許可です（SSH の 22、WebUI の 8443、ssh2incus の 2222。ポートは自分の設定に合わせます）。既定の全許可を外すと、Mac からラズパイ本体にも届かなくなるので、ラズパイ本体への許可も残してください。`ssh_allow_cidrs` が空の構成では、外すと一時的に入れなくなります（ACL は管理画面から戻せます）。

### 広告を止める

変数を `false` にしても、広告は止まりません。ラズパイで次を実行し、そのあと管理画面でもルートの承認を外します。

```bash
sudo tailscale set --advertise-routes=
```

ほかのルートも広告しているときは、残したいルートをカンマ区切りで渡してください。

### 注意

- `incusbr0` のサブネットが、Mac 側の LAN のサブネットと重なると、経路が壊れます（プレイブックは重なりを確かめません）。重なるときは、ラズパイで `incus network set incusbr0 ipv4.address=10.x.y.1/24` のようにサブネットを変えます（コンテナの IP が変わり、DHCP が配り直すので、変更前に影響を確かめてください）。変えたあとにもう一度反映すると、新しいサブネットを広告に足します。古いサブネットのルートは自動では消えないので、上の「広告を止める」の手順で整理します
- コンテナの名前で引く DNS（`<名前>.incus` など）は範囲外です。IP で接続してください
- ラズパイ側の IP 転送（`net.ipv4.ip_forward`）が 1 でないと届きません。通常は Incus が 1 にしますが、そうでなければ反映時に警告を出します

## ufw の許可ルールを足す（ufw_extra_rules）

プレイブックが入れる受信の許可は、`tailscale0` からの 22・Incus（API・WebUI）・ssh2incus、`ssh_allow_cidrs` からの 22、`incusbr0` だけです。それ以外の受信の許可ルール（以前に手で `ufw allow` したものなど）がラズパイに残っていると、反映のたびに警告します。警告するだけで、自動では消しません（反映済みのルールを勝手に変えないため）。

### 警告が出たとき

警告には、管理外のルールごとに、消すコマンド（`sudo ufw delete ...`）が 1 行ずつ出ます。ただし、プレイブックの固定のルール（`tailscale0` の 22・WebUI・ssh2incus、`ssh_allow_cidrs` の 22、`incusbr0`）と似た行は、消すコマンドを出さず、「プレイブックの固定のルールと似ているため、消すコマンドは出しません」という趣旨の別の行に出します（書式の違いによる誤検知のことがあるため。`ssh_allow_cidrs` に IPv6 があるときは、IPv6 からの 22 番の行も同じ扱いです）。固定のルールと違う許可なら、`sudo ufw status numbered` などで中身を確かめてから手で消してください。残すなら `ufw_extra_rules` に書けば警告から消えます（固定のルールと同じ形のものは、書くまでもありません）。管理外が 0 件で似た行だけのときは、案内文は出ません。

- 残したいルール: `group_vars/all.yml` の `ufw_extra_rules` に書きます（下の「書き方」）。書くと警告に出なくなります
- 要らないルール: 警告に出た `sudo ufw delete ...` をラズパイで実行して消します。22 番のルールを消す前に、Tailscale か `ssh_allow_cidrs` から入れることを確かめてください（消すと、そのルールで入っていた経路が切れます）

接続元を限らないルール（`ufw allow 443` など）が、どこから届くかは環境しだいです（ルーターのポート開放の有無など）。プレイブックは確かめていません。「LAN 内だけ」とは限らないので、要らないものは消し、要るものは `src` や `interface: tailscale0` で絞ることをおすすめします。22 番は、LAN の範囲で足りるなら `ssh_allow_cidrs` か `src` で絞ってください。

### 書き方

`group_vars/all.yml` に、辞書の一覧で書きます（既定は空です。`group_vars/all.example.yml` にコメントアウトした例があります）。

```yaml
ufw_extra_rules:
  - { port: "80", proto: tcp }
  - { port: "8000:8100", proto: tcp, src: "192.168.0.0/24" }
  - { port: "443", interface: tailscale0 }
  - { interface: wg0, port: "51820", proto: udp }
```

| キー | 内容 |
| ---- | ---- |
| `port` | ポート番号（文字列か整数）。範囲は `"8000:8100"` のように書く。範囲のときは `proto` が必須 |
| `proto` | `tcp` か `udp`。省略すると両方 |
| `interface` | 受信するインターフェース（`tailscale0` など）。指定すると、そのインターフェースへの受信（`in on`）になる。指定するときは `port` が必須 |
| `src` | 接続元の IPv4 / IPv6 アドレス（CIDR 可）。省略すると全部 |
| `rule` | `allow` か `limit`。省略すると `allow`。`deny`・`reject` は書けない |

- `port` か `src` の少なくとも 1 つは必要です。`interface` を書くときは `port` も必須です（`interface` だけのルールは、その経路の全ポートを開けてしまうため書けません）。`any`・プレフィックス長 0 の `src`（`0.0.0.0/0`・`::/0`・`10.0.0.0/0`・`::1/0` など）も書けません（接続元を限らないなら `src` を省いてください）。プレフィックス長の先頭ゼロ（`/08` など）も書けません。書き方を誤ると、ufw に触れる前に（`base` の先頭と `firewall` の先頭で）止まります
- 既存の `ufw allow in on wg0` のような、インターフェースだけを指定した全ポート許可のルールは、変数に書けないので、警告に出続けます。残すなら、ポートを指定したルール（例 `{ interface: wg0, port: "51820", proto: udp }`）に置き換えて変数に書き、元のルールは警告に出た `sudo ufw delete ...` で消します（消す前に、置き換えたルールで必要な通信が足りるか確かめてください）
- ポートの範囲は、必ず引用符で囲みます（引用符がないと、YAML が `22:59` を数値として読み、別の値になります）
- `src` の IPv6 は、省略した正規の形（`fd00::1` のように、ゼロを詰めて小文字）で書いてください。ufw が表示する形と違うと、書いたルールを管理外として警告します
- `src` の CIDR について、IPv4 はプレイブックがネットワークアドレスにそろえるので、ホスト部が付いていてもかまいません。IPv6 は正規化しないので、ネットワークアドレス（`fd00::/64` など）で書いてください（ufw の表示と違うと警告に出ます）。`ssh_allow_cidrs` の IPv6 も同じです
- ドット形式のネットマスク（`192.168.0.0/255.255.255.0`）は書けません。`/24` のように書きます
- `ufw allow OpenSSH` のような app 名のルールは、変数では書けません。常に警告に出るので、ポート番号に置き換えて書き、app 名のルールを消します
- comment 付きのルールは、照合では comment を除いて比べます。ただし、変数に書いたルールは comment なしで入るので、comment は保たれないことがあります
- 22 番を接続元を限らずに書くと、SSH が接続元を限らず恒久的に開きます。方針（`tailscale0` と `ssh_allow_cidrs` だけ）の例外になるので、`src` で絞ってください。変数のルールは、ロックアウトの確認（`ssh_lockout_check`）には使いません

## ラズパイ本体の Docker を外す（1 回だけ・手作業）

プレイブックの外でラズパイ本体に入れた Docker を外す手順です。プレイブックには Docker を入れませんし、外すタスクも置きません。外す理由は次のとおりです。

- Docker は iptables（trixie では nftables の `ip filter`／`ip nat` テーブル）に自分でルールを書くので、公開したポートが ufw を通らずに届きます
- FORWARD の既定を DROP にし、`br_netfilter` を読み込むので、Incus の通信を止めるおそれがあります（実機では未確認）
- `docker` グループは root 相当です

各手順は「確かめる → 消す」の順です。確認の結果がおかしければ、そこで止まってください。`<admin_user>` は自分の値に読み替えます。古いコンテナ・イメージ・ボリュームは消えます。コンテナが要るときは、Incus のインスタンスの中で Docker を動かしてください。コマンドはラズパイ上で実行します。

### 0. 外す前の記録

```bash
sudo ufw status verbose > ~/before-ufw.txt
incus list > ~/before-incus.txt
systemctl is-enabled ufw
```

`ufw` が `enabled` でなければ止まります（再起動のあとに ufw が戻らないため）。

### 1. 確認

```bash
sudo docker ps
sudo docker ps -a
sudo docker images
sudo docker volume ls
sudo cat /etc/docker/daemon.json 2>/dev/null
systemctl --user status docker 2>/dev/null
ls -d ~/.local/share/docker ~/.config/systemd/user/docker.service 2>/dev/null
dpkg -l | grep -i -E 'docker|containerd|runc'
```

- `docker ps` に running が 1 件でもあれば止まります。先に止めるか、外すのをやめます
- `ps -a`・`images`・`volume ls` で消えるものを見ます。要るデータは先に退避します
- `daemon.json` に `data-root` があれば、その場所も手順 4 で消します（消す前の確認が手順 4 にあります）
- rootless の Docker があるとき（`systemctl --user` の結果や `ls` に何か出たとき）は、先に `dockerd-rootless-setuptool.sh uninstall` を実行します。パッケージを消すとこのスクリプトもなくなります。このスクリプトはデータを消さないので、続けて次の片付けも、パッケージを消す前（手順 3 の前）に行います
- `~/.docker/config.json` と `/root/.docker/config.json` の認証情報の確認は、消す前に手順 4 で行います

rootless の Docker があったときの片付けです（`rootlesskit` は `docker-ce-rootless-extras` に入っているので、パッケージを消す前に行います）。

```bash
dockerd-rootless-setuptool.sh uninstall
ls ~/.local/share/docker
rm -rf ~/.local/share/docker
systemctl --user daemon-reload
loginctl show-user <admin_user> -p Linger
```

- `ls` で中身が Docker のものだけであることを確かめてから消します。消せないファイルがあれば（サブ UID 所有のものなど）、`rootlesskit rm -rf ~/.local/share/docker` が要る場合があります
- `Linger=yes` で、Docker のほかに使っていなければ、`sudo loginctl disable-linger <admin_user>` で戻します。ほかのユーザーサービスが使っているかもしれないときは、残して止まります

### 2. 停止

```bash
sudo systemctl disable --now docker.socket docker.service containerd.service
systemctl is-active docker docker.socket containerd
findmnt -rn -o TARGET | grep -E '/var/lib/(docker|containerd)'
```

Docker が書いた iptables のルールは、手順 7 で再起動するまで残ります。socket も止めます（止めないと、ソケットへのアクセスで起き直ります）。`is-active` がすべて `inactive` で、`findmnt` が空であることを確かめます。マウントされたままのものは消しません。

### 3. パッケージ

```bash
sudo apt-get -s purge docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker-ce-rootless-extras docker-model-plugin
```

上の 7 つは、Docker 公式リポジトリで入れた場合の例です。実際には、手順 1 の `dpkg -l` に出た名前だけを渡します（入っていない名前を渡すと `E: Unable to locate package` で、`-s` ごと失敗します。Debian 標準の `docker.io`・`docker-compose`・`containerd`・`runc` で入れた環境もありえます）。出力の `Purg` が、手順 1 の `dpkg -l` に出たものだけであることを確かめます。Incus・ufw・iptables などが出たら止まります。問題なければ、同じ引数で実行します。

```bash
sudo apt purge <手順 1 の dpkg -l に出たパッケージ名>
```

任意の手順です。使われなくなった依存を片付けるときは、先に候補を見ます（pigz・slirp4netns・git など）。要るものは `sudo apt-mark manual <パッケージ>` で残してから実行します。迷ったら飛ばして構いません。

```bash
sudo apt-get -s autoremove --purge
sudo apt autoremove --purge
```

### 4. データと設定

消す直前に、もう一度中身と大きさを確かめます。

```bash
sudo du -sh /var/lib/docker /var/lib/containerd 2>/dev/null
sudo rm -rf /var/lib/docker /var/lib/containerd
```

手順 1 で `daemon.json` に `data-root` が見つかったときは、そこを消す前に次を確かめます。1 つでも当てはまらなければ止まります。USB SSD のマウントポイントや、Incus のストレージの親を指していると、Incus のデータまで消えるためです。

```bash
sudo ls <data-root>
incus storage list
incus storage show <プール名>
findmnt -R <data-root>
```

- `ls` の中身が Docker のもの（`overlay2`・`containers`・`image`・`volumes`・`buildkit` など）だけであること
- `incus storage list` に出たすべてのプール（`incus storage show <プール名>`）の `source` と `/var/lib/incus` が、`<data-root>` の配下にも、その親にもないこと
- `findmnt -R <data-root>` が空であること。`<data-root>` がマウントポイントそのものなら、止まります

すべて満たしたら、`sudo rm -rf <data-root>` で消します。続けて設定を消します。ただし、その前に認証情報を控えます。`~/.docker`・`/root/.docker` の `config.json` には、レジストリの認証情報が残っていることがあります。値（`auth`）は画面に出さず、レジストリ名と `credsStore`／`credHelpers` の有無だけを見ます。

```bash
jq -r '(.auths // {} | keys[]), (.credsStore // empty), (.credHelpers // {} | keys[])' ~/.docker/config.json
sudo jq -r '(.auths // {} | keys[]), (.credsStore // empty), (.credHelpers // {} | keys[])' /root/.docker/config.json
```

`jq` がなければ、`grep -o '"[^"]*": *{' <config.json>` のようにキーだけを見ます。`"credsStore": "pass"` のような文字列の値は拾えないので、`grep -o '"creds\(Store\|Helpers\)"' <config.json>` も一緒に実行します（値は出ません。`cat` は使いません）。ファイルを消してもトークンは失効しません。使っていたトークンは、レジストリ側（Docker Hub の Personal access tokens など）で失効させます。credential helper を使っていたら、その保存先からも消します。

```bash
sudo rm -rf /etc/docker /etc/containerd /etc/systemd/system/docker.service.d /etc/systemd/system/containerd.service.d
sudo systemctl daemon-reload
rm -rf ~/.docker
sudo rm -rf /root/.docker
```

`/run/docker*`・`/run/containerd` は tmpfs なので、再起動で消えます。`/etc/subuid`・`/etc/subgid` は Incus も使うので触りません。

### 5. apt のリポジトリと署名鍵

場所を実機で確かめてから消します。

```bash
grep -rl 'download.docker.com' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null
grep -rhoiE 'signed-by[=:] *[^] ]+' <上のファイル>
grep -rl '<鍵のパス>' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null
ls /etc/apt/preferences /etc/apt/preferences.d/ /etc/apt/trusted.gpg.d/ 2>/dev/null | grep -i docker
gpg --no-default-keyring --keyring /etc/apt/trusted.gpg --list-keys 2>/dev/null | grep -i docker
```

- 1 つ目で、リポジトリのファイル（`docker.list` か、deb822 形式の `docker.sources`）が分かります
- 2 つ目で、鍵のパス（`/etc/apt/keyrings/docker.asc`・`docker.gpg`、`/usr/share/keyrings/docker-archive-keyring.gpg` など）が分かります。出力には `signed-by=` も含まれるので、パスの部分だけを使います
- 3 つ目で、Docker のファイルだけがその鍵を使っていることを確かめます。ほかでも使っていれば、鍵は残します
- 4 つ目で、ピン留め（`/etc/apt/preferences`・`/etc/apt/preferences.d/`）や、古い構成の `/etc/apt/trusted.gpg.d/docker*` があれば、一緒に消します（`/etc/apt/preferences` は Docker の記述だけを消し、ファイルごと消さないでください）
- 5 つ目で、昔の `apt-key add` で入れた Docker の鍵が見つかったときは、`sudo gpg --no-default-keyring --keyring /etc/apt/trusted.gpg --delete-keys <指紋>` で Docker の鍵だけを消します（`/etc/apt/trusted.gpg` のファイルは消しません）

```bash
sudo rm <リポジトリのファイル> <鍵> <あればピン留めのファイルと trusted.gpg.d のファイル>
sudo apt update
```

`apt update` がエラーなく終わり、`download.docker.com` が出なければ完了です。

### 6. グループ

```bash
getent group docker
sudo gpasswd -d <admin_user> docker
```

グループ自体は消しません。`getent group docker` で、ほかのメンバーが残っていないかを確かめます。いれば、Docker を入れ直したときにその人が root 相当に戻るので、同じく `gpasswd -d` で外すか判断します。効くのは、手順 7 の再起動のあと（次のログイン）からです。

### 7. 再起動の前の確認と再起動

```bash
dpkg -l iptables-persistent netfilter-persistent 2>/dev/null | grep ^ii
ls /etc/iptables/rules.v4 /etc/iptables/rules.v6 2>/dev/null
systemctl is-enabled nftables 2>/dev/null
sudo grep -i docker /etc/nftables.conf /etc/iptables/rules.v4 /etc/iptables/rules.v6 2>/dev/null
```

次のどれかに当たれば、止まって中身を見て決めます。

- `iptables-persistent` か `netfilter-persistent` が `ii` で出る
- `/etc/iptables/rules.v4`・`rules.v6` が存在する（保存したルールは、再起動しても残ります。ufw・Tailscale のルールも混ざりうるので、Docker の行を消せばよいとは限りません）
- `systemctl is-enabled nftables` が `enabled`。`/etc/nftables.conf` は Debian では常にあり、既定は `flush ruleset` で始まるので、有効だと起動の順番しだいで ufw のルールが消えます（Docker とは別の、前からある危険です）。`/etc/nftables.conf` の `flush ruleset` の有無と docker の文字列を見て決めます。`disabled` なら問題ありません

再起動の前に、次を確かめます。

```bash
systemctl is-enabled ssh tailscaled
tailscale status
sudo ufw status | head -1
systemctl is-enabled ufw
```

- `ssh`・`tailscaled` がどちらも `enabled`
- `tailscale status` がログイン済みで、母艦PCが見える
- `ufw` が `Status: active`、`systemctl is-enabled ufw` が `enabled`
- 母艦PCから Tailscale 経由で新しい SSH セッションを開けること（再起動の前の経路確認）

どれかが外れたら再起動しません。`ssh_allow_cidrs` が空の構成では、再起動のあとに Tailscale が戻らないと入れなくなります。

そのうえで、ユーザーが再起動します。再起動のあとは、Tailscale 経由で入り直します。

```bash
sudo systemctl reboot
```

### 8. 外したあとの確認

```bash
dpkg -l | grep -i -E 'docker|containerd|runc'
id <admin_user>
for t in filter nat; do sudo iptables -t $t -S; sudo ip6tables -t $t -S; done | grep -i docker
sudo nft list ruleset | grep -i docker
ip -br link | grep -E 'docker0|br-[0-9a-f]{12}'
sudo ufw status verbose | diff ~/before-ufw.txt -
incus list
incus exec <名前> -- getent hosts deb.debian.org
incus exec <名前> -- apt-get update
```

- `dpkg` が空であること
- `id` に `docker` がなく、`incus-admin` のほかに root 相当のグループ（`lxd`・`disk`・`shadow` など）がないこと。`sudo` は、sudo がパスワードを求める設定なら残ってよい（パスワードなしで sudo できる設定なら root 相当になる。#8 を参照）
- `iptables`・`ip6tables`・`nft` の出力と、`ip -br link` の出力が空であること（trixie の iptables は nft 版なので両方を見ます。`update-alternatives --display iptables` が legacy なら、上の for ループを `iptables-legacy`・`ip6tables-legacy` でも同じように実行します）
- `ufw` の差分がないこと
- `incus list` が `~/before-incus.txt` と、インスタンスの名前と種別が同じであること。`boot.autostart` のないものは再起動で止まっていてよく、IP は変わることがあります
- 起動しているインスタンスで、外へ名前解決と `apt-get update`（Debian のイメージのとき）ができること。止まっていれば、先に `incus start <名前>` します

参考として、次も見ます。

```bash
lsmod | grep br_netfilter
sysctl net.ipv4.ip_forward
```

`br_netfilter` は通常は出ません。出ても、Docker が原因かどうかは `lsmod` の `Used by` などで見ます。`ip_forward` は 1 のままです（Incus がブリッジ作成時に有効にします）。Tailscale を exit node やサブネットルーターに使っているときは、`/etc/sysctl.d/` に設定があるかも確かめてください。

## 注意

- `admin_user` は `incus-admin` グループに入り、root 相当です（Incus のデーモンに全権でアクセスでき、特権コンテナやホストのディレクトリのマウントで root を取れます）。ラズパイ上で `incus` を sudo なしで使うことと、`scripts/make-ui-cert.sh` が sudo なしで trust を登録することのために残しています。詳しくは [docs/architecture.md](docs/architecture.md) を参照してください。`admin_user` の SSH 鍵や、`admin_user` で動くプロセスを奪われると、sudo パスワードなしで root を取られます（sudo をパスワード必須にしても、この経路は塞がりません）
- `ssh_allow_cidrs` は、Tailscale が動く前にロックアウトされないための保険です。Tailscale での接続を確認できたら空にしても構いません
- 反映の前に、締め出されないかを 3 つ確かめ、危ないときは中止します。メッセージに直し方が出ます。確認は既定で有効なので、既存の `group_vars/all.yml` に何も足さなくて構いません
  - 接続しているユーザーが `admin_user` と違う（`base`）: `group_vars/all.yml` の `admin_user` か、`inventory.yml` の `ansible_user`（`~/.ssh/config` の `User` でも可）を合わせます
  - 接続先ポートが 22 でない（`firewall`）: ufw が SSH に許可するのは 22 番だけです。sshd を 22 番で動かして 22 番で流し直すか、`ssh_lockout_check: false` にします
  - 接続元が `ssh_allow_cidrs`（IPv4 のみ）にも Tailscale 経由（接続先がラズパイの `tailscale0` のアドレス）にも当たらない（`firewall`）: `ssh_allow_cidrs` に接続元の範囲を足すか、`inventory.yml` の `ansible_host` を Tailscale のホスト名にします。IPv6 の LAN からの接続や、接続元が取れないときも中止するので、IPv4 か Tailscale 経由で流し直してください。`tailscale0` がない（未ログイン）ときは Tailscale 経由とはみなしません
- 確認が誤判定で止まるときは、`group_vars/all.yml` に `ssh_lockout_check: false` を書くと確認を飛ばせます（既定は `true`）。ufw の今のルールは見ない点に注意してください
- `base` は、`admin_user` が sudo にパスワードを要する状態にします（`/etc/sudoers.d/` の NOPASSWD の行だけを消します。ほかのユーザーの行や `/etc/sudoers` 本体は書き換えません）。外す前に、sudo できなくなる状態や自動で直すと危ない設定があれば、メッセージに直し方を出して中止します。変数での切り替えはなく、常に外します。パスワード・`sudo` グループ・`/etc/sudoers` の既定の行・`-K`・接続ユーザーの確認は、外す行があるときだけ行います（手で外し済みなら飛ばします）。中止する条件と直し方は次のとおりです
  - `admin_user` のパスワードの状態が `P`（設定済み）でない: ラズパイで `sudo passwd <admin_user>` でパスワードを設定します
  - `admin_user` が `sudo` グループにいない: `sudo usermod -aG sudo <admin_user>` で足します。`sudo` グループそのものがないときは、getent のエラーで止まります（通常は起きません）
  - `/etc/sudoers` に `%sudo ALL=(ALL:ALL) ALL`（Debian の既定の行）がない: `sudo visudo` で戻します
  - 接続しているユーザーが `admin_user` でない: `-K` のパスワードの確認（su）の前提なので中止します。`ssh_lockout_check: false` でも確かめます。`admin_user` か `ansible_user` を合わせます
  - `-K` を付けていない、またはパスワードが違う: `-K` を付け、`admin_user` のログインパスワードで流し直します
  - NOPASSWD や Defaults が自動では直せない形で残っている（外す行の有無にかかわらず毎回確かめます）: `/etc/sudoers` 本体の NOPASSWD、グループ指定（`%`）・`ALL`・別名・ユーザーの列挙などで `admin_user` に効きうる NOPASSWD、`Defaults` の `!authenticate`・`exempt_group`・`rootpw`・`targetpw`・`runaspw`。`Defaults !rootpw` のような否定形は中止しませんが、`Defaults ! rootpw` のように `!` と名前の間に空白があると、無害でも中止します。`sudo visudo`（または `sudo visudo -f <ファイル>`）で該当行を消してから流し直します
  - include がある: `/etc/sudoers` の `/etc/sudoers.d` 以外の include、`/etc/sudoers.d` のファイルの中の include（`#include`・`#includedir`・`@include`・`@includedir`）。`sudo visudo`（または `sudo visudo -f <ファイル>`）で該当行を消してから流し直します
  - `/etc/sudoers.d` にシンボリックリンクがある: リンクを実体のファイルに置き換えるか、消してから流し直します
  - 外したあとにパスワードなしで sudo できる経路が残っている: 外したあと、root で `sudo -n -l -U <admin_user>` を実行し、出力に `NOPASSWD`・`!authenticate`・`exempt_group` が残っていれば中止します。コマンドを限った NOPASSWD（`NOPASSWD: /bin/bash` など）も対象です。`sudo -l -U <admin_user>` で確認して、該当の設定を消します
  - `admin_user` として `sudo -k -n true` がパスワードを求めずに通る、または確認に失敗した: 上の出力の文字列照合とは別に、root から `admin_user` として実際に `sudo -k -n true` を試し、パスワードを求められること（終了コード 1 で、stderr に `password is required`）を確かめます。そうならなければ（`runuser` の失敗なども含めて）中止します。`sudo -l -U <admin_user>` で残っている経路を確認して、手で直します。PAM の設定（`/etc/pam.d/sudo` など）は確かめません
  - `sudo -n -l -U <admin_user>` 自体が失敗した（`admin_user` に sudo の権限がないときなど）: 「経路が残っている」とは別のメッセージで中止します。`sudo -l -U <admin_user>` で理由を確認し、権限を直してから流し直します
- cloud-init が初回起動時に NOPASSWD の行を書くことがあり、インスタンスの ID が変わると書き戻されることがあります。書き戻されてから次の反映までは NOPASSWD が残ります。次の反映で再び外れます（cloud-init 自体は止めません）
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
