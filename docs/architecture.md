# アーキテクチャ

CLAUDE.md の「アーキテクチャ」「設計方針」の詳しい説明と、その理由をまとめる。

## 全体構成

```
母艦PC（Ansible を実行）
  │ SSH（初回は LAN、以降は Tailscale 経由）
  ▼
Raspberry Pi（Raspberry Pi OS Lite 64-bit / Debian 13 trixie / arm64）
  ├─ sshd（鍵認証のみ・root 禁止・AllowUsers）
  ├─ Tailscale（tailscale0。サブネットルーターとして incusbr0 のサブネットを広告）
  ├─ Incus（Zabbly の stable リポジトリ）＋ WebUI（`incus` のときだけ incus-ui-canonical。API は :8443）
  │    └─ incusbr0 ── コンテナ／VM（cloud-init で初期ユーザー・鍵）
  │         ▲ tailscale0 から incusbr0 へだけ転送を許可（Mac などの tailnet の端末が IP で届く）
  ├─ ssh2incus（任意、:2222）
  └─ ufw（受信は既定で拒否）
```

| ロール      | 役割                                                                                  |
| ----------- | ------------------------------------------------------------------------------------- |
| `base`      | `authorized_keys` の確認、sudo の NOPASSWD を外す、unattended-upgrades、sshd の drop-in による強化 |
| `tailscale` | 公式スクリプトでのインストール、認証キーがあればログイン                              |
| `incus`     | Zabbly の鍵（指紋確認のうえで配置）とリポジトリ、Incus（`incus` のときは WebUI も）、preseed による初期化、cloud-init、変数に書いたインスタンスの作成 |
| `ssh2incus` | `.deb` の取得とインストール、待ち受けポート（`ssh2incus_deb_url` が空なら飛ばす）     |
| `firewall`  | ufw の許可ルール（`ufw_extra_rules` で足したものを含む）と有効化、管理外の受信の許可ルールの警告、`incusbr0` のサブネットの Tailscale での広告（末尾） |

ラズパイには Ansible 関連のものを入れない。設定は `site.yml` 1 本で流し、変数は `group_vars/all.example.yml`（各自は `group_vars/all.yml` にコピー）にまとめる。

## 設計方針とその理由

### ロールの順番（`firewall` は最後）

ufw を有効にすると、許可していない受信はすべて止まる。Tailscale のインターフェース（`tailscale0`）・Incus のブリッジ（`incusbr0`）・ssh2incus のポートがそろう前に有効にすると、許可のルールが意味を持たないか、作業中の SSH が切れるおそれがある。そのため `firewall` は必ず最後に置く。

### ロックアウトを防ぐ

このプレイブックは SSH で流すので、SSH の設定を誤るとラズパイに入れなくなり、SD カードを取り出して直すしかなくなる。そこで次の守りを置いている。

- `base` は、`admin_user` の `authorized_keys` があり空でないことを assert してから、パスワード認証を無効にする
- sshd の設定は元の `sshd_config` を書き換えず、`sshd_config.d/00-hardening.conf` に置く（数字が小さいほど先に読まれ、先勝ちで効く）。置く前に `sshd -t` で検証する
- `firewall` は 22・Incus（API・WebUI、:8443）・ssh2incus を `tailscale0` でだけ許可する。Tailscale がまだ動かない段階のために、`ssh_allow_cidrs`（LAN）からの SSH も許可する（Tailscale で入れると確かめたら空にしてよい）
- 反映の前に、次の確認で、締め出される接続を中止する。`ssh_lockout_check: false` で飛ばせる。既定は `true` で、タスク側で `| default(true) | bool` と読むため、既存の `group_vars/all.yml` に書き足さなくても確認される
  - `base`（sshd の設定を置く前）: 接続しているユーザーが `admin_user` と一致するか。違うと `AllowUsers` で自分が入れなくなる
  - `firewall`（ufw を有効にする前）: 接続先ポートが 22 か（ufw が SSH に許可するのは 22 番だけ）。かつ、接続元 IP が `ssh_allow_cidrs` に入るか、`SSH_CONNECTION` の接続先 IP がラズパイの `tailscale0` のアドレス（プレイの最初に集めたファクト）と一致するか（Tailscale 経由）。外れると、有効にした時点で SSH が切れる

確認の実装方針は次のとおり。

- 接続ユーザーと接続元は `ansible_env`・`ansible_user_id` で取らない。プレイ全体が `become: true` で動くため、ファクトは root のものになり、`SSH_CONNECTION` も sudo で消える。そのため、`become: false` のタスクで `id -un` と `printenv SSH_CONNECTION`（接続元 IP・接続元ポート・接続先 IP・接続先ポートの順）を読む
- Tailscale 経由かどうかは、接続元の範囲ではなく、接続先 IP が `tailscale0` のアドレスと一致するかで決める（ufw の許可が `tailscale0` に絞ってあるのに合わせるため）。`tailscale0` がない（未ログイン）ときは Tailscale 経由とみなさない
- `ssh_allow_cidrs` の IPv4 の範囲の判定は、Jinja で IP を整数にして行う（`ansible.utils` や netaddr のような依存を増やさない）。プレフィックス長が不正な要素（`/abc`、`/33` など）と IPv6 の要素は判定に使わない（届かない扱い）
- Tailscale 以外の IPv6 の接続元や、接続元が取れないとき（ローカル接続など）は、判定できないので中止する。誤判定で止まるときは `ssh_lockout_check: false` にする

限界として、IP とポートだけで判定し、ufw の現在のルールは読まない。反映済みのラズパイで、古い許可のルールが残っていて実際は届くときでも、`ssh_allow_cidrs` に入らなければ止まることがある（このときも `ssh_lockout_check: false`）。

例外として、`ufw_extra_rules` にユーザーが書いたルールは、上の方針（`tailscale0` だけ＋`ssh_allow_cidrs`）の外にある。利用者が自分の責任で足す許可なので、ロックアウトの確認（`ssh_allow_cidrs` と `tailscale0` のアドレスでの判定）には使わない。22 番を接続元を限らずに書くと、SSH が恒久的に広く開く。既定は空で、example の例もコメントアウトしてある。

### 管理外の受信の許可ルール（警告する・消さない）

ufw に残った、プレイブックが入れていない受信の許可ルール（以前に手で `ufw allow` したものなど）は、LAN などから意図せず届く経路になりうる。そこで `firewall` は、ufw を有効にする前に読み直す `ufw show added` と比べて、管理外のものを警告する。自動では消さない（反映済みのラズパイのルールを勝手に消すと、使っている経路が切れるおそれがあるため）。残すルールは変数 `ufw_extra_rules` に書かせ、要らないルールは、警告に出す `sudo ufw delete ...` でユーザーが消す。

- **対象の範囲**: `allow`・`limit` の受信のルール。`route`（転送）・`deny`・`reject`・送信（`out`）のルールは対象外。送信の判定は正規表現 1 本（`^ufw (allow|limit)( log| log-all)? out( |$)`）で行うので、これで拾えない書式は限界になる。`out` は `log` の前後どちらの順番でも除く（確認した範囲では、実機に該当するルールはない）
- **書式に直して比べる方式**: プレイブックが入れるルール（`tailscale0` の 22・Incus・ssh2incus、`ssh_allow_cidrs` の 22、`incusbr0`、`ufw_extra_rules`）を、`ufw show added` の行と同じ書式の文字列（`ufw allow in on tailscale0 to any port 22 proto tcp` など）に直し、`show added` の行がその一覧にないものを管理外とする。`interface`・`src` がなくポートだけのときは短い形（`ufw allow 22/tcp`）、それ以外は長い形（`in on` → `from` → `to any port` → `proto`。any の側は省く）にする
- **アドレスの正規化**: IPv4 は、ufw がホスト部を落とすので、Jinja の整数計算でネットワークアドレスにそろえて比べる（`ssh_allow_cidrs` にホスト部付きの値があっても、誤って警告しないため）。`/32`・`/128` は外し、`0.0.0.0/0`・`::/0` は any（空）とする。IPv6 の省略形の違いやホスト部の違いは正規化しない（`ufw_extra_rules` には省略した正規の形・ネットワークアドレスで書いてもらい、そうでないと警告に出る）。ドット形式のネットマスクなど、正規化できない形は、`ufw_extra_rules` では検証で止める。`ssh_allow_cidrs` の IPv6 も正規化しないので、ネットワークアドレスで書く（ufw の表示と違うと警告に出る。IPv6 で ufw がホスト部を落とすかは未確認）。`ssh_allow_cidrs` では any にせず元の文字列のまま照合する（合わなければ警告に出る側に倒す。any にすると、別のルールと取り違えて警告を見逃すため）
- **comment の除去**: `show added` の行末の `comment '...'` を除いて比べる。変数のルールは comment なしで入れるので、comment 付きの既存ルールと同じ内容を変数に書くと、1 回 changed になる可能性がある（未確認）
- **入力の検証は先頭で止める**: `ufw_extra_rules` の書き方の誤り（知らないキー・値の範囲・全許可のルールなど）は、`roles/firewall/tasks/extra_rules_validate.yml` の assert で止める（`incus_instances` の検証と同じ考え方）。検証は `firewall` の先頭に加えて、`base` ロールの先頭でも行う（ラズパイに何かを入れる前に止めるため。`firewall` が最後のロールなので、そこだけだと、ufw が無効のまま残る。ロールの順番は変えない）
- **書けないルール**: `src` のプレフィックス長 0（`any`・`0.0.0.0/0`・`::/0` のほか `10.0.0.0/0`・`::1/0` なども。ufw が any に正規化し、全許可になるため）とプレフィックスの先頭ゼロは止める。`interface` は `port` と一緒にだけ書ける。`interface` だけのルールは、その経路の全ポートが開き、公開範囲が広がりすぎるため止める。そのため、既存の `ufw allow in on wg0`（wg0 からの全ポート許可）は変数に書けず、警告に出続ける。残すなら、ポートを指定したルール（例 `{ interface: wg0, port: "51820", proto: udp }`）に置き換え、元のルールは警告の `sudo ufw delete ...` で消してもらう
- **固定のルールに似た行は消すコマンドに入れない**: 管理外の行のうち、行全体が固定のルールの形に完全一致するもの（`tailscale0` は 22・WebUI・ssh2incus のポートの形だけ、`incusbr0` はポートなしの形だけ、`ssh_allow_cidrs` の 22 番はアドレスの完全一致）は、書式の推論の違いで固定のルールが誤って管理外になっているおそれがある。消すとロックアウトや転送の遮断になるので、消すコマンドの一覧から外し、「次の行はプレイブックの固定のルールと似ているため、消すコマンドは出しません。固定のルールと違う許可なら、中身を確かめてから消してください」という趣旨の文言で別の行に出す。それ以外（手で足した `in on incusbr0 to any port 8443`、`from 192.168.0.0/16 to any port 22`、`in on tailscale0` の全ポートなど）は通常の管理外として、消すコマンド付きで出す。`ssh_allow_cidrs` に IPv6 の要素があるときは、IPv6 のアドレスからの 22 番の行も固定のルールに似た行に入れる（IPv6 はホスト部を正規化しないので、ずれても SSH を消すコマンドを出さない）。管理外が 0 件で、固定のルールに似た行だけのときは、案内文を出さない
- **check モード**: 特別な扱いは要らない。照合先には、変数のルールが実際に入っているかに関係なく入れるので、書いたばかりのルールに当たる既存の行は誤って警告されない。まだないルールは `show added` に出ないので、警告にも出ない
- **警告の形**: debug で出し、changed にも失敗にもしない。管理外の件数と、1 件 1 行の `sudo ufw delete ...` を出す（固定のルールらしい行は、上のとおり別の行に出す）
- **限界**: `ufw show added` の書式は推論で、固定のルールが警告に出たら書式の直し方（`fmt`）が違うので直す（動作確認で、固定のルールが、警告（消すコマンドの一覧）にも「似た行」の別行にも 1 件も出ないことを確かめる。書式の推論がずれた固定のルールは、似た行の別行に出るため）。app 名のルール（`ufw allow OpenSSH` など）は変数で書けず、常に警告に出る。IPv6 の省略形の違い・ホスト部の違い、送信・log 付きの特殊な書式は拾えないことがある。変数の書き方の検証は、`base` の先頭が `import_tasks` で `firewall` の `extra_rules_validate.yml` を静的に取り込む（`include_role` だと、ロールの重複排除で `firewall` 側が飛ばされるおそれがあるため使わない）ので、assert は 1 か所だけ直せばよい。`base` 側の取り込みが残っていることを確かめる。community.general.ufw が `from any to any` を付けて実行しても、ufw が正規化する前提に立っている

### sudo をパスワード必須にする

`base` は、最初に `/etc/sudoers.d/` の `admin_user` の NOPASSWD の行を消し、sudo にパスワードを要する状態にする（`roles/base/tasks/sudo.yml`）。

- **理由**: NOPASSWD だと、SSH の鍵だけで root になれる。鍵が漏れた場合や、エージェントの実行経路の乗っ取りで被害が root まで届く。パスワード必須にして塞ぐのは sudo の経路だけで、`incus-admin` グループ経由の経路は残る（下の「範囲外」を参照）。「エージェントによる実機の確認」の守りの 3 段目（ラズパイを `NOPASSWD` にしない）を、初回の反映以降はプレイブックで保つ
- **置き場所**: `base` の `authorized_keys` の assert の直後、apt と sshd の drop-in より前。確認をすべて変更前に終わらせるため。sudo のタスクが失敗しても、sshd の設定が通知した handler が宙に浮かない（後ろに置くと、失敗した回で reload されず、次の回は変更なしになって reload されないまま残る）。sshd・ufw は触らないので、ロックアウトには関係しない
- **消す範囲**: ユーザー欄が `admin_user` 1 つだけの NOPASSWD の行。ほかのユーザーの行や、ファイルの中のほかの行・コメントは残す。中身が空になったファイル（`010_pi-nopasswd` など）は残す。`/etc/sudoers` 本体は書き換えない
- **行だけを消す理由**: ファイルごとの退避や置き換えより、`90-cloud-init-users` のようにほかの行が入るファイルを壊さない。`visudo -cf` で検証してから書く
- **自動では外さずに中止するもの**: 本体の NOPASSWD、グループ指定（`%`）・netgroup（`+`）・`ALL`・別名・uid・ユーザーの列挙など `admin_user` に効きうる NOPASSWD の行、`Defaults` の `!authenticate`・`exempt_group`・`rootpw`・`targetpw`・`runaspw`（`Defaults !rootpw` のような否定形は中止しない）、`/etc/sudoers` の `/etc/sudoers.d` 以外の include、`/etc/sudoers.d` のファイルの中の include（`#include`・`#includedir`・`@include`・`@includedir`）、`/etc/sudoers.d` のシンボリックリンク。どれも自動で直すと、ほかの設定を壊すおそれがあるため、直し方を出して止める。直し方は、行は `sudo visudo`（sudoers.d のファイルなら `sudo visudo -f <ファイル>`）で消す、シンボリックリンクはリンクを実体のファイルに置き換えるか、消す
- **事前検出の範囲と限界**: 事前の検出は正規表現で、行の継続（`\`）・別名の中身・include の入れ子は解かない。誤検出は安全側に倒しており、`Defaults ! rootpw` のように `!` と名前の間に空白がある否定形は、無害でも中止する。PAM の設定（`/etc/pam.d/sudo` の `pam_permit` など）は確かめない（範囲外。既定の PAM はパスワードを求め、書き換えるには先に root が要る）
- **外したあとの `sudo -l -U` の確認**: 事前検出の取りこぼしに備え、外したあとに、root で `sudo -n -l -U <admin_user>` を実行し、出力に `NOPASSWD`・`!authenticate`・`exempt_group` がないことを毎回確かめ、あれば中止する。sudo 自身の解釈で見るので、行の継続・別名・include の入れ子・コマンドを限った NOPASSWD（`NOPASSWD: /bin/bash` など）も拾える。`sudo -n -l -U` 自体が失敗したとき（`admin_user` に sudo の権限がないときなど）は、別のメッセージで中止する
- **runuser による確認**: 上の出力の文字列照合に頼らず、root から `/usr/sbin/runuser -u <admin_user> -- /usr/bin/sudo -k -n true` を実行し、`admin_user` として、sudoers の判定でパスワードを求められること（終了コード 1 で、stderr に `password is required`）を、認証のキャッシュを使わずに実際に確かめる（`-k` でキャッシュを捨て、`-n` で入力を待たない）。通ってしまえば中止する
- **外す前の確認（外す行があるときだけ）**: パスワードの状態が `P` であること、`sudo` グループに入っていること、本体に Debian の既定の `%sudo` の行があること、接続ユーザーが `admin_user` であること、`-K` のパスワードが正しいことを確かめる。外したあとに sudo できなくなるのを防ぐため。手で外し済みなら飛ばす。`sudo` グループそのものがないときは、assert ではなく getent のエラーで止まる
- **毎回行う確認**: 本体・sudoers.d の経路の確認（上の「自動では外さずに中止するもの」）は、外す行の有無にかかわらず毎回行う
- **su で確かめる理由**: `-K` のパスワードが正しいかを、外す前に確かめる。NOPASSWD が効いている間は、sudo ではパスワードの正否が分からない。一般ユーザーが自分に su するとパスワードを聞かれ、Ansible が `-K` の値を渡す。sudo も同じパスワードで認証するので、外したあとに sudo が通るかを前もって確かめられる。接続ユーザーが `admin_user` であることが前提（違えば中止する。`ssh_lockout_check: false` でも確かめる）。付け忘れ・誤りなら、sudoers を変えずに中止する
- **後続の become が失敗しない根拠**: Ansible の sudo の become は、パスワードがあると `-n` を外してプロンプトつきで起動し、聞かれたらパスワードを渡す。sudo は起動のたびに sudoers を読み直すので、外した次のタスクからパスワードを聞かれ、Ansible が答える。認証のキャッシュ（Debian は `timestamp_type=tty`）には頼らない。handler も同じ
- **check モード**: 読み取り（探索・`getent`・`slurp`）はそのまま動き、`passwd -S`・`id -un`・su の確認・`visudo`・`sudo -n -l -U`・`runuser ... sudo -k -n true` は `check_mode: false` で実行する。消える行は diff に出る。外したあとの確認は、行が残っている check の間は飛ばす
- **cloud-init の書き戻し**: cloud-init の `users-groups` は per-instance で、インスタンスの ID が変わらない限り再実行されない（ラズパイ本体の cloud-init の話。Incus のインスタンスは「既存のインスタンスへの影響」を参照）。再実行されて行が足し直されても、書き戻されてから次の反映までは NOPASSWD が残り、次の反映で再び外れる。cloud-init を止めることは範囲外とする
- **範囲外**: `incus-admin` グループ（root 相当）経由の経路は、sudo をパスワード必須にしても残る（残す理由は「エージェントによる実機の確認」の「残る弱点」の `incus-admin` を参照。`docker` グループはラズパイ本体の Docker を外したので対象外）。この確認は認証ログに記録が残る（su、`sudo -n -l -U`、`runuser ... sudo -k -n true` の実行）

### check モードで動く

手順として `--check --diff` での確認を前提にしているため、check モードで最後まで流れる必要がある。

- 状態を読むだけのコマンドは `check_mode: false` で実際に実行し、`changed_when: false` で変更扱いにしない
- check モードでは入っていないパッケージや取得していないファイルに依存する手順（`.deb` のインストールなど）は `when: not ansible_check_mode` で飛ばす
- インスタンスの一覧を取る `incus list` は、Incus が未導入の初回ドライランでは失敗するので、既存を空とみなして全件を「作る予定」にする。check モードでは `command` が skipping になるため、作る予定は check モードだけ動く `debug`（`changed_when: true`）で changed として出す
- 広告のログイン状態は、`firewall` の中で `tailscale status --json`（`check_mode: false`）を読み直して決める（この実行で `tailscale up` したあとでも広告できる）。check モードで、この実行でログインする予定のときは、未ログインとして debug を出して飛ばす
- 広告の要否は `tailscale debug prefs`（`check_mode: false`）で読んだ `AdvertiseRoutes` で決める。広告する予定は、check モードだけ動く `debug`（`changed_when: true`）で changed として出す。古い ufw のルールを消す要否は、`ufw show added`（`check_mode: false`）で決める（存在しないルールの delete が、毎回 changed に見えるのを防ぐ）
- 管理外の ufw のルールの警告は、新しく読まず、ufw を有効にする前に読み直した `ufw show added`（`check_mode: false`）を使う。変数のルールは、実在するかに関係なく照合先に入れるので、check モードでも誤警告にならない（詳しくは「管理外の受信の許可ルール」）
- `docker: true` の既存のインスタンスの中の状態（パッケージ・`docker.service`・`docker` グループ・cloud-init）は、`incus exec` で読んで（`check_mode: false`）足りない予定を判断し、予定は check モードだけ動く `debug`（`changed_when: true`）で changed として出す

### 冪等性

`command` モジュールは毎回「変更あり」になるので、先に状態を読んで実行の要否を決める。

- `docker: true` の既存のインスタンスは、中の状態（パッケージ・`docker.service`・`docker` グループ）を `incus exec` で読み、足りないものだけを apt・systemctl・usermod で直す。そろっていれば 2 回目は changed が 0

- `incus storage show default` が成功すれば初期化済みとみなし、`incus admin init --preseed` を飛ばす
- default プロファイルの今の `cloud-init.vendor-data` と `vendor-data.yml.j2` の描画結果を比べ、違うときだけ設定する
- `incus list --format csv --columns n` を 1 回実行して既存のインスタンス名（VM も含む。default プロジェクト）を取り、`incus_instances` のうちまだないものだけを `incus launch` で作る
- `tailscale status --json` の `BackendState` が `Running` なら `tailscale up` を飛ばす
- `tailscale debug prefs` の `AdvertiseRoutes`（`0.0.0.0/0`・`::/0` の exit node は除く）に `incusbr0` のサブネットがなければ、既存のルートとの和集合を `tailscale set --advertise-routes=` で設定する（`set` は渡したルートで置き換えるので、ほかの広告済みのルートを残すため）。`tailscale debug prefs` が失敗した、または出力が JSON でないときは、`tailscale set` を実行せずに中止する
- `ufw show added` に `ufw route allow out on incusbr0` と完全一致する行があるときだけ、そのルールを `delete` する（`tailscale_advertise_incus_subnet` に関係なく行う）。delete は完全一致の 1 行だけで、ほかの形の消し残しは警告のみ
- Tailscale は `/usr/bin/tailscale` があれば、インストールスクリプトの取得とインストールの両方を飛ばす（`/tmp` は再起動で消えるため、取得物の有無では判定しない。`creates: /usr/bin/tailscale` は保険で残す）

### 外部からの取得と秘密の値

- Zabbly の署名鍵は、`uri` で読むだけで取得（ファイルには置かない）→ `gpg --show-keys --with-colons` に stdin で渡して指紋を取得 → 公式の値（assert に直書き）と一致しなければ中止 → 一致したときだけ `copy`（`content`）で `/etc/apt/keyrings/zabbly.asc` に置く、の順にする。指紋の確認は check モードでも実行し、すり替わった鍵がディスクに残らない。置くのは中身が変わったときだけで、`--diff` に差分が出る。`get_url` を使わないのは、check モードでは HEAD で取るため本文が空になり、既存の鍵と一致せず毎回変更扱いになるため。ssh2incus の `.deb` は `get_url` のまま（`ssh2incus_deb_url` が空なら飛ばす）
- 変数で作るインスタンスのイメージ（既定 `images:debian/13/cloud`）は、Incus の組み込みの既定リモート images.linuxcontainers.org（simplestreams）から取得する。HTTPS と simplestreams の sha256 で確かめるが、GPG 署名は確かめない。この取得元を受け入れている（`images:` 以外のリモートは手で足す）
- Tailscale の認証キーは `TS_AUTHKEY` 環境変数からだけ読み、`tailscale up` のタスクには `no_log: true` を付ける。ファイルには書かない
- クライアント証明書（`certs/`）、`inventory.yml`、`group_vars/all.yml` は gitignore 対象

### Incus のパッケージと cloud-init

- `incus_package` は、メモリの少ない機種（Pi 3B+ / 4）では `incus-base`（コンテナのみ）、Pi 5（8GB 以上）では `incus`（VM も）を選ぶ
- WebUI（`incus-ui-canonical`）は `incus_package` が `incus` のときだけ入れる。Zabbly の `incus-ui-canonical` は `Depends: incus` で、`incus-base` を選んでも WebUI を入れると `incus`（qemu 同梱などで、`incus-base` より約 650 MB 増える）が入ってしまうため（Zabbly stable trixie arm64 1:7.7 で、`--no-install-recommends` のとき `incus-base` だけは 63 件約 326 MB、`incus-base`＋`incus-ui-canonical` は 120 件約 976 MB）。`incus_package` は `incus-base`・`incus` 以外だと assert で止まる
  - 案 A（`incus` のときだけ WebUI）を選んだ理由: 変数を増やさずに済む。常に `incus` を入れると、メモリや容量の少ない機種で容量が増え、#2 の狙い（Recommends を入れず容量と書き込みを抑える）に反する。WebUI の静的ファイルだけを展開する方法は、dpkg の依存を迂回するので採らない
  - `incus_https_address` と、ufw の WebUI ポート（8443、`tailscale0` だけ）の許可は、`incus-base` でもそのまま。WebUI がなくても API は `core.https_address` で待ち受け、`scripts/make-ui-cert.sh` で登録した証明書で、母艦PCから `incus remote add` などが使える。`incus_https_address` を空にするのは避ける（`firewall` がポートを取り出せず失敗するおそれがある）
  - 反映済みのラズパイで `incus-base` に変えても、以前の反映で入った `incus`・`incus-ui-canonical` は消さない（プレイブックはパッケージを消さない）
- Incus と WebUI は、おすすめパッケージ（Recommends）を入れずに入れる（`install_recommends: false`）。Recommends の大半は VM の画面・音声・動画向け（ffmpeg 系、GStreamer のプラグイン、Mesa のドライバ、フォント、PulseAudio など）で、自宅 VPS として使う範囲では要らず、入れると SD カードへの書き込みと容量が増える（書き込み量が多いと、SD カードや電源が弱い機種では反映が途中で止まりパッケージが壊れうる）。コンテナ・VM に要るもの（attr・squashfs-tools・dnsmasq-base・nftables・apparmor・fuse3 など）は必須の依存（Depends）で入る
  - Recommends でだけ入るものは、今のところ明示して足していない。理由は、Pi OS Lite にもとからある（openssh-client・dbus・procps・systemd-timesyncd・gpg など）、先に動く `base` ロールの ufw が入れる（iptables）、使わない機能のもの（sshfs。`incus file mount` 用）のどれかだから。要るものが見つかったら、apt の `name` に明示して足す
- default プロファイルの cloud-init vendor-data で、インスタンスの初期ユーザー・SSH 鍵・タイムゾーン・ロケールを決める。効くのは `images:.../cloud` のイメージだけ

#### ロケール

- **原因**: `images:debian/13/cloud` で vendor-data の `locale: ja_JP.UTF-8` が失敗していた（#4 から。docker の有無に関係なく、新規の全インスタンス）。cloud-init は `locale-gen ja_JP.UTF-8` → `update-locale` を実行するが、Debian の locale-gen は引数を無視し、`/etc/locale.gen` のコメントを外した行だけを生成する。何も生成されないので、update-locale が exit 255 になる
- **`write_files`（append）で追記する**: vendor-data の `write_files` で `/etc/locale.gen` の末尾に `<locale> UTF-8` を追記する。write_files は init 段階で動き、locale（config 段階）より先に済む。once-per-instance（そのインスタンスの初回だけ動く）で、シェルを使わない
- **`C.UTF-8` のときは追記しない**: `C.UTF-8` は glibc 内蔵で生成が要らない
- **採らなかった案**: bootcmd（起動のたびに動くので、vendor-data を変えていなくても既存のインスタンスの起動で毎回動き、once-per-instance より影響が広い）、`/etc/locale.gen` の上書き（en_US などの行が消える）、`locale_configfile`（生成に関係しない）、`locales-all`（user-data の `packages` に負ける）
- **入力の検証**: ロールの先頭の assert で、`locale` を `言語_地域.UTF-8`（@修飾可）か `C.UTF-8` に限る。`ja_JP.utf8`・`en_US` などは中止する（追記する行が、`/etc/locale.gen` の書式として正しくなくなるため。vendor-data（YAML）への注入も防ぐ。改行・引用符・`:` を通さない）。`locale` 以外の vendor-data の入力も、同じ先頭の assert で検証する（#20）
  - `timezone`: 正規表現 `^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*` に合い、ラズパイの `/usr/share/zoneinfo/<名前>` が通常ファイルとして実在すること（シンボリックリンクはたどる（`follow: true`）。Debian 13 の `UTC`・`Japan` などの別名も、リンク先が通常ファイルなら通る。ディレクトリ・壊れたリンクは止まる）。zoneinfo にはあるがタイムゾーンではない名前（`localtime`・`posixrules`・`Factory`・`leapseconds`・`leap-seconds`・`SECURITY`）も不可。存在しない名前だと、cloud-init の timezone が失敗するため
  - `instance_user`: `^[a-z_][a-z0-9_-]{0,31}`（英小文字か `_` で始まり 32 文字まで）。`y`・`n`・`yes`・`no`・`on`・`off`・`true`・`false`・`null`・`root` は不可（YAML が真偽値・null と読む、または root を作ってしまうため）
  - `instance_ssh_keys`: 文字列のリスト（文字列 1 つも可）で、パスを展開したあとの各行（鍵の行）が印字できる ASCII（0x20〜0x7e）だけであること（パスは次項）（日本語・絵文字のコメント、タブ、改行は不可。BMP 外の文字は `to_json` がサロゲートペアを出し、cloud-init の YAML の扱いで鍵が入らないおそれがあるため。ほかの文字も、cloud-init の YAML の扱いで予期しない結果になるのを避けるため、一律に ASCII に絞る）、`^(ssh|ecdsa|sk)-\S+ \S+( .*)?` で始まること（鍵の種類から始まる。options 付きの行は不可）。空リストは可で、そのときは vendor-data に `ssh_authorized_keys:` の行ごと出さない（cloud-init で null にならないようにするため）
  - `instance_ssh_keys` のパス: 要素が `~/` か `/` で始まるときはパスとして、母艦PC（コントローラー）で読む（ラズパイではない。`~` はコントローラーのホーム）。`~ユーザー名`・制御文字・`$` を含むものは不可。相対パスはパスとして扱われず、鍵の形のエラーで止まる。ファイルを読む前に、先にパスの形（`.pub` で終わる）と有無を assert で確かめる。`.pub` に限るのは、秘密鍵のパスを書き間違えても、読み込まずに止めるため。文字列 1 つはリスト 1 要素として扱う。読んだ中身は、空行と `#` の行を除いて 1 行ずつ鍵にし、上の規則にかける。鍵が 1 つもない（空・コメントだけ）、秘密鍵の中身（`PRIVATE KEY`・`PuTTY-User-Key-File`）が入っているときも止める。どの失敗も鍵の中身は表示しない
  - 読んだ結果は、ロールの先頭で `incus_ssh_keys`（ロール内で導く変数。`group_vars` には置かない）にそろえ、テンプレートはそれを使う。中身を持つ `set_fact`（鍵ファイルの中身を読む分と、一覧にそろえる `incus_ssh_keys_src` の分。秘密鍵を行のまま貼っても `-v` で出ないようにする）には `no_log: true` を付け、assert には付けない（付けると `fail_msg` も隠れ、原因が分からなくなるため。assert の失敗で出るのは式の文字列と `fail_msg` だけで、鍵の中身は出ない）。既定値（鍵の行のリスト）では描画結果は変わらない。`--start-at-task` で `鍵ファイルを読む` より後から始めると `incus_ssh_keys` が未定義で止まる（安全側。テンプレートに default は足さない。足すと鍵のない vendor-data でプロファイルが上書きされうるため）
  - develop までは、文字列のパスを `for` で回し、1 文字ずつ鍵にしていた。パスを書いていた環境で作ったインスタンスには正しい鍵が入っていない（sshd は 1 文字の行を無視するので害はないが、その鍵では入れない）。修正後は正しい鍵が入るので vendor-data が 1 回書き換わる（新しく作るインスタンスにだけ効く）
  - vendor-data への埋め込みは、鍵だけ `to_json` を通す。`timezone`・`instance_user` は assert 済みなので素のまま。ここを `to_json` にすると、既定値でも描画結果が変わり、default プロファイルが書き換わってしまうため。鍵は ASCII に限ってから二重引用符の文字列にするので、`"`・`\` を含まなければ従来の `"..."` と同じ描画になり、含むときだけ描画結果が 1 回変わる。また、`instance_ssh_keys` を空のリストで運用している場合も、この変更で描画結果が 1 回変わる（行ごと出さなくなるため）。どちらも既存のインスタンスには効かないので害はない
- **check モード**: default プロファイルの cloud-init を書き換える予定は、check モードだけ動く debug で changed として見せる
- **既存のインスタンスへの影響**: vendor-data を書き換えても、既存のインスタンスには効かない。2026-12-13 に実機（Raspberry Pi 5、Incus Zabbly stable、`images:debian/13/cloud`、コンテナと VM の両方）で確かめた
  - cloud-init は NoCloud のシード `/var/lib/cloud/seed/nocloud-net/meta-data` を読み、`instance-id` はインスタンス名（`local-hostname` も名前）
  - プロファイルの vendor-data を書き換えると、Incus の `volatile.cloud-init.instance-id` は変わる。しかしこのイメージの cloud-init はそれを使わない。再起動しても instance-id は名前のままで、`/var/lib/cloud/instances` は 1 つのまま、once-per-instance のモジュール（users・ssh・timezone・write_files など）は再実行されない（timezone は初回の値のまま、ホスト鍵も同じ、errors なし）
  - 以前（#5）は「instance-id が作り直され、既存も次の再起動で初回扱いになる」と考えていたが、誤りだった。#20 では、instance-id を保つ案（記録・復元）と、`ssh_deletekeys: false` でホスト鍵を保つ案を考えたが、前提が実機で否定されたので採らなかった
  - ほかのイメージは、instance-id の取り方がイメージ・データソースで違いうるので確かめていない。将来ほかのイメージを既定にするときは、同じ確認をする
  - `instance_ssh_keys` から外した鍵は、既存のインスタンスにも残る（cloud-init は `authorized_keys` に追記するだけ）。失効は各インスタンスの中で `~/.ssh/authorized_keys` から消して行う。既存のインスタンスから `incus copy`・スナップショットで作ったものは、元の `authorized_keys` の鍵も引き継ぐので、失効させる鍵はコピー元からも消す
  - 既存のインスタンスへ反映する方法（中の管理）は #19 の範囲
  - ドライランでは、check モードだけ動く debug（タスク名「default プロファイルの cloud-init を書き換える予定（check モード）」）が、効くのは新しいインスタンスだけだと案内する
  - 新しい設定が最初から効くのは新しいインスタンス（`incus copy`・`rebuild` も新しい扱い。`incus copy` は新しい instance-id（インスタンス名）で初回扱いになり、中身（`authorized_keys` を含む）は引き継ぐ。`rebuild` はイメージから作り直すので引き継がない）。修正前に作ったインスタンスの直し方は README の「失敗したとき」

#### SSH サーバー

- **理由**: 実機で、`images:debian/13/cloud` には `openssh-server` が入っておらず（dpkg が `un`、22 番で待ち受けていない）、鍵が入っていても SSH で入れなかった。default プロファイルの vendor-data に `package_update: true`・`packages: [openssh-server]` を足し、作るインスタンスに SSH サーバーを入れる。変数は足さず、常に入れる（default プロファイルを使う `/cloud` のインスタンス）
- **drop-in で鍵認証だけにする**: vendor-data の `write_files` で `/etc/ssh/sshd_config.d/00-pi-container.conf`（`PasswordAuthentication no`・`KbdInteractiveAuthentication no`・`PermitRootLogin no`）を置く。write_files は init 段階で、`openssh-server` の導入（final 段階）より前に済む。`00-` で、ほかの drop-in より先に読まれ、sshd は最初に出た値が効く。パスワード認証の無効化は drop-in だけが担い、vendor-data に cloud-init の `ssh_pwauth` は書かない（下の「採らなかった案」）。cloud-init は、`ssh_pwauth` が未指定なら `sshd_config` に触れない前提。イメージ側の `/etc/cloud/` に `ssh_pwauth` がないことが条件で、`images:debian/13/cloud` では、ないこと、`sshd_config` が標準（`Include` あり）で drop-in が効くこと（`sshd -T` で `passwordauthentication no`・`kbdinteractiveauthentication no`・`permitrootlogin no`）を、2026-12-14 に実機で確かめた。`AllowUsers` は書かない
- **マージと docker の user-data**: user-data と vendor-data はトップレベルのキーごとに user-data が勝ち、リストもつなげず置き換える。そのため `docker: true` の user-data（`packages`・`package_update` を使う）が勝つと、vendor-data の `openssh-server` が消える。`docker-user-data.yml.j2` にも `openssh-server` を重ねる（`profiles` に default を含むときだけ。default を外すと drop-in もユーザー・鍵も付かず、Debian の既定（パスワード認証が有効）の sshd だけが入ってしまうのを避ける）。これが「user-data と vendor-data はキーを重ねない」の例外
- **採らなかった案**: vendor-data の `runcmd`（docker の user-data の `runcmd` が勝つ）、`bootcmd`（起動のたびに動く。ネットワーク前のおそれ）、user-data が使わないキーでの迂回（複雑）、変数での切り替え、cloud-init の `ssh_pwauth: false`（`images:debian/13/cloud` の実機で確認した不具合。config 段階で、まだない `/etc/ssh/sshd_config` を `PasswordAuthentication no` の 1 行だけで新しく作り、final 段階で入った `openssh-server` は既存の `sshd_config` を保持するため、Debian 標準の設定（`Include` 付き）が置かれず、drop-in `00-pi-container.conf` が読まれなかった。そのため書かない）。なお、未指定なら cloud-init は `sshd_config` に触れない前提で、イメージ側の `/etc/cloud/` に `ssh_pwauth` がないことが条件。`images:debian/13/cloud` では、ないこと、`sshd_config` が標準（`Include` あり）で drop-in が効くことを確かめた。
- **SSH サーバーが入らない場合**: `/cloud` でないイメージと、default を含めないプロファイルでは、SSH サーバーは入らない
- **自分の user-data**: `config` に自分の `cloud-init.user-data` を書いて `packages` を使った人は、vendor-data の `packages` が負けるので、`openssh-server` も自分で書く（`packages` の有無は検証しない）。トップレベルに `write_files` を書くと、vendor-data の `write_files`（sshd の drop-in とロケール）が丸ごと負けて消え、パスワード認証が有効な Debian 既定の sshd が開きうるため、先頭の assert で中止する（`roles/incus/tasks/instances_validate.yml`）。ファイルは `runcmd` などで書く。判定は YAML として読まず正規表現で行い、`cloud-init.user-data` が、先頭の空白・空行を取り除いたあとに `#cloud-config` で始まり（大文字・小文字は区別しない）、行頭（インデントなし）に `write_files` キー（引用符 `"` `'` 付き、コロンの前の空白も含む）があると止める（ユーザーの決定）。止めない範囲: `{write_files: ...}` のフロー形式、YAML のアンカー・マージキー（`<<`）・明示キー（`?`）など行頭以外でトップレベルのキーを作る書き方、`#cloud-config` 以外の形式（`#include`・MIME multipart・`#!` のスクリプト）。これらでは drop-in などが消えうる。
- **自分の user-data の `ssh_pwauth` も止める**: 行頭の `ssh_pwauth` キーも、`write_files` と同じ条件（`#cloud-config` で始まる user-data の行頭）で先頭の assert により中止する（ユーザーの決定）。cloud-init が `openssh-server` より先に `sshd_config` を 1 行で作り、標準の設定（`Include`）が入らず drop-in が読まれなくなる（`true` ならパスワード認証が開く）ため。止めない範囲は `write_files` と同じ
- **`cloud-init.vendor-data` は `config` に書けない**: default プロファイルの vendor-data を丸ごと上書きし、ユーザー・鍵・sshd の drop-in・ロケール・タイムゾーンが消えるため、先頭の assert で中止する（ユーザーの決定）。代わりに `instance_*` の変数で設定するか、`cloud-init.user-data` に（`write_files`・`ssh_pwauth` 以外で）書く。
- **旧形式のキーも書けない**: Incus の旧形式のキー `user.user-data`・`user.vendor-data` も、`config` に書くと値を見ずに先頭の assert で中止する（ユーザーの決定）。旧形式のキーで、Incus のバージョンによっては cloud-init に同じ働きで届きうるため、上の 2 つの検証を迂回されるおそれがある（扱いは未確認なので、安全側で止める）。user-data は `cloud-init.user-data` に書く
- **ホスト鍵の順番**: ssh モジュール（init 段階）は、openssh-client があれば鍵を先に作り、openssh-server の postinst はない種類だけ作る。なければ postinst が作る（2026-12-14 に実機で、`images:debian/13/cloud` の新しく作ったコンテナ（docker なしと `docker: true`）で、ホスト鍵が作られ sshd が起動し、cloud-init の errors が空であることを確かめた。ほかのイメージは確かめていない）
- **入り方**: 母艦PCから `ssh -J <admin_user>@<ラズパイ> <instance_user>@<インスタンスの incusbr0 の IP>`（IP は `incus list <名前> -c n4` の incusbr0 側の IP。コンテナは eth0。`docker: true` でも docker0 の 172.17.0.1 ではない）。鍵認証だけで、root では入れない。ssh2incus（ラズパイ本体のユーザーで認証してインスタンスに入る）とは別の経路で、こちらはインスタンスの中のユーザー（`instance_user`）と `instance_ssh_keys` の鍵で直接入る
- **取得元**: 作成時に apt で Debian 公式ミラーから取得する（docker の user-data と同じ取得元で、新しい取得元・署名鍵は足さない）。ネットワークが要り、Pi では cloud-init の完了が延びる。オフラインだと package のモジュールが error になる（ユーザー・鍵などは済む）
- **届く範囲（#6）**: sshd はインスタンスの incusbr0 の IP の 22 番で待ち受け、ラズパイ本体・ほかのインスタンス・tailnet の端末（サブネットルーターとして広告・承認したとき）から届く。LAN からは、ufw の転送を `tailscale0` からだけに絞ったので届かない（「Mac からコンテナへの経路」）。`instance_ssh_keys` の鍵は NOPASSWD の sudo を持つユーザーのもので、漏れるとインスタンス内の root になる
- **default プロファイルが 1 回書き換わる**: 既定値でも vendor-data の描画結果が変わるので、この変更の最初の反映で default プロファイルが 1 回書き換わる（新しく作るインスタンスにだけ効く）。既存のインスタンスには入らない（中で `sudo apt install openssh-server` するか、作り直す。中で入れただけでは drop-in はないが、パスワードのないユーザーなので、パスワードでは入れない）

### 変数で作るインスタンス

`incus_instances`（既定は空）に書いたインスタンスを、`incus` ロールの末尾で作る。

- **モジュールを使わない**: `community.general` に Incus のインスタンスを作るモジュールはない（`incus` 接続プラグインだけ）。`lxd_container` は、`state: started` で止まった既存を起動し、`config` の差を既存にも反映するので、「既存に触れない」に反する。イメージの指定も server・protocol・alias に分ける必要がある。そのため `incus launch` を `command` で呼び、新しいコレクションは足さない
- **`incus` ロールに入れ、順番を変えない**: Incus・default プロファイル・cloud-init の設定が済んだ後でないと作れない。新しいロールにしても `site.yml` の順番に依存が増えるだけなので、ロールの末尾に `import_tasks` で置く。作成は `firewall` より前に行うが、SSH・ufw・Tailscale の設定は変えないのでロックアウトには関係しない。ufw の送信の既定は allow で、初回は ufw が無効、有効化後も `incusbr0` の許可が先に入るため、イメージの取得・DHCP には影響しない
- **入力の検証をロールの先頭に置く**: 書き間違い（知らない項目、名前の規則違反、引用符なしの真偽値、`config` と専用の項目の重なりなど）は、Zabbly の鍵の取得やパッケージの導入より前に assert で止める。作る途中で止まって、中途半端に作られたまま `firewall` に進めなくなるのを避けるため。assert は check モードでも実行される。`incus_instances` は既存の `all.yml` にないことがあるので、`default([], true)` で読む
- **既存に反映しない**: 作り直す・設定を変える・起動する・一覧から消して削除する、のどれもしない。データを失う操作をプレイブックの再実行で起こさないため。変えたいときは `incus` コマンドか WebUI で行う。例外として、`docker: true` の既存のコンテナは、config を変えずに中身（Docker）だけそろえる（「作成後の Docker の管理（#19）」）。default プロファイルの vendor-data の変更も既存には効かない（詳しくは「ロケール」の「既存のインスタンスへの影響」）
- **重なりを中止する**: `cpu`・`memory`・`autostart` と、`config` の `limits.cpu`・`limits.memory`・`boot.autostart` の両方があると、どちらが効くかがわかりにくい。専用の項目を明示していて `config` にも同じキーがあれば中止する（`autostart` を省いたときは `config` の `boot.autostart` を使い、既定の true を足さない）
- **真偽値を受け付けない**: YAML の `true` は文字列化されると `"True"` になり、Incus が受け付けない。`config` の値の引用符なしの真偽値は中止し、`"true"` と書くよう案内する（`autostart` は専用の項目の中で `true`・`false` に変換する）
- **`no_log` は付けない**: 付けると `incus launch` のエラーが見えなくなる。代わりに、`loop_control.label` は名前だけにし、`config` に秘密の値を書かないよう README と example に明記する（失敗したときや `-v` を付けたときは、引数が出力に出る）
- **`--` を挟む**: `incus launch` の引数は、位置引数（イメージ・名前）の前に `--` を置く。`image` が `-` で始まってもオプションとして読まれないようにするため
- cloud-init で作られるユーザーが NOPASSWD の sudo を持つのは、既存の `vendor-data.yml.j2` の挙動で、`profiles` に default を含むとき（既定）は、変数で作ったインスタンスにも同じ設定が入る。これはインスタンスの中の `instance_user` の話で、ホストの `admin_user` の sudo の方針（「sudo をパスワード必須にする」）とは別

### Mac からコンテナへの経路

Tailscale につないだ Mac から、コンテナに SSH でも Web でも届くようにする。ラズパイを Tailscale のサブネットルーターにし、`incusbr0` の IPv4 のサブネットを tailnet に広告する。広告は変数 `tailscale_advertise_incus_subnet`（`group_vars/all.example.yml` では `true`、タスクでは `| default(false) | bool`）で明示して行う。変数が制御するのは Tailscale での広告だけで、ufw の転送ルールの入れ替え（LAN からコンテナへの転送を止める）は、変数に関係なく反映のたびに行う。LAN からコンテナに届かせていた使い方は、届かなくなる。

**方式の比較と採用の理由**

- ssh2incus: SSH だけで Web に届かず、要件を満たさない。ベータ版でもある。任意の機能として今のまま残す
- サブネットルーター（採用）: 任意のポートに届く。手作業は管理画面での承認の 1 回だけ。コンテナの中の Docker の `-p` がそのまま届く。状態を読んで比べるので冪等にでき、check モードでも動く
- proxy デバイス: インスタンスの devices を書き換えるので、`incus_instances` の「既存に触れない」に反する。サービスごとにポートを割り当てる必要もある
- コンテナごとの Tailscale: コンテナごとにログインと鍵の期限の管理が要る。通信が ufw を通らない。新しい取得元も要る

**ufw の転送の設計**

- 戻りの通信: `/etc/ufw/before.rules`（`before6.rules`）の `ufw-before-forward` にある `--ctstate RELATED,ESTABLISHED -j ACCEPT` が、ユーザーのルールより先に効く。そのため、`ufw route allow out on incusbr0`（入口を限らない許可）がなくても、コンテナの外向きの通信の応答（masquerade の戻りを含む）は通る
- 残すルール: `route allow in on incusbr0`（コンテナの外向き）、`allow in on incusbr0`（DHCP・DNS）
- 足すルール: `route allow in on tailscale0 out on incusbr0`（IPv4・IPv6 の両方に入る）。`tailscale0` から `incusbr0` への転送を許可する（戻りは conntrack が通す）
- 消すルール: `route allow out on incusbr0`。入口を限らないので、LAN（`eth0` など）からコンテナへの転送を許してしまっていた。消すと、LAN から `incusbr0` への転送は ufw の FORWARD の既定（DROP）で止まる
- Incus の nftables（`table inet incus`）の forward の accept は、別のベースチェーンにある。ufw の FORWARD の drop を打ち消さないので、古いルールを消せば LAN からは届かなくなる
- 古いルールを消す手順: 先に `ufw show added` を読み（`check_mode: false`、`changed_when: false`）、`ufw route allow out on incusbr0` と完全一致する行があるときだけ `delete` する。check モードでも、存在しないルールの delete が毎回 changed に見えない。新しいルールを足してから古いルールを消す順番にする
- Incus のファイアウォールドライバ: Incus が xtables ドライバで動くと、FORWARD の先頭に `incusbr0` を通すルール（`-o incusbr0 -j ACCEPT` など）を入れるため、ufw のルールでは LAN からの転送を止められない。そのため `firewall` は、ufw を有効にしたあと、広告より前に、`incus info` の `firewall:` が `nftables` であることと、`iptables -S FORWARD`・`ip6tables -S FORWARD` に `-o incusbr0` を含み `-j ACCEPT` で終わる行がないことを確かめ、外れていれば中止する（fail-closed）。この確認は、変数に関係なく行う。反映のときに `incus info` が失敗したときも中止する（飛ばすのは check モードで Incus が未導入のときだけ）
- 古いルールの消し残しの警告: 古いルールを消したあとに `ufw show added` をもう一度読み、`out on incusbr0` を含み `in on tailscale0` を含まない行が残っていれば、debug で警告する。check モードでは、消す予定の行（`ufw route allow out on incusbr0`）を除いて判定する。allow・limit のルールだけを対象にする。ユーザーが意図して足したルールの可能性があるので、中止はしない
- コンテナの中の Docker: iptables のルールはコンテナのネットワーク名前空間の中だけに入り、ホストの ufw には影響しない（「ラズパイ本体に Docker を入れない」の問題は起きない）。`-p 8080:80` はコンテナの IP の 8080 番になり、サブネットのルートでそのまま届く

**ts-forward の ACCEPT による限界**

tailscaled（netfilter を既定のままにしたとき）は、`ts-forward` チェーンで `-i tailscale0` のパケットを FORWARD の先頭で ACCEPT する。そのため、`tailscale0` から入る通信は、ufw のルールでは絞れない。Tailscale の既定のポリシー（`"src": ["*"]` から `"dst": ["*:*"]`）のままだと、tailnet のすべての端末から、すべてのコンテナのすべてのポートに届く。上で足す ufw のルールは、tailscaled の netfilter を off にした場合の保険と、意図を明示するためのもの。ポートを絞るときは Tailscale の ACL を使う（README に例がある）。LAN から入る通信は `tailscale0` を通らないので、この ACCEPT に当たらず、ufw のルールで止まる。

**ロックアウトとの関係**

入力のルール（22・WebUI・ssh2incus、`ssh_allow_cidrs`）は変えない。ufw のルールの追加・削除と有効化は conntrack のエントリを消さない（ESTABLISHED は before.rules が通す）ので、作業中の SSH は切れない。`tailscale set` のあとも、tailnet への接続は保たれる。

**広告のタスクを `firewall` の末尾に置く理由**

`roles/firewall/tasks/tailscale_route.yml` を、ufw を有効にしたあとに `import_tasks` で読む。ufw が有効になってから広告するので、広告に失敗しても ufw が無効のまま残らない。`site.yml` の順番（`firewall` は最後）は変えない。

**広告の実装方針**

- サブネットは `incus network get incusbr0 ipv4.address`（`10.x.y.1/24` の形）から取り、Jinja の整数計算でネットワーク部（`10.x.y.0/24`）にする。ホスト部が残ると `tailscale set` がエラーになるため
- 広告するのは、プレフィックス長が 16 以上 30 以下で、RFC1918（10.0.0.0/8・172.16.0.0/12・192.168.0.0/16）の中にあるサブネットだけにする。外れたときは、理由を debug で出して広告を飛ばす
- 取れないとき（Incus が未導入の初回のドライランなど）と、Tailscale が未ログインのときは、debug で理由を出して広告を飛ばす。ログインの判定は、`tailscale` ロールの変数に頼らず、`firewall` の中で `tailscale status --json` を読み直して行う（同じ実行でログインした直後も広告できる）
- `tailscale debug prefs` の出力にはログイン名などが含まれるため、読み取りのタスクには `no_log: true` を付け、失敗の判定は直後の assert で行う（メッセージには終了コードと手動の手順だけを出す）
- **残る弱点**: Incus はデーモンの起動時にファイアウォールドライバを選ぶので、反映のときに nftables でも、再起動のあとに xtables に変わりうる。ドライバの確認は反映（とドライラン）のときだけで、再起動後の切り替わりは次の実行まで検知しない（README に確認方法を書いてある）
- **残る弱点**: 広告したあとに Tailscale にログインし直すとき（鍵の期限切れなど）、`tailscale up --authkey` は既定でない設定（`--advertise-routes`）をすべて指定しないと止まる。`tailscale` ロールは変えないので、`TS_AUTHKEY` で流し直すと止まることがある。そのときは手で `sudo tailscale up --advertise-routes=<サブネット>` を実行してから再実行する（README に書いてある）
- IPv4 だけを広告する。IPv6（`incusbr0` の ULA）は広告しない。ufw のルールは IPv6 にも入るので、あとで足すときは広告だけを増やせばよい
- 変数が `false`・未定義のときは何もしない。広告の停止は手作業（README）
- `tailscale debug prefs` はデバッグ用のサブコマンドで、出力の形が変わりうる。JSON でなければ `tailscale set` を実行せずに中止し、手動の `sudo tailscale set --advertise-routes=<サブネット>` を案内する
- `net.ipv4.ip_forward` が 1 でなければ警告する（通常は Incus が 1 にする）

**範囲外**: コンテナの名前で引く DNS（`<名前>.incus`）、コンテナの IP の固定（README で `incus config device override` を案内する）、`incusbr0` のサブネットと Mac 側の LAN の重なりの自動検出（README に注意と変え方を書く）。

### ラズパイ本体に Docker を入れない

- Docker は iptables（trixie では iptables-nft で、nftables の `ip filter`／`ip nat` テーブル）に DOCKER・DOCKER-USER などのチェーンを書き、FORWARD の既定を DROP にし、`br_netfilter` を読み込む。公開したポートが ufw を通らずに届くので、ufw の「受信は既定で拒否」という前提が崩れる。Incus の転送やブリッジ内の通信を止めるおそれもある（実機では未確認）
- `docker` グループも root 相当
- プレイブックの外で入れてあったものは、README の手順で 1 回だけ手で外し、プレイブックでは扱わない（外すタスクも、入っていないかの assert も置かない）。データの削除を伴う一度きりの作業で、毎回の反映に足すと、check モードでの扱いが難しくなり、誤って消す危険も増えるため
- コンテナが要るときは、Incus のインスタンスの中で Docker を動かす（下の「インスタンスの中の Docker」を参照）

### インスタンスの中の Docker

`incus_instances` の `docker: true`（既定 false）で、新しく作るインスタンスの中に Docker を入れる。

- **cloud-init の user-data で入れる**: `incus launch` の引数（`--config cloud-init.user-data=...`）を足すだけで、check モードの扱いも冪等性（まだないものだけ作る）も変わらない。`incus exec` で後から入れる方法は、インスタンスの起動・ネットワークを待つ手順が要り、check モードでも扱いにくい。内容は `roles/incus/templates/docker-user-data.yml.j2`（`package_update: true`、`packages`（`docker.io`・`docker-compose`。`profiles` に default を含むときだけ `openssh-server` も）、`runcmd`。`users:` は書かない）
- **Debian 公式の `docker.io`・`docker-compose` を使う**: 新しい取得元（apt リポジトリ）や署名鍵を足さずに済む。Docker 公式リポジトリは使わない
- **user-data と vendor-data はキーを重ねない**（例外は `packages`・`package_update`。理由は「SSH サーバー」）: default プロファイルの vendor-data と、インスタンスの user-data は、トップレベルのキー単位でマージされ、user-data が勝つ。vendor-data が `users:` や `write_files`（ロケールの追記）などを使うので、user-data には `users:` を書かず、`instance_user` の `docker` グループへの追加は `runcmd` で行う。同じ理由で、`config` に `cloud-init.user-data` を同時に書くと中止する。`image` は名前が `/cloud` で終わるものだけ許す（それ以外は cloud-init が動かないので中止する）
- **`security.nesting=true` は container にだけ自動で付ける**: コンテナの中で Docker（runc）が名前空間・cgroup を作るために要る。`config` に `security.nesting` があれば重ねず、小文字の `"true"` 以外（`"True"` など）なら中止する。この中止は `docker: true` の container のときだけ。同じく `docker: true` のときは、`config` の `security.privileged` を「書かない」か小文字の `"false"` だけ許し、それ以外（`"true"`・`"1"`・`"yes"`・`"on"`・数値の `1`・`"True"` など）はすべて中止する（特権コンテナで nesting を付けて Docker を動かすと、隔離がほぼなくなるため）。確認するのは `config` だけで、`profiles` に付けたプロファイルの `security.privileged`・`raw.lxc` などは確認しない。`docker: true` には特権のプロファイルを付けない。VM は別のカーネルなので付けない（user-data だけ）。`security.syscalls.intercept.mknod`・`setxattr` は付けない。隔離をさらに弱めるうえ、hello-world と compose には要らない
- **Docker 用のプロファイルは作らず、default も変えない**: プロファイルを変えると、それを使う既存のインスタンスにすぐ反映され、「既存に触れない」に反する
- **ラズパイ本体の ufw は回避されない（設計上。実機では未確認）**: インスタンスの中の Docker の iptables は、インスタンスのネットワーク名前空間の中にとどまり、本体の ufw（nftables）のルールは書き換えない。本体に Docker を入れない理由（上）は、この点では当てはまらない
- **ただし「Tailscale 経由でだけ入れる」はインスタンスの中のサービスには成り立たない**: Docker で公開したポート（`-p 8080:80` など）は、インスタンスの incusbr0 側の IP で待ち受けるので、ラズパイ本体とほかのインスタンスから届く。さらに、サブネットルーターとして広告・承認していれば、tailnet の端末からも届く。ufw の転送は `tailscale0` からだけ許可していて、LAN からは届かない（#6。Docker で公開したポートを Mac などから届かせる方法も、サブネットルーター。「Mac からコンテナへの経路」）
- **cloud-init の完了は待たない**: vendor-data も待っていない。Pi では数分かかり、待つと反映が長くなる。`degraded` などで誤って止めると、`firewall` まで進まず ufw が無効のまま残る。確認は README の手順で、ユーザーが行う
- **`docker` グループ**: インスタンスの中では root 相当。default プロファイル（既定）の vendor-data で作ったユーザーは、もともと NOPASSWD の sudo を持つので、権限は増えない。default を含めないプロファイルで、sudo なしの同名ユーザーを作った場合は、`docker` グループでインスタンス内の root 相当になる
- **Compose と Storage Driver は実機で確認済み**: Docker Compose 2.26.1 で `docker compose version` と `docker-compose version` の両方が通る（README は `docker compose` を案内）。dir プールの入れ子でも Storage Driver は overlay2 だった（`docker run --rm hello-world` も成功、`security.nesting` は true、`instance_user` は `docker` グループ）。環境によって vfs になれば、容量・書き込みが増える
- **作成後の管理**: 作ったあとの Docker は、次の「作成後の Docker の管理（#19）」でそろえる。`security.nesting` などの config の後付けと、再起動はしない

### 作成後の Docker の管理（#19）

`docker: true` のインスタンスを、作ったあとも毎回、中の Docker が使える状態にそろえる（`roles/incus/tasks/instances_docker.yml`）。作成時の user-data は初回の cloud-init でしか効かないので、あとから `docker: true` を足した既存のインスタンスや、作成時に失敗したものを直せるようにするため。

- **つなぎ方は、ラズパイ上の root で `incus exec <名前> -- ...`**（`command` の argv。シェルを通さない）。ほかの案は次の理由で採らない
  - `community.general.incus` 接続: 母艦PCに incus CLI とクライアント証明書が要り、インスタンスごとの接続変数も要る
  - ssh2incus: `ssh2incus_deb_url` が空だと使えず、接続変数が要る
  - SSH（ProxyJump）: 接続変数・鍵が要り、インスタンスの中の NOPASSWD の sudo に依存し、経路は #6 のサブネットルーターに依存する
  - 接続変数を増やさず、ホストへの接続（すでにある become）だけで済むのは `incus exec` だけ。「秘密の値・接続変数をファイルに書かない」方針にも合う
- **置き場所は `incus` ロールの続き**: `instances.yml` の後ろで `instances_docker.yml` を取り込む。`site.yml` の順番は変えない。パッケージ一覧は `roles/incus/tasks/main.yml` の先頭付近（入力の assert のあと）の `set_fact`（`incus_docker_packages`）に置く。ユーザーが変えない定数なので `group_vars/all.example.yml` には置かず、user-data のテンプレートと作成後の管理で共通に使う
- **対象は、`incus_instances` の `docker: true` で、すでにあり、この回に作ったものではないもの**: 次のときは警告して飛ばす（中身も config も変えず、起動もしない）
  - VM（Issue の範囲がコンテナだけ。agent の起動待ちや失敗の扱いが増える。今の構成では実機で確かめられない）
  - Running 以外（止まっているものを起動しない。check モードでも変更予定とはしない）
  - `image.variant` が `cloud` でない、または `image.os` が `debian` でない（apt が前提）
  - `security.nesting` が `true` でない（後付けしない。再起動が要るため）
  - `security.privileged` が true 相当（隔離がほぼなくなるので、Docker を足さない）
  - 中の状態の読み取りに失敗した、または cloud-init が `running`・`not started`（apt の取り合いを避ける）
- **この回に作ったものは次の回から**: 作ったばかりのインスタンスは、cloud-init が user-data で apt を実行中で、同じ dpkg のロックを取り合う。待たずに、次の回に任せる
- **インスタンスの一覧は `incus query '/1.0/instances?recursion=1'` で取る**: `incus list --format json` ではなく、使うキーだけを取り出して持つ（インスタンスの中の root が決められる `state` を判断に使わないため）。通常モードで一覧の取得に失敗したら、警告する（fail にはしない）
- **動き**: 中の状態を読み（`check_mode: false`、`changed_when: false`）、足りないものだけを実行する。パッケージが足りなければ `apt-get update` → `install`（`-o DPkg::Lock::Timeout=300`）、`docker.service` が有効・起動でなければ `systemctl enable --now docker`、`instance_user` が `docker` グループになければ `usermod -aG docker`。パッケージが入っているかは、`dpkg` の状態の 2 文字目が `i` かで見る（hold した `hi` も入っている扱い）。そろっていれば何もしないので、2 回目は changed が 0 になる
- **タイムアウト**: 一覧・読み取りは 60 秒、適用は 900 秒（`timeout --kill-after=10`）。タイムアウトしても中の処理が止まらないことがあり、次の回の cloud-init／dpkg のロック待ちで吸収する。読み取りがタイムアウトしたら「読めなかった」として警告して飛ばし、適用がタイムアウトしたら失敗の警告のまとめに入る。一覧の取得に失敗したら、警告して全体を飛ばす（check モードでも、Incus 未導入の初回を除いて警告する）
- **check モード**: 読み取りは実行し、足りない予定は、check モードだけ動く `debug`（`changed_when: true`）で changed として見せる（`command` は skipping になるため）。飛ばす対象は変更予定にしない
- **失敗しても止めない**: インスタンスごとの失敗は `ignore_errors` と `register` で警告にして続け、最後にまとめて警告する。コンテナの中の一時的な失敗（ネットワークなど）で、`firewall` まで進まず ufw が有効にならないのを避けるため（SSH・ufw・Tailscale の守りは、このタスクの前後で変わらない）。失敗したものは、次の回にやり直す
- **`docker: true` を外しても消さない**: 一覧から外したり `docker` を false にしても、Docker のアンインストールはしない（データを失う操作をしない方針）。`docker.service` が mask（`masked`・`masked-runtime`）されているコンテナは、勝手に unmask せず、有効化・起動はしないで「mask されているので有効化・起動はしません」と警告するだけにする（パッケージ・グループの段はそろえる。管理者が意図して止めた可能性があるため）。2 回目の changed が 0 になる点は変わらない

### エージェントによる実機の確認

Claude Code（エージェント）に、ラズパイへの反映はさせず、ドライランと状態の読み取りだけをさせる。ドライラン（`--check --diff`）は sudo パスワードを要するので、パスワードの渡し方を絞ることで「反映できない」ことを守る。

- **Issue 対応での位置づけ**: Issue 対応の ⑤ では、実機確認「あり」の変更をユーザーが反映し、そのあとメインがラッパーで再確認してから PR を作る。エージェントに反映させない方針は変わらない
- **ラッパー方式**: エージェントに許すコマンドは `scripts/pi-check.sh` と `scripts/pi-status.sh` の 2 つだけにする（`.claude/settings.json` の allow）。`pi-check.sh` は `ansible-playbook site.yml --check --diff` を固定し、引数は `--start-at-task <タスク名>` だけ通す。`pi-status.sh` は固定のサブコマンド 1 つを選び、決まった読み取りコマンドを実行する。引数はコマンドに渡さない。`ansible` や `ssh` の許可パターンを緩めるより、許す範囲をスクリプトの中に閉じ込めるほうが、広がりにくい
- **パスワードの取り出し口を絞る**: sudo パスワードは、macOS のキーチェーンに入れ、`scripts/keychain-become-pass.sh` が stdout に出す。2 つのラッパーだけが、これを `--become-password-file` に渡す（ansible-core は、実行できるファイルならスクリプトとして実行し、stdout を使う）。反映の守りは 3 段になる
  1. allow はラッパーだけで、`--check` なしの `ansible-playbook` は deny（`site.yml --check*` も、直接の実行を止めるため残す）
  2. パスワードに届く経路（`--become-password-file`・`become_pass`・`ANSIBLE_BECOME_*`・`security`・パスワード用スクリプトの直接実行）と、別の実行手段（`ansible`・`ansible-console`・`ansible-pull`・`ssh`・`scp`）を deny する
  3. ラズパイを `NOPASSWD` にしない。Debian の sudo は `timestamp_type=tty` で、Ansible はタスクごとに pty を使うため、認証のキャッシュも引き継がれない。パスワードを得られなければ、`--check` なしの `site.yml` は、最初のファクト収集（`become: true`）で失敗する
- **ansible.cfg に書かない・NOPASSWD にしない理由**: `ansible.cfg` に `become_password_file` を書くと、エージェントが素の `ansible-playbook`（`--check` なし）を実行してもパスワードが渡り、反映できてしまう。`NOPASSWD` も、パスワード要求という最後の守りを外す。どちらも、取り出し口がラッパーの中だけという性質を壊す
- **`lookup('pipe')` を採らない理由**: `group_vars` や playbook に `lookup('pipe', 'security ...')` を書くと、どの `ansible-playbook` の実行でもキーチェーンを読むので、取り出し口がラッパーに閉じない。`group_vars` は全実行で評価されるので、`--syntax-check` などでも読まれうる
- **環境の掃除**: 共通処理（`scripts/lib/pi-common.sh`）は、`ANSIBLE_*` のすべて・`BASH_ENV`・`ENV`・`PYTHONPATH`・`CDPATH`・`GIT_DIR`・`GIT_COMMON_DIR`・`GIT_WORK_TREE` を unset し、`PATH` を `/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin` に固定する。この掃除と PATH の固定は、inventory の解決（`git`・`cd`）より前に行う。`BASH_ENV`・`ENV` の unset は、ラッパー自身の起動時にはすでに効いているので、子プロセス（ansible 以降）への持ち越しを防ぐためのもの。呼び出し元の `ANSIBLE_*` は無視される。`SHELLOPTS` は bash が読み取り専用で取り込むので unset できない。そのため、パスワード用スクリプトは `#!/bin/bash -p` と `set +x` で守る（xtrace でパスワードが漏れないようにする）
- **`pi-status.sh services` の出力**: `systemctl show --property=Id,LoadState,ActiveState,SubState` で、ユニットごとに `Id=`・`LoadState=`・`ActiveState=`・`SubState=` のブロックが出る。入っていないユニットは `LoadState=not-found` と出るので、「止まっている」と「ない」を区別できる（ssh2incus を使わない構成では `not-found` になる）
- **`pi-status.sh incus-docker` の仕組みと出力**: 全インスタンスを列挙し、動いているコンテナ（VM と特権コンテナを除く）の中で、固定の読み取りを root で実行する（`docker: true` かどうかは見ない。特権コンテナは `==` の行と skip の行だけ出す）。設定を読めないコンテナは「skip: <名前> の設定を読めないので中は読みません」として飛ばす。中のコマンドは複数あり、`ansible.builtin.command` で 1 つずつ渡すと固定にしづらいので、`scripts/lib/pi-status-incus-docker.sh` を `ansible.builtin.script` で送り、ラズパイの root で実行する（スクリプトの中身が固定なので、サブコマンドを増やしても任意のコマンドは渡せない）。引数は渡さず、インスタンス名は `incus` から取る。timeout は 30 秒
  - 出力: インスタンスごとに `== <名前> type= status= nesting= privileged= os= variant=` の行。動いているコンテナだけ、2 文字下げで `pkg <名前> <状態>`・`enabled`・`active`・`dockergroup <メンバー>`・`cloudinit <状態>` が続く。中が読めなければ `  read: 失敗…`
  - 値は許した文字に制限し、中の出力はホワイトリストの `grep -E` で決まった形の行だけを通す。インスタンスごとに最大 30 行で、stderr は捨てる
  - `incus config show` は、`environment.*` などの値（秘密を含みうる）が出るので使わず、必要な項目だけを `incus config get --expanded <名前> <キー>` で取る（キーは `security.nesting`・`security.privileged`・`image.os`・`image.variant`）
  - 特権コンテナ（`security.privileged` が true）では `incus exec` しない（`==` の行と skip の行だけ出す）。中の root は、スクリプトが呼ぶコマンドを差し替えられるため
  - 中の出力は、インスタンスの中の root が偽れるので、自己申告として扱う（ホストの状態の確認としては使わない）
  - ad-hoc の実行結果は changed と出るが、見た目だけで、書き込みはしない。`script` の一時ファイルは、ラズパイの `~/.ansible/tmp` に送られ、終わると消える（check モードではない通常の ad-hoc 実行）
- **前提**: `admin_user` の sudo がパスワード必須であること。Raspberry Pi OS の既定で NOPASSWD（`/etc/sudoers.d/010_pi-nopasswd` など）になっている場合は、プレイブックの `base` が外す（外せない構成なら中止する。詳しくは「sudo をパスワード必須にする」）。確かめ方は、ラズパイで `sudo -k; sudo -n true` が失敗すれば、パスワード必須
- **worktree**: ラッパーは、worktree の有無にかかわらず常にメインのチェックアウトの `inventory.yml`（隣の `group_vars/all.yml` も一緒に読まれる）だけを使う（worktree 側を優先しない）。`inventory.yml`・`group_vars/all.yml`・`group_vars/all.yaml`・`group_vars/all.json`・`group_vars/all`（拡張子なし）・`group_vars/all/`・`host_vars/` は、エージェントの Read・Edit・Write を deny している（`group_vars/all.example.yml` は対象外）。グループ名のファイル（`group_vars/<グループ名>.yml`）や play・ロールの vars にも接続変数を書かない（④ のレビューで見る）
- **変更を人の手に限る**: `scripts/pi-check.sh`・`scripts/pi-status.sh`・`scripts/lib/`・`scripts/keychain-become-pass.sh`・`ansible.cfg` は、エージェント（`implementer` を含む）が Edit・Write しない（deny）。変更はユーザーが手で行う。ラッパーや `ansible.cfg` を書き換えられると、固定した `--check` やパスワードの取り出し口の絞り込みが外れるため
- **check モードで実機に残るもの**: 通常、実際に実行されるのは、ファクト収集と `check_mode: false` の読み取り（Zabbly の鍵の取得（GET）と `gpg --show-keys` を含む）だけ（例外は下の「守りの性質」）。ラズパイに残るのは `~/.ansible/tmp` の一時ファイルとログ程度。sudo の確認（上の「sudo をパスワード必須にする」の「check モード」）も実行され、認証ログに残る。play は become で root として動くため、一度も反映していないホストでは、`gpg --show-keys` がドライランだけで `/root/.gnupg` を作ることがある（鍵リングへの取り込みはしない。反映済みのホストでは以前の実行ですでにある）
- **守りの性質（境界ではない）**: check モードでも実行されるものがある（`check_mode: false` のタスク、`delegate_to: localhost`・`local_action`・`connection: local`、`lookup('pipe')`、コレクションのコード）。そのため `pi-check.sh` は「うっかり反映しない」ための仕組みで、乗っ取られたエージェントに対する境界ではない。また、`ansible_host`・`ansible_ssh_*`・`ansible_connection`・`ansible_become_*` などの接続変数を playbook・ロール・group_vars（グループ名のファイルを含む）に書けば、接続先やパスワードの送り先を変えられる。このため、`pi-check.sh` は ④ でレビュー済みの差分にだけ流す。`security-reviewer` は、これらが増えていないかを見る
- **deny の限界**: deny は Claude が実行するコマンドの先頭一致で、スクリプトの内部の呼び出しには効かない
- **残る弱点**: 次は設定では止めきれない
  - `admin_user` は `incus-admin` グループで root 相当なので、`ssh`・`ansible`・任意の playbook の実行は deny のままにする。`docker` グループからは外す（ラズパイ本体の Docker を外したため）。外したあとに、sudo のパスワードなしで root 相当になるグループが `incus-admin` だけになっているかは、実機で README の手順 8 の `id` で確かめる。`incus-admin` を残す理由は次のとおり
    - ラズパイ上で `incus` を sudo なしで使う（README の `incus launch`）
    - `scripts/make-ui-cert.sh` が ssh 先で sudo なしの `incus config trust add-certificate` を実行する（制限付きの `incus` グループでは trust を操作できない）
    - `roles/incus/tasks/main.yml` が管理ユーザーを `incus-admin` に追加する前提になっている
  - キーチェーンは `-T /usr/bin/security` 付きで登録するので、確認ダイアログは出ず、ダイアログは守りにならない。`security` の deny は先頭一致なので、`bash -c`・`env` 経由・python などの経路は止めきれない
  - Bash の `sed` などでスクリプトや `ansible.cfg` を書き換える経路は、Edit・Write の deny では塞げない

## 移行計画

現在、移行中のものはない。
