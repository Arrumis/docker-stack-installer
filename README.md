# docker-stack-installer

複数のコンテナサービス用リポジトリをまとめて準備、設定、起動、確認する親リポジトリです。
各サービスのリポジトリを正本として扱い、この親リポジトリは全体をつなぐ入口になります。

## 対象リポジトリ

対象サービスは次のとおりです。

- `infra-reverse-proxy`: 公開入口と証明書
- `infra-cloudflared`: クラウドフレアトンネル（トークン設定後に対象へ追加）
- `infra-fail2ban`: 攻撃元アドレスの遮断とチャット通知
- `infra-munin`: 監視画面
- `app-wordpress`: ブログ
- `app-ttrss`: 記事購読機能（アーカイブ済み。既定では除外）
- `app-tategaki`: 縦書き小説リーダー
- `app-syncthing`: ファイル同期機能
- `app-openvpn`: 遠隔接続サーバー（アーカイブ済み。既定では除外）
- `app-mirakurun-epgstation`: テレビ視聴と番組録画の管理機能
- `app-tanaban`: 棚番帳。非公開リポジトリから明示指定で導入
- `app-imagegen`: ローカル画像生成 API。非公開リポジトリから明示指定で導入
- `app-recorded-samba`: 録画ファイルの共有。ローカル構成を明示指定で使用

既定では `infra-cloudflared`、`app-ttrss`、`app-openvpn` を除外します。
`stack.env.local` の `EXCLUDED_SERVICES` で変更できます。
`EXCLUDED_SERVICES=""` は既定対象のすべてを選びます。
サービス名をコマンドに明示すると、そのサービスだけを処理します。
棚番帳、画像生成、録画 Samba は明示指定または `SERVICES` による指定で対象にできます。

## 新しい Ubuntu PC に導入する

Ubuntu 24.04 / 26.04 系で、まずリポジトリと設定ファイルを準備します。
次は Cloudflare Tunnel を使う場合の例です。Tunnel を使わない場合は
`--public-access tunnel` を省きます。

```bash
bash -lc 'set -e; sudo apt-get update; sudo apt-get install -y ca-certificates curl; curl -fsSL https://raw.githubusercontent.com/Arrumis/docker-stack-installer/main/scripts/bootstrap-clean-ubuntu.sh | bash -s -- --owner Arrumis --guided --prepare-only --public-access tunnel'
```

`--prepare-only` は必要なパッケージ、Docker グループ、リポジトリ、設定の見本を準備します。
対話で指定したドメイン、保存先、認証設定は `stack.service.env.local` に保存されます。
取得対象は `stack.env.local`、サービス設定の上書きは `stack.service.env.local` で確認します。
初めて Docker グループに追加された場合は、一度ログインし直してから続けます。

### 起動前の設定

- Tunnel を使う場合は、非公開の `infra-cloudflared` への取得権限を用意します。
  `infra-cloudflared/.env.local` にコネクター用トークンを設定し、Cloudflare 側の公開ホスト名を
  Traefik の Tunnel 用入口に対応付けます。Traefik の自動証明書取得は省略されます。
- Traefik は起動時に DNS 認証用ファイルをマウントします。LAN などから Traefik に
  直接 HTTPS 接続する場合は、LAN アドレスと有効な DNS 認証用トークンを設定します。
  起動時のファイルの扱いは
  [Traefik 側の手順](https://github.com/Arrumis/infra-reverse-proxy#使い方)を参照します。
- Fail2ban で Cloudflare 側の遮断を使うには、IP リストと API 認証ファイルを設定します。
  Discord の定期通知は別途登録します。 [Fail2ban 側の手順](https://github.com/Arrumis/infra-fail2ban#起動前の-cloudflare-連携)
- 録画系を選ぶ場合は、チューナー、録画用ディスク、設定の保存先を用意します。

**新規DBを使う場合は、準備後に初期設定を実行してから起動します。**
次のドメインは設定した値に置き換えます。WordPress を別のホスト名に置く場合は
`--root-host`、証明書の通知先を指定する場合は `--email` を加えます。
公開URLが HTTP の場合は `--public-scheme http` を指定します。

```bash
cd ~/docker-stack/docker-stack-installer
./scripts/configure-default-envs.sh --domain example.com --public-scheme https
./scripts/run-full-stack.sh --plan
./scripts/run-full-stack.sh
```

既存DBを移す場合は、移行元の認証と移行先の設定をそろえてから起動します。
GitHub からの取得で入るのはサービスの構成です。データとローカルの認証設定は移行元から引き継ぎます。

### 後から再実行する場合

設定を整えた後は `./scripts/run-full-stack.sh` で起動と確認を行います。
次の例はサービスの選択を確認し、ビルドや起動は実行しません。

```bash
./scripts/run-full-stack.sh --plan
./scripts/run-full-stack.sh --plan --no-build app-tategaki
```

ホスト側の Tailscale は別途設定します。Palworld はこのインストーラの対象外です。

### 棚番帳を追加する

```bash
./scripts/bootstrap-repos.sh app-tanaban
(cd ../app-tanaban && ./scripts/setup.sh)
vim ../app-tanaban/.env
./scripts/run-full-stack.sh --skip-bootstrap app-tanaban
```

GitHub の `tanaban` へのアクセス権が必要です。既定の 8080 番を使うサービスがある場合は
`TANABAN_PORT` を変更します。HTTPS で公開する場合は `TANABAN_ORIGIN` に外部オリジン、
Traefik の `.env.local` に `TANABAN_HOST` と `TANABAN_GATEWAY_UPSTREAM` を設定します。
棚番帳の SQLite は専用ボリュームに保存されます。旧構成から移行する場合は別途、
既存 SQLite のバックアップを取り、移行先で読み取れることを確認してから切り替えます。

### 画像生成を追加する

GitHub の非公開 `app-imagegen` を取得できる認証と、NVIDIA GPU、
`/mnt/llm-models` のマウントが必要です。

```bash
./scripts/bootstrap-repos.sh app-imagegen
(cd ../app-imagegen && ./scripts/setup.sh)
./scripts/run-full-stack.sh --plan app-imagegen
```

画像生成リポジトリの README に沿ってモデルの配置とイメージの取得を済ませた後、
`./scripts/run-full-stack.sh --skip-bootstrap app-imagegen` で起動します。
API キー、モデル、生成画像は SSD 側に保存します。

### 録画 Samba を既存のローカル構成から使う

`STACK_ROOT` の下の `app-recorded-samba` に、`compose.yaml`、`.env.local` と
Samba のビルド元を配置します。録画ディレクトリのマウントと、既存 Samba との
ポート重複を確認した上で `./scripts/run-full-stack.sh --plan app-recorded-samba` を実行します。

### ホスト固有の Compose 設定

サービス配下の `compose.override.yaml` は、基本設定やインストーラ指定の追加設定の後に
読み込まれます。チューナーを独自に指定済みの場合は
`APP_MIRAKURUN_EPGSTATION__COMPOSE_OVERRIDE=none` で自動選択を無効にできます。

## 変更する値

公開用の見本には、公開リポジトリに上げてもよい仮の値だけを書いています。
実際の値は `stack.env.local` または `stack.service.env.local` に書きます。

よく変更する値:

- `GLOBAL__DOMAIN`: 公開するドメインです。
- `GLOBAL__ROOT_HOST`: 親ドメイン直下で使うホスト名です。
- `GLOBAL__LETSENCRYPT_EMAIL`: 証明書通知を受け取るメールアドレスです。
- `GLOBAL__HOST_DATA_ROOT`: 各サービスの永続データを置く親ディレクトリです。
- `GLOBAL__RECORDED_ROOT`: 録画ファイルを置くディレクトリです。
- `GLOBAL__BASIC_AUTH_USER` と `GLOBAL__BASIC_AUTH_PASSWORD`: 管理系画面の認証情報です。
- `GLOBAL__DISCORD_WEBHOOK_URL`: 攻撃遮断通知の送信先アドレスです。

パスワードや通知先アドレスは秘密値です。公開リポジトリに上げるファイルへは書きません。

## 既存ハードディスクを使う場合

既存データを使う場合も、基本は対話式の導入を使います。
このリポジトリのスクリプトは、既存データの削除や大規模なコピーを勝手には行いません。

標準の保存先名:

- ブログ: `wp/html`、`wp/db_data`
- 記事購読機能: `ttrss/ttrss_app`、`ttrss/ttrss_db`、`ttrss/config.d`
- 縦書き小説リーダー: `tategaki`
- ファイル同期機能: `sync/config`、`sync/data`
- 遠隔接続サーバー: `openvpn`
- テレビ視聴・番組録画管理: `mirakurun/*`、`epgstation/*`、`recorded`

ブログのデータベースは、稼働中のディレクトリをそのままコピーせず、ダンプから復元します。
詳しくは`app-wordpress`の説明書を見てください。

録画系はホスト側のチューナードライバや `pcscd` 停止が必要です。
Munin を選んだ場合も、ホスト側の munin-node が準備されます。

## 生成される控え

インストール後に `local-install-summary.md` を作ります。
そのパソコンで使った設定を確認するための控えです。

```bash
less local-install-summary.md
```

このファイルは公開リポジトリに上げない設定です。

## よく使う確認

全体の配置を確認します。

```bash
./scripts/check-layout.sh
```

起動状態を確認します。

```bash
./scripts/verify-stack.sh
```

公開アドレスを確認します。除外設定に従い、サービス名を渡すと対象を絞れます。
Traefik 管理画面も検査する場合は `PUBLIC_CHECK_TRAEFIK_DASHBOARD=true` を指定します。

```bash
./scripts/check-public-urls.sh
```

## 補足

- 過去のコミット内容は`docs/COMMIT_HISTORY_JA.md`の日本語メモで確認できます。
- 各サービス固有の設定は、それぞれのリポジトリで管理します。
- 個別サービスの細かい設定は、それぞれの説明書と`.env.example`を確認します。

## 安全な運用への変更

新規DBの認証情報は各サービスのscripts/init-secrets.pyで生成し、既存DBがある場合の初期値自動変更は拒否します。対応するサービスリポジトリを先に更新してください。公開URL確認のActionsでは通常のパスワード入力を廃止しました。認証付き検査にはRepository SecretsのPUBLIC_CHECK_BASIC_AUTH_USERとPUBLIC_CHECK_BASIC_AUTH_PASSWORDを設定し、authenticated_checkを有効にしてください。Secrets不足は失敗、認証付き検査の401も失敗です。無効時は認証なしでの検査のみ行います。
