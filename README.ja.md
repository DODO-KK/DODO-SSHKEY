# DODO-SSHKEY

[English](README.md) · **日本語** · [中文](README.zh.md)

DODO株式会社の SSH 鍵を導入し、サーバーの SSH サービスを安全に設定します。1 つのスクリプトで、新しい Linux から非常に古い Linux、Proxmox VE、OpenWrt まで対応します。

## クイックスタート

root で実行します（`sudo` を使う場合は、コマンドの末尾を `| sudo sh` にしてください）。

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh | sh
```

`curl` がない場合（OpenWrt など）:

```sh
wget -qO- https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh | sh
```

メニューが開きます。設定内容を確認して続行するまで、変更は行いません。

スクリプトの動作は、コマンドの末尾で決まります。

| コマンドの末尾 | 動作 |
|---|---|
| `\| sh` | メニューを開く |
| `\| DODO_CHECK=1 sh` | [現在の設定を確認する](#状態の確認)（変更なし） |
| `\| DODO_RESTORE=latest sh` | [直前の実行を取り消す](#元に戻す) |
| `\| DODO_NONINTERACTIVE=1 sh` | [推奨設定を確認なしで適用する](#確認なしで実行) |

`sudo` を使う場合は、変数の前に書きます: `| sudo DODO_CHECK=1 sh`

## メニュー

| 項目 | 動作 |
|---|---|
| `推奨設定` | 鍵の導入、ポート 10022、パスワードログイン無効、fail2ban、トンネルとポート転送の無効化 |
| `鍵とポート` | 鍵の導入、ポート 10022、パスワードログイン無効 |
| `カスタム設定` | 各項目を個別に選択。SSH トンネルを使用するサーバーなど |
| `状態の確認` | 現在の設定を表示 |
| `設定を戻す` | 以前の実行を取り消す（記録がある場合に表示） |
| `PVE-FW導入` | [Proxmox VE のファイアウォール](#proxmox-ve-のファイアウォール)のみ設定（Proxmox VE で表示） |
| `Debian更新` | [Debian の更新](#debian-の更新)（Debian 11 / 12 で表示） |

最後に、変更した内容を表示します。

```text
[ ok ] root に DODO の鍵 4 個、他の鍵 1 個を削除
[ .. ] SSH の設定を適用しています
[ ok ] ログインテスト: 成功（RSA 2048 鍵、ポート 10022）
[ ok ] SSH の設定を適用しました
[ .. ] インストールしています。お待ちください: fail2ban
[ ok ] fail2ban: ポート 10022 で有効（nftables）

結果
------------------------------------------------------------
SSH 鍵            root に DODO の鍵 4 個、他の鍵 1 個を削除
SSH ポート         22 -> 10022
パスワード          有効 -> 無効
トンネル           無効
ログインテスト      成功（RSA 2048 鍵、ポート 10022）
fail2ban          ポート 10022 で有効（nftables）
バックアップ        /root/dodo-sshkey-backup/20261227-101500
ログイン方法        ssh -p 10022 root@203.0.113.10
```

## 処理の流れ

1. **鍵**: 鍵の一覧を 1 行ずつ確認してから変更を始めます。サーバーに他の鍵がある場合は一覧を表示し、削除するかどうかを確認します。Proxmox VE ではファイルをクラスタ全体で共有しているため、他の鍵は必ず維持します。DODO が使用を終了した鍵は削除します。
2. **設定**: `/etc/ssh/sshd_config` の先頭に 1 つのブロックとして書き込みます。その後、SSH サーバーが実際に使用している値を確認するため、別のファイルの設定でパスワードログインが有効のまま残ることはありません。以前の実行で無効にした機能は、その実行を[取り消す](#元に戻す)まで無効のままです。
3. **ファイアウォール**: UFW、firewalld、iptables では、新しいポートに現在のポートと同じルールを設定します。アドレスやネットワークカードを限定する条件も引き継ぎ、起動時に読み込まれる保存済みのルールにも追加します。SELinux にも新しいポートを登録します。
4. **ログインテスト**: 一時的な RSA 鍵を使い、スクリプトがサーバー自身にログインできることを確認します。
5. **手動での確認**: 別のウィンドウからログインを確認するまで、以前のポートと新しいポートの両方で待ち受けます。「成功」で以前のポートを閉じ、「未確認」で両方を維持し、「元に戻す」で以前の設定に戻します。OpenWrt では、確認中は新しいポートのみで待ち受けます。
6. **fail2ban**: 10 分以内に 3 回ログインに失敗したアドレスを 12 時間遮断します。1 日に 5 回遮断されたアドレスは 1 週間遮断します。テスト用アドレスの遮断がファイアウォールに反映されたことを確認できた場合のみ「有効」と表示します。fail2ban がすでに動作していて、選択した設定に含まれない場合は、ポートのみ新しい番号に変更します。

手順 5 で確認する前に処理が失敗した場合、接続が切れた場合、または `Ctrl-C` を押した場合は、自動的に以前の設定に戻ります。

**対象外:** nftables に直接記述したルール、CSF などの別のプログラムや独自のスクリプトが起動時に読み込むルール、クラウドのセキュリティグループやルーターなど、サーバー外のファイアウォールとポート転送。TCP 10022 を手動で追加してください。サーバー自身のファイアウォールが新しいポートを遮断する可能性がある場合や、再起動後に遮断する場合、以前のポートは開いたままになります。閉じるには、新しいポートでログインしてからもう一度実行してください。

## 状態の確認

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_CHECK=1 sh
```

```text
Debian GNU/Linux 13 (trixie), OpenSSH

[ ok ] SSH ポート         10022
[ ok ] パスワード          無効
[ -- ] root ログイン      鍵のみ
[ -- ] トンネル           無効
[ ok ] DODO の鍵          root: 4 / 4
[ -- ] 他のアカウント      deploy (1)
[ ok ] fail2ban          有効、遮断中のアドレス: 2
[ -- ] ファイアウォール     nftables
```

`[warn]` は対応が必要な項目です。パスワードログインが可能な場合、DODO の鍵が不足している場合、旧 DODO の鍵が残っている場合、fail2ban の対象が SSH のポートと異なる場合、またはファイアウォールのルールが次回の再起動で失われる場合に表示し、終了コードは 1 になります（それ以外は 0）。「他のアカウント」は、SSH 鍵を持つ他のユーザーです。

## 元に戻す

実行のたびに、元のファイルを `/root/dodo-sshkey-backup/` 内の個別のフォルダに保存します。メニューの「設定を戻す」で一覧から選択できます。メニューを使用しない場合:

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_RESTORE=latest sh
```

`latest` は直前の実行を取り消します。`DODO_RESTORE=20261227-101500` のようにフォルダ名を指定すると、その実行とそれ以降のすべての実行を取り消します。鍵、ポート、パスワードログイン、fail2ban が元の状態に戻ります。以前のポートがその後ファイアウォールで閉じられていた場合は、再び開放します。開放できない場合は、現在の設定を維持します。導入済みのパッケージ、開放したファイアウォールのポート、Debian の更新は元に戻りません。

## 確認なしで実行

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_NONINTERACTIVE=1 sh
```

推奨設定を適用し、他の鍵を削除し（バックアップあり）、ログインテストに成功した時点で以前のポートを閉じます。テストに失敗した場合や実行できない場合は、以前の設定を維持します。サーバー外のファイアウォールまたはポート転送に新しいポートをまだ追加していない場合は、`DODO_KEEP_OLD_SSH_PORT=1` を追加してください。

端末がない環境（cloud-init や、`-t` を付けない `ssh` など）では、`DODO_NONINTERACTIVE=1` の指定が必須です。

<details>
<summary><b>すべての変数</b></summary>

| 変数 | 既定値 | 内容 |
|---|---|---|
| `DODO_NONINTERACTIVE` | `0` | `1`: 確認なしで実行 |
| `DODO_CHECK` | `0` | `1`: 現在の設定の表示のみ |
| `DODO_RESTORE` | 空 | `latest` またはバックアップのフォルダ名: 元に戻す |
| `DODO_LANG` | 選択画面 | `en`、`ja`、`zh`。確認なしの場合は端末の言語 |
| `DODO_INSTALL_KEYS` | `1` | 鍵を導入 |
| `DODO_KEEP_OTHER_KEYS` | `0` | `1`: DODO 以外の鍵を維持 |
| `DODO_USER` | `root` | 鍵を登録するユーザー |
| `DODO_KEY_URL` | このリポジトリ | 鍵の一覧: `https://…` または `file:///パス` |
| `DODO_DISABLE_PASSWORD_LOGIN` | `1` | パスワードログインを無効化 |
| `DODO_CHANGE_SSH_PORT` | `1` | ポートを変更 |
| `DODO_SSH_PORT` | `10022` | 新しいポート |
| `DODO_KEEP_OLD_SSH_PORT` | `0` | `1`: 以前のポートも開いたままにする |
| `DODO_DISABLE_TCP_FORWARDING` | `1` | トンネルとポート転送を無効化 |
| `DODO_LOGIN_TEST` | `1` | `0`: ログインテストを省略 |
| `DODO_ENABLE_FAIL2BAN` | `1` | fail2ban を設定 |
| `DODO_ENABLE_ABUSE_REPORTS` | `0` | `1`: 遮断したアドレスの abuse 連絡先にメールを送信（`sendmail` または `mail` が必要） |
| `DODO_SPAMHAUS_REPORT_TO` | 空 | 上記メールの追加送信先 |
| `DODO_CONFIGURE_PVE_FIREWALL` | `0` | `1`: Proxmox VE のファイアウォールを設定 |
| `DODO_UPGRADE_DEBIAN13` | `0` | `1`: Debian の更新のみ実行 |
| `DODO_DEBIAN13_MIRROR` | `global` | `global`（deb.debian.org）または `cn`（mirrors.aliyun.com） |

有効・無効を切り替える変数に指定できる値は `0` と `1` のみです。メニューでは、有効にする機能は選択した項目で決まります。その他の値はメニューでも適用されます。

</details>

## セキュリティ

- このリポジトリに含まれるのは公開鍵のみです: [`authorized_keys`](authorized_keys)。導入後、DODO は対応する秘密鍵でログインできます。このアクセスを取り消すには、`~/.ssh/authorized_keys` の `# BEGIN DODO-SSHKEY keys` から `# END DODO-SSHKEY keys` までを削除してください。
- 実行前にスクリプトの内容を確認する場合:

  ```sh
  curl -fsSLO https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh
  less import_key.sh
  sh import_key.sh
  ```

- 鍵の一覧は、HTTPS またはローカルファイルからのみ読み込みます。
- ポートとパスワードログインのほかに、次の設定を適用します: root は鍵でのみログイン可能、空のパスワードの禁止、1 接続あたり認証 6 回・セッション 4 個まで、30 秒以内のログイン、agent 転送と X11 転送の無効化、詳細なログイン記録、応答のない接続を 10 分後に切断。
- ログインテストの鍵はテストのたびに作成します。実行できるのは `true` のみで、テスト後すぐに削除します。

## 特別な場合

**GitHub に接続できない場合。** `import_key.sh` と `authorized_keys` を `/root` にコピーして実行します。

```sh
DODO_KEY_URL=file:///root/authorized_keys sh /root/import_key.sh
```

**OpenWrt 19.07。** 先に `opkg update && opkg install ca-bundle libustream-openssl` を実行してください。

**非常に古いサーバー。** 一覧の最初の鍵は RSA 2048 のため、長い鍵に対応していないシステムや機器でも使用できます。7.2 より前の OpenSSH（CentOS 6、Debian 8、Ubuntu 14.04）は、RSA 鍵では SHA-1 署名にのみ対応しており、現在のクライアントは既定でこれを拒否します。その接続に限り、次のように許可してください。

```sh
ssh -o PubkeyAcceptedAlgorithms=+ssh-rsa -o HostKeyAlgorithms=+ssh-rsa \
  -o KexAlgorithms=+diffie-hellman-group14-sha1 -p 10022 root@SERVER
```

### Debian の更新

- Debian 11 はまず 12 に更新します。再起動後にもう一度実行すると 13 に更新します。Debian はリリースを飛ばす更新に対応していません。
- サードパーティのパッケージソースは無効になります。元のファイルはバックアップにあります。変更済みの設定ファイルは維持します。
- 接続が切れても更新は続行します。ログは `/var/log/dodo-debian-upgrade-*.log` です。
- Proxmox VE では利用できません。

### Proxmox VE のファイアウォール

| 対象 | 設定 |
|---|---|
| データセンター設定 | 有効、ebtables 有効、ログ制限 `enable=1,rate=1/second,burst=5`、Input `DROP`、Output `ACCEPT`、Forward `ACCEPT` |
| データセンタールール | TCP 10022、現在の SSH ポート、`Web`、TCP 8006 を許可 |
| ノード設定 | 有効、SMURFS フィルタ有効、TCP flags フィルタ無効、NDP 有効、nftables プレビュー無効、ログレベル `nolog` |

既存のルール、エイリアス、グループは維持します。データセンター設定はクラスタの全ノードに適用されます。

## 問題が発生した場合

| 状況 | 対処方法 |
|---|---|
| 新しいポートに接続できない | サーバー外のファイアウォールまたはポート転送に TCP 10022 を追加してください。それまでは「未確認」または「元に戻す」を選択してください。 |
| 以前のポートが開いたままになっている | 新しいポートがファイアウォールで許可されていることを確認できませんでした。新しいポートでログインしてから、もう一度実行してください。 |
| 自分のアドレスが fail2ban で遮断された | コンソールまたは別のアドレスから実行: `fail2ban-client set sshd unbanip アドレス` |
| 特定のアドレスを遮断の対象から除外したい | `/etc/fail2ban/jail.local` の `[DEFAULT]` セクションの `ignoreip` に追加し、fail2ban を再起動してください。 |
| まったくログインできない | サーバーのコンソールで直前の実行を[取り消して](#元に戻す)ください。 |
| プログラムがエラーを表示した | 詳細はバックアップのフォルダ内の `log` にあります。 |

## 動作確認済みのシステム

Debian 9〜13 と sid、Ubuntu 16.04〜26.04 LTS、CentOS 6 / 7、Rocky Linux 8〜10、Fedora 45、openSUSE Leap 15.6 / Tumbleweed、Alpine 3.25、Arch Linux、Proxmox VE 9.3、OpenWrt 19.07〜24.10（Dropbear は鍵、ポート、パスワードログインのみ対応）。fail2ban はパッケージが提供されているシステムでのみ導入します。CentOS 6 / 7 では提供が終了しています。
