---
paths:
  - "site.yml"
  - "roles/**"
  - "group_vars/**"
  - "inventory.example.yml"
  - "requirements.yml"
---

# Ansible の書き方

- モジュールは FQCN で書く（`ansible.builtin.copy`、`community.general.ufw` など）。新しいコレクションが要るときは `requirements.yml` に足す
- タスク名・コメントは日本語。何をするかが分かる短い名前にする（`.ansible-lint` で `name[casing]` は外してある）。handler の名前は既存に合わせる（`Reload ssh` など）
- `register` の変数名はロール名を接頭辞にする（例: `base_authorized_keys`、`incus_storage_check`）。ansible-lint の `var-naming[no-role-prefix]` に合わせるため
- 変数は `group_vars/all.example.yml` にだけ定義する（ロールに `defaults/`・`vars/` を作らない）。足すときは日本語のコメントで意味と選択肢を書く
- ファイルを置くタスク（`copy`・`template`・`get_url`・`lineinfile` の `create: true` など）には `mode` を文字列（`"0644"`）で書く
- 設定ファイルは、可能なら drop-in（`*.d/`）に置き、元のファイルを書き換えない。壊れると入れなくなる設定（sshd など）は `validate` で検証してから置く
- `command`／`shell` は最後の手段。使うときは冪等にする（`creates`、事前に状態を読んで `when`、`changed_when` を明示）。状態を読むだけのものは `check_mode: false` ＋ `changed_when: false`（失敗しうるなら `failed_when: false`）
- check モードで存在しないもの（入れたパッケージ・取得したファイル）に依存する手順は `when: not ansible_check_mode` で守る
- 秘密の値を扱うタスクには `no_log: true` を付ける。秘密の値は環境変数（`lookup('env', ...)`）から読み、ファイルに書かない
- 外部から取得するもの（署名鍵・パッケージ・スクリプト）は HTTPS で取り、鍵は指紋を assert で確かめる
- テンプレート（`.j2`）の先頭には、設定ファイルの形式でコメントが書けるなら `{{ ansible_managed }}` を入れる
