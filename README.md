# docker-stack-installer

複数のコンテナサービス用リポジトリをまとめて準備、設定、起動、確認する親リポジトリです。
各サービスのリポジトリを正本として扱い、この親リポジトリは全体をつなぐ入口になります。

## 対象リポジトリ

標準では次を扱います。

- `infra-reverse-proxy`: 公開入口と証明書
- `infra-cloudflared`: クラウドフレアトンネル（トークン設定後に対象へ追加）
- `infra-fail2ban`: 攻撃元アドレスの遮断とチャット通知
- `infra-munin`: 監視画面
- `app-wordpress`: ブログ
- `app-ttrss`: 記事購読機能（既定では除外、必要時のみ起動）
- `app-tategaki`: 縦書き小説リーダー
- `app-syncthing`: ファイル同期機能
- `app-openvpn`: 遠隔接続サーバー（既定では除外、テイルスケールを常用）
- `app-mirakurun-epgstation`: テレビ視聴と番組録画の管理機能

既定では `infra-cloudflared`、`app-ttrss`、`app-openvpn` を起動対象から外します。
クラウドフレアトンネルを使う場合は、`infra-cloudflared/.env.local`へトークンを設定してから
`EXCLUDED_SERVICES`から`infra-cloudflared`を外します。

## 最短手順

Ubuntu 24.04 / 26.04 系の新しい環境では、まず次を実行します。

```bash
bash -lc 'set -e; sudo apt-get update; sudo apt-get install -y ca-certificates curl; curl -fsSL https://raw.githubusercontent.com/Arrumis/docker-stack-installer/main/scripts/bootstrap-clean-ubuntu.sh | bash -s -- --owner Arrumis --guided'
```

このコマンドで行うこと:

- 必要なパッケージを入れる
- このリポジトリと各サービス用リポジトリを取得する
- `stack.env.local` と `stack.service.env.local` を作る
- 各サービスの `.env.local` を作る
- 対話式で必要な値を聞く
- コンテナサービスを起動する
- 起動確認を行う

途中で聞かれる主な内容:

- 公開ドメイン名
- 証明書通知を受け取るメールアドレス
- 永続データの保存先
- 録画ファイルの保存先
- 簡易認証のユーザー名とパスワード
- 遠隔接続サーバーの管理者パスワード
- 今回インストールしないサービス

分からない項目は入力確定キーで既定値を使えます。

## 後から再実行する場合

設定を直したあと、起動と確認をまとめて行います。

```bash
cd ~/docker-stack/docker-stack-installer
./scripts/run-full-stack.sh
```

準備だけ行ってから手で設定したい場合:

```bash
bash -lc 'set -e; sudo apt-get update; sudo apt-get install -y ca-certificates curl; curl -fsSL https://raw.githubusercontent.com/Arrumis/docker-stack-installer/main/scripts/bootstrap-clean-ubuntu.sh | bash -s -- --owner Arrumis --prepare-only'
```

その後で `stack.service.env.local` を編集します。

```bash
cd ~/docker-stack/docker-stack-installer
nano stack.service.env.local
./scripts/run-full-stack.sh
```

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
この部分だけは、コンテナの外側にも変更が入ります。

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

公開アドレスを確認します。

```bash
./scripts/check-public-urls.sh
```

## 補足

- 過去のコミット内容は`docs/COMMIT_HISTORY_JA.md`の日本語メモで確認できます。
- この親リポジトリだけで完結するのではなく、各サービス用リポジトリと合わせて使います。
- 個別サービスの細かい設定は、それぞれの説明書と`.env.example`を確認します。

## 安全な運用への変更

新規DBの認証情報は各サービスのscripts/init-secrets.pyで生成し、既存DBがある場合の初期値自動変更は拒否します。対応するサービスリポジトリを先に更新してください。公開URL確認のActionsでは通常のパスワード入力を廃止しました。認証付き検査にはRepository SecretsのPUBLIC_CHECK_BASIC_AUTH_USERとPUBLIC_CHECK_BASIC_AUTH_PASSWORDを設定し、authenticated_checkを有効にしてください。Secrets不足は失敗、認証付き検査の401も失敗です。無効時は認証なしでの検査のみ行います。
