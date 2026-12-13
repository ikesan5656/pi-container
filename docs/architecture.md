# アーキテクチャ

CLAUDE.md の「アーキテクチャ」「設計方針」の詳しい説明と、その理由をまとめる。

## 全体構成

```
母艦PC（Ansible を実行）
  │ SSH（初回は LAN、以降は Tailscale 経由）
  ▼
Raspberry Pi（Raspberry Pi OS Lite 64-bit / Debian 13 trixie / arm64）
  ├─ sshd（鍵認証のみ・root 禁止・AllowUsers）
  ├─ Tailscale（tailscale0）
  ├─ Incus（Zabbly の stable リポジトリ）＋ WebUI（incus-ui-canonical、:8443）
  │    └─ incusbr0 ── コンテナ／VM（cloud-init で初期ユーザー・鍵）
  ├─ ssh2incus（任意、:2222）
  └─ ufw（受信は既定で拒否）
```

| ロール      | 役割                                                                                  |
| ----------- | ------------------------------------------------------------------------------------- |
| `base`      | `authorized_keys` の確認、unattended-upgrades、sshd の drop-in による強化             |
| `tailscale` | 公式スクリプトでのインストール、認証キーがあればログイン                              |
| `incus`     | Zabbly の鍵（指紋確認）とリポジトリ、Incus と WebUI、preseed による初期化、cloud-init |
| `ssh2incus` | `.deb` の取得とインストール、待ち受けポート（`ssh2incus_deb_url` が空なら飛ばす）     |
| `firewall`  | ufw の許可ルールと有効化                                                              |

ラズパイには Ansible 関連のものを入れない。設定は `site.yml` 1 本で流し、変数は `group_vars/all.example.yml`（各自は `group_vars/all.yml` にコピー）にまとめる。

## 設計方針とその理由

### ロールの順番（`firewall` は最後）

ufw を有効にすると、許可していない受信はすべて止まる。Tailscale のインターフェース（`tailscale0`）・Incus のブリッジ（`incusbr0`）・ssh2incus のポートがそろう前に有効にすると、許可のルールが意味を持たないか、作業中の SSH が切れるおそれがある。そのため `firewall` は必ず最後に置く。

### ロックアウトを防ぐ

このプレイブックは SSH で流すので、SSH の設定を誤るとラズパイに入れなくなり、SD カードを取り出して直すしかなくなる。そこで次の守りを置いている。

- `base` は、`admin_user` の `authorized_keys` があり空でないことを assert してから、パスワード認証を無効にする
- sshd の設定は元の `sshd_config` を書き換えず、`sshd_config.d/00-hardening.conf` に置く（数字が小さいほど先に読まれ、先勝ちで効く）。置く前に `sshd -t` で検証する
- `firewall` は 22・WebUI・ssh2incus を `tailscale0` でだけ許可する。Tailscale がまだ動かない段階のために、`ssh_allow_cidrs`（LAN）からの SSH も許可する（Tailscale で入れると確かめたら空にしてよい）
- 反映の前に、次の確認で、締め出される接続を中止する。`ssh_lockout_check: false` で飛ばせる。既定は `true` で、タスク側で `| default(true) | bool` と読むため、既存の `group_vars/all.yml` に書き足さなくても確認される
  - `base`（sshd の設定を置く前）: 接続しているユーザーが `admin_user` と一致するか。違うと `AllowUsers` で自分が入れなくなる
  - `firewall`（ufw を有効にする前）: 接続先ポートが 22 か（ufw が SSH に許可するのは 22 番だけ）。かつ、接続元 IP が `ssh_allow_cidrs` に入るか、`SSH_CONNECTION` の接続先 IP がラズパイの `tailscale0` のアドレス（プレイの最初に集めたファクト）と一致するか（Tailscale 経由）。外れると、有効にした時点で SSH が切れる

確認の実装方針は次のとおり。

- 接続ユーザーと接続元は `ansible_env`・`ansible_user_id` で取らない。プレイ全体が `become: true` で動くため、ファクトは root のものになり、`SSH_CONNECTION` も sudo で消える。そのため、`become: false` のタスクで `id -un` と `printenv SSH_CONNECTION`（接続元 IP・接続元ポート・接続先 IP・接続先ポートの順）を読む
- Tailscale 経由かどうかは、接続元の範囲ではなく、接続先 IP が `tailscale0` のアドレスと一致するかで決める（ufw の許可が `tailscale0` に絞ってあるのに合わせるため）。`tailscale0` がない（未ログイン）ときは Tailscale 経由とみなさない
- `ssh_allow_cidrs` の IPv4 の範囲の判定は、Jinja で IP を整数にして行う（`ansible.utils` や netaddr のような依存を増やさない）。プレフィックス長が不正な要素（`/abc`、`/33` など）と IPv6 の要素は判定に使わない（届かない扱い）
- Tailscale 以外の IPv6 の接続元や、接続元が取れないとき（ローカル接続など）は、判定できないので中止する。誤判定で止まるときは `ssh_lockout_check: false` にする

限界として、IP とポートだけで判定し、ufw の現在のルールは読まない。反映済みのラズパイで、古い許可のルールが残っていて実際は届くときでも、`ssh_allow_cidrs` に入らなければ止まることがある（このときも `ssh_lockout_check: false`）。

### check モードで動く

手順として `--check --diff` での確認を前提にしているため、check モードで最後まで流れる必要がある。

- 状態を読むだけのコマンドは `check_mode: false` で実際に実行し、`changed_when: false` で変更扱いにしない
- check モードでは入っていないパッケージや取得していないファイルに依存する手順（鍵の指紋の確認、`.deb` のインストールなど）は `when: not ansible_check_mode` で飛ばす

### 冪等性

`command` モジュールは毎回「変更あり」になるので、先に状態を読んで実行の要否を決める。

- `incus storage show default` が成功すれば初期化済みとみなし、`incus admin init --preseed` を飛ばす
- default プロファイルの今の `cloud-init.vendor-data` と `vendor-data.yml.j2` の描画結果を比べ、違うときだけ設定する
- `tailscale status --json` の `BackendState` が `Running` なら `tailscale up` を飛ばす
- Tailscale のインストールは `creates: /usr/bin/tailscale` で一度だけにする

### 外部からの取得と秘密の値

- Zabbly の署名鍵は取得後に指紋を確かめ、公式の値（assert に直書き）と一致しなければ中止する
- Tailscale の認証キーは `TS_AUTHKEY` 環境変数からだけ読み、`tailscale up` のタスクには `no_log: true` を付ける。ファイルには書かない
- WebUI のクライアント証明書（`certs/`）、`inventory.yml`、`group_vars/all.yml` は gitignore 対象

### Incus のパッケージと cloud-init

- `incus_package` は、メモリの少ない機種（Pi 3B+ / 4）では `incus-base`（コンテナのみ）、Pi 5（8GB 以上）では `incus`（VM も）を選ぶ
- default プロファイルの cloud-init vendor-data で、インスタンスの初期ユーザー・SSH 鍵・タイムゾーン・ロケールを決める。効くのは `images:.../cloud` のイメージだけ

## 移行計画

現在、移行中のものはない。
