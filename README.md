# pi-vm

Raspberry Pi を、Tailscale 経由でだけ入れる「自宅用VPS」にする Ansible 構成です。
[Incus](https://linuxcontainers.org/incus/) でコンテナ（対応機種では VM も）を払い出せます。`incus_package` を `incus` にすると WebUI も入り、WebUI から払い出せます。

母艦PCからSSHで設定を流すので、ラズパイ側に Ansible は不要です。

## 構成

| ロール | 内容 |
|---|---|
| base | セキュリティ更新の自動適用、SSH強化（鍵認証のみ・root禁止）、sudo のパスワード必須化（NOPASSWD を外す） |
| tailscale | Tailscale のインストールとログイン |
| incus | Zabbly リポジトリから Incus（`incus_package` が `incus` のときは WebUI も）、初期化、cloud-init 付き default プロファイル |
| ssh2incus | インスタンスへ直接SSHで入るためのツール（任意） |
| firewall | ufw：SSH / Incus（API・WebUI、:8443）/ ssh2incus は Tailscale 経由のみ許可 |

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

引数は固定で、不正な引数は usage を出して終了コード 2 で止まります。`scripts/pi-status.sh services` は各ユニットの状態を表示し、止まっているユニットがあっても失敗にはなりません。出力は `Id=`・`LoadState=`・`ActiveState=`・`SubState=` のブロックがユニットごとに出ます。入っていないユニットは `LoadState=not-found` と出るので、「止まっている」と「ない」を区別できます（ssh2incus を使わない構成では `not-found` になります）。キーチェーンから取り出せないときは、`scripts/keychain-become-pass.sh` の日本語のエラーメッセージ（登録コマンド）が Ansible のエラー文に含まれます。

## 反映後に手作業でやること

1. **Tailscale**：認証キーを使わなかった場合はラズパイで `sudo tailscale up` を実行します。そのあと管理画面で、このマシンの「Disable key expiry」を選びます
2. **クライアント証明書（WebUI・API 用）**（WebUI は `incus` のとき）：母艦PCで `./scripts/make-ui-cert.sh pi@<ラズパイ>` を実行し、できた `certs/incus-ui.pfx` をブラウザに読み込みます（詳細は下）
3. **以降の作業は Tailscale 経由で**：`inventory.yml` の `ansible_host` を Tailscale のホスト名に変えます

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

cloud-init が効くのは `/cloud` 付きのイメージだけです。ユーザー・鍵・タイムゾーンは `group_vars/all.yml` の `instance_*` で決まります。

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
| `config`    | 任意 | Incus の config キーと値の辞書。値は文字列か数値（空（null）は不可）        |

- **書き間違いは作る前に中止します**：知らない項目、名前の規則違反、名前の重複、VM と `incus-base` の組み合わせなどは、Incus のパッケージを入れる前に止まります。`config` の値に引用符なしの `true`・`false` は書けません（`"true"` と書く）。`cpu`・`memory`・`autostart` を書いたときは、`config` に同じキー（`limits.cpu`・`limits.memory`・`boot.autostart`）を重ねて書けません
- **既存には反映しません**：すでにあるインスタンスは作り直さず、設定も変えず、止まっていても起動しません。一覧から消しても削除しません。変えたい・消したいときは `incus` コマンドか WebUI で行います
- **権限を広げる config キーに注意**：`security.privileged`・`raw.lxc`・`raw.apparmor`・`security.syscalls.intercept.*` は、コンテナの隔離を外し、ホスト（ラズパイ）の権限に近づけます。`security.nesting`（コンテナの中で Docker を動かすときなどに使う）も隔離を弱めます。必要なインスタンスだけに、理由をわかったうえで書いてください
- **`config` に秘密の値を書かない**：`environment.*`・`cloud-init.user-data` のパスワードや鍵などは書かないでください。`incus launch` が失敗したときや `-v` を付けたときは、引数（`config` を含む）が出力に出ます（`group_vars/all.yml` にも平文で残ります）
- **取得元と時間**：イメージは images.linuxcontainers.org から取得します（HTTPS と simplestreams の sha256 で確かめますが、GPG 署名は確かめません）。初回は取得に時間がかかります。`images:` 以外のリモートは、先に手で `incus remote add` してください
- **cloud-init**：`/cloud` でないイメージでは、`instance_*` のユーザー・鍵・タイムゾーンが効きません。なお、cloud-init で作られるユーザーは、既存の vendor-data の設定で NOPASSWD の sudo を持ちます（`profiles` に default を含むとき（既定）は、変数で作ったコンテナも同じです）
- **初回は一覧を空で反映するのがおすすめ**：`incus_instances` は空のまま反映し、ufw が有効になってから足して、もう一度反映してください。作成が失敗すると `firewall` まで進まず、ufw が無効のまま残るためです。失敗したときは直して流し直せば、残りのインスタンスと以降のロールが適用されます。プロファイルやイメージが見つからないときは、事前には確かめず `incus launch` の失敗で止まります。作れた分は残ります
- **ドライラン**：`--check --diff` では、作る予定のインスタンスが「作成・起動します」と changed で出ます。2 回目以降は、作成が changed になりません

ssh2incus を入れた場合の接続方法：

```bash
ssh -p 2222 <インスタンス内ユーザー>@<インスタンス名>~<ホストのユーザー>@<ラズパイ>
```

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
