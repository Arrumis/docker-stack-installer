#!/usr/bin/env bash
set -euo pipefail

INSTALL_USER="${SUDO_USER:-${USER}}"
USER_HOME="$(getent passwd "${INSTALL_USER}" | cut -d: -f6)"
USER_HOME="${USER_HOME:-${HOME}}"
STACK_ROOT="${STACK_ROOT:-${USER_HOME}/docker-stack}"
STACK_GITHUB_OWNER="${STACK_GITHUB_OWNER:-your-github-user}"
CLONE_PROTOCOL="${CLONE_PROTOCOL:-https}"
umask 077

# raw.githubusercontent.com から直接実行したブランチと、取得するブランチを合わせる。
# 通常運用では main を使い、検証ブランチを使う場合だけ --branch で明示する。
INSTALLER_BRANCH="${INSTALLER_BRANCH:-main}"
DOMAIN="${DOMAIN:-}"
ROOT_HOST="${ROOT_HOST:-}"
LETSENCRYPT_EMAIL="${LETSENCRYPT_EMAIL:-}"
PUBLIC_SCHEME="${PUBLIC_SCHEME:-http}"
OPENVPN_ADMIN_PASSWORD="${OPENVPN_ADMIN_PASSWORD:-}"
BASIC_AUTH_USER="${BASIC_AUTH_USER:-admin}"
BASIC_AUTH_PASSWORD="${BASIC_AUTH_PASSWORD:-}"
HOST_DATA_ROOT="${HOST_DATA_ROOT:-}"
RECORDED_ROOT="${RECORDED_ROOT:-}"
AUTO_ENABLE_HTTPS="${AUTO_ENABLE_HTTPS:-1}"
PUBLIC_ACCESS_MODE="${PUBLIC_ACCESS_MODE:-direct}"
INSTALLER_DIR="${INSTALLER_DIR:-${STACK_ROOT}/docker-stack-installer}"
SKIP_INSTALL="${SKIP_INSTALL:-0}"
SKIP_VERIFY="${SKIP_VERIFY:-0}"
PREPARE_ONLY="${PREPARE_ONLY:-0}"
GUIDED="${GUIDED:-0}"
TEMP_DIRS=()

cleanup_bootstrap() {
  local temp_dir

  for temp_dir in "${TEMP_DIRS[@]:-}"; do
    if [[ -n "${temp_dir}" && -d "${temp_dir}" ]]; then
      rm -rf "${temp_dir}"
    fi
  done
}

on_bootstrap_exit() {
  local status=$?

  cleanup_bootstrap

  if [[ "${status}" -ne 0 ]]; then
    cat >&2 <<EOF

インストールが途中で止まりました。
一時ファイルは掃除しました。
取得済みリポジトリと設定ファイルは再実行に使えるため残しています。

再実行する場合:
  cd ${INSTALLER_DIR}
  ./scripts/run-full-stack.sh
EOF
  fi

  exit "${status}"
}

trap on_bootstrap_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
  cat <<'EOF'
使い方:
  bootstrap-clean-ubuntu.sh [options]

主なオプション:
  --guided                       対話式で必要値を聞き、そのままインストールまで進めます
  --prepare-only                 必要パッケージ、リポジトリ取得、設定作成まで行って止めます
  --domain <domain>              公開ドメインです。例: sample.com
  --owner <github-owner>         GitHub のユーザー名または owner 名です

詳細オプション:
  --root-host <host>             WordPress を出すルートホスト名です。省略時は domain と同じです
  --email <email>                Let's Encrypt の通知メールです
  --public-scheme <http|https>   公開URLの方式です
  --stack-root <path>            リポジトリを取得する親ディレクトリです
  --protocol <https|ssh>         関連リポジトリの取得方式です
  --branch <branch>              docker-stack-installer の branch です。通常は指定不要です
  --exclude-services <list>      インストールしないDockerを空白区切りで指定します
  --openvpn-admin-password <pw>  OpenVPN 管理者パスワードです
  --basic-auth-user <user>       保護された管理画面の Basic 認証ユーザー名です
  --basic-auth-password <pw>     保護された管理画面の Basic 認証パスワードです
  --host-data-root <path>        永続データの親ディレクトリです
  --recorded-root <path>         録画ファイルの親ディレクトリです
  --public-access <direct|tunnel> 公開方式です（既定は direct）
  --skip-https                   HTTPS 自動昇格を行いません
  --skip-install                 リポジトリと設定の準備後にインストールせず止めます
  --skip-verify                  最後の verify-stack.sh を省略します
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain)
      DOMAIN="$2"
      shift 2
      ;;
    --root-host)
      ROOT_HOST="$2"
      shift 2
      ;;
    --email)
      LETSENCRYPT_EMAIL="$2"
      shift 2
      ;;
    --public-scheme)
      PUBLIC_SCHEME="$2"
      shift 2
      ;;
    --stack-root)
      STACK_ROOT="$2"
      INSTALLER_DIR="${STACK_ROOT}/docker-stack-installer"
      shift 2
      ;;
    --owner)
      STACK_GITHUB_OWNER="$2"
      shift 2
      ;;
    --protocol)
      CLONE_PROTOCOL="$2"
      shift 2
      ;;
    --branch)
      INSTALLER_BRANCH="$2"
      shift 2
      ;;
    --exclude-services)
      EXCLUDED_SERVICES="$2"
      shift 2
      ;;
    --openvpn-admin-password)
      OPENVPN_ADMIN_PASSWORD="$2"
      shift 2
      ;;
    --basic-auth-user)
      BASIC_AUTH_USER="$2"
      shift 2
      ;;
    --basic-auth-password)
      BASIC_AUTH_PASSWORD="$2"
      shift 2
      ;;
    --host-data-root)
      HOST_DATA_ROOT="$2"
      shift 2
      ;;
    --recorded-root)
      RECORDED_ROOT="$2"
      shift 2
      ;;
    --guided)
      GUIDED=1
      shift
      ;;
    --prepare-only)
      PREPARE_ONLY=1
      SKIP_INSTALL=1
      shift
      ;;
    --public-access)
      PUBLIC_ACCESS_MODE="$2"
      shift 2
      ;;
    --skip-https)
      AUTO_ENABLE_HTTPS=0
      shift
      ;;
    --skip-install)
      SKIP_INSTALL=1
      shift
      ;;
    --skip-verify)
      SKIP_VERIFY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "不明なオプションです: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

prompt_value() {
  local var_name="$1"
  local label="$2"
  local default_value="${3:-}"
  local answer

  if [[ -n "${default_value}" ]]; then
    read -r -p "${label} [${default_value}]: " answer </dev/tty
    printf -v "${var_name}" '%s' "${answer:-${default_value}}"
  else
    read -r -p "${label}: " answer </dev/tty
    printf -v "${var_name}" '%s' "${answer}"
  fi
}

clear_guided_screen() {
  local title="$1"

  [[ "${GUIDED}" -eq 1 ]] || return 0

  if command -v clear >/dev/null 2>&1; then
    clear >/dev/tty 2>/dev/null || true
  else
    printf '\033c' >/dev/tty
  fi

  cat >/dev/tty <<EOF
docker-stack-installer 対話式セットアップ

${title}

EOF
}

prompt_secret() {
  local var_name="$1"
  local label="$2"
  local answer

  read -r -s -p "${label}: " answer </dev/tty
  printf '\n' >/dev/tty
  printf -v "${var_name}" '%s' "${answer}"
}

prompt_secret_confirm() {
  local var_name="$1"
  local label="$2"
  local answer
  local confirm

  while true; do
    read -r -s -p "${label}: " answer </dev/tty
    printf '\n' >/dev/tty
    read -r -s -p "${label}（確認のためもう一度）: " confirm </dev/tty
    printf '\n' >/dev/tty

    if [[ "${answer}" == "${confirm}" ]]; then
      printf -v "${var_name}" '%s' "${answer}"
      return 0
    fi

    echo "入力が一致しません。もう一度入力してください。" >/dev/tty
  done
}

prompt_yes_no() {
  local var_name="$1"
  local label="$2"
  local default_value="${3:-y}"
  local answer
  local prompt_suffix

  if [[ "${default_value}" == "y" ]]; then
    prompt_suffix="Y/n"
  else
    prompt_suffix="y/N"
  fi

  read -r -p "${label} [${prompt_suffix}]: " answer </dev/tty
  answer="${answer:-${default_value}}"
  case "${answer}" in
    y|Y|yes|YES)
      printf -v "${var_name}" '%s' "1"
      ;;
    *)
      printf -v "${var_name}" '%s' "0"
      ;;
  esac
}

expand_user_path() {
  local value="$1"

  case "${value}" in
    "~")
      printf '%s\n' "${USER_HOME}"
      ;;
    "~/"*)
      printf '%s/%s\n' "${USER_HOME}" "${value#\~/}"
      ;;
    */~/*)
      # 古い入力や手動編集で /home/user/~/docker-data のような値が残っても、
      # 以後の env には通常の絶対パスとして保存する。
      printf '%s\n' "${value//\/~\//\/}"
      ;;
    *)
      printf '%s\n' "${value}"
      ;;
  esac
}

print_available_services() {
  local services_file="${INSTALLER_DIR}/repos/services.tsv"

  if [[ ! -f "${services_file}" ]]; then
    echo "  サービス一覧ファイルがまだありません。" >/dev/tty
    return 0
  fi

  awk -F '\t' '
    $0 !~ /^[[:space:]]*#/ && NF >= 2 {
      printf "  - %-28s %s\n", $1, $2
    }
  ' "${services_file}" >/dev/tty
}

case "${PUBLIC_ACCESS_MODE}" in
  direct) ;;
  tunnel)
    PUBLIC_SCHEME=https
    AUTO_ENABLE_HTTPS=0
    ;;
  *)
    echo "--public-access は direct または tunnel を指定してください。" >&2
    exit 1
    ;;
esac

if [[ "${GUIDED}" -eq 1 ]]; then
  if [[ ! -r /dev/tty ]]; then
    echo "--guided は対話入力できる端末で実行してください。" >&2
    exit 1
  fi

  cat >/dev/tty <<'EOF'
対話式セットアップを開始します。
分からない項目は Enter で既定値を使えます。
EOF

  while [[ -z "${DOMAIN}" ]]; do
    clear_guided_screen "1. 公開ドメイン名"
    prompt_value DOMAIN "公開ドメイン名" "${DOMAIN}"
  done

  ROOT_HOST="${ROOT_HOST:-${DOMAIN}}"
  LETSENCRYPT_EMAIL="${LETSENCRYPT_EMAIL:-admin@${DOMAIN}}"
  HOST_DATA_ROOT="${HOST_DATA_ROOT:-~/docker-data}"
  RECORDED_ROOT="${RECORDED_ROOT:-~/docker-data/recorded}"
  if [[ "${AUTO_ENABLE_HTTPS}" -eq 1 && "${PUBLIC_SCHEME}" == "http" ]]; then
    PUBLIC_SCHEME="https"
  fi

  clear_guided_screen "2. WordPress を出すルートホスト名"
  prompt_value ROOT_HOST "WordPress を出すルートホスト名" "${ROOT_HOST}"
  if [[ "${PUBLIC_ACCESS_MODE}" == direct ]]; then
    clear_guided_screen "3. Let's Encrypt 通知メール"
    prompt_value LETSENCRYPT_EMAIL "Let's Encrypt 通知メール" "${LETSENCRYPT_EMAIL}"
    clear_guided_screen "4. 公開URLの方式"
    prompt_value PUBLIC_SCHEME "公開URLの方式 http または https" "${PUBLIC_SCHEME}"
  fi
  clear_guided_screen "5. 保存先ディレクトリ"
  cat >/dev/tty <<'EOF'
永続データの親ディレクトリ:
  各DockerのDB、設定、アップロードファイルなどを保存する場所です。
  例: ~/docker-data
  旧PCのHDDを移した場合は、先に `ln -s /mnt/.../var/docker/* ~/docker-data/` のように
  旧データ名をこの配下へリンクしておくと、そのまま引き継ぎやすくなります。
  `~/` は使えます。保存時は /home/... の絶対パスへ変換します。

録画ファイルの親ディレクトリ:
  EPGStation の録画ファイルを保存する場所です。
  例: ~/docker-data/recorded
  録画系を使わない場合でも、そのまま Enter で問題ありません。
EOF
  prompt_value HOST_DATA_ROOT "永続データの親ディレクトリ" "${HOST_DATA_ROOT}"
  prompt_value RECORDED_ROOT "録画ファイルの親ディレクトリ" "${RECORDED_ROOT}"
  clear_guided_screen "6. 管理画面 Basic 認証ユーザー名"
  prompt_value BASIC_AUTH_USER "管理画面 Basic 認証ユーザー名" "${BASIC_AUTH_USER}"
  if [[ -z "${BASIC_AUTH_PASSWORD}" ]]; then
    clear_guided_screen "7. 管理画面 Basic 認証パスワード"
    prompt_secret_confirm BASIC_AUTH_PASSWORD "管理画面 Basic 認証パスワード。空なら自動生成"
  fi
fi

if [[ "${PREPARE_ONLY}" -eq 0 && "${GUIDED}" -eq 0 && -z "${DOMAIN}" ]]; then
  echo "--guided または --prepare-only を使わない場合は --domain が必要です。" >&2
  exit 1
fi

if [[ "${STACK_GITHUB_OWNER}" == "your-github-user" ]]; then
  echo "--owner が必要です。GitHub のユーザー名または owner 名を指定してください。" >&2
  exit 1
fi

if ! grep -qi 'ubuntu' /etc/os-release 2>/dev/null; then
  echo "この bootstrap スクリプトは現在 Ubuntu ホストを前提にしています。" >&2
  exit 1
fi

if [[ -n "${DOMAIN}" ]]; then
  ROOT_HOST="${ROOT_HOST:-${DOMAIN}}"
  LETSENCRYPT_EMAIL="${LETSENCRYPT_EMAIL:-admin@${DOMAIN}}"
fi

if [[ -n "${HOST_DATA_ROOT}" ]]; then
  HOST_DATA_ROOT="$(expand_user_path "${HOST_DATA_ROOT}")"
fi
if [[ -n "${RECORDED_ROOT}" ]]; then
  RECORDED_ROOT="$(expand_user_path "${RECORDED_ROOT}")"
fi

sudo -v

export DEBIAN_FRONTEND=noninteractive
# sudo は環境変数を落とすことがあるため、apt/dpkg へ明示的に渡す。
# docker.io のインストール後処理はデーモン再起動確認を出すことがあるので、
# 新規インストールでは非対話で再起動可として進める。
echo 'docker.io docker.io/restart boolean true' | sudo debconf-set-selections
sudo env DEBIAN_FRONTEND=noninteractive apt-get update
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl git docker.io docker-compose-v2
sudo systemctl enable --now docker
sudo usermod -aG docker "${USER}"

random_secret_local() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 16
  else
    tr -dc 'a-zA-Z0-9' </dev/urandom | head -c 32
    printf '\n'
  fi
}

if [[ "${GUIDED}" -eq 1 ]]; then
  BASIC_AUTH_PASSWORD="${BASIC_AUTH_PASSWORD:-$(random_secret_local)}"
fi

mkdir -p "${STACK_ROOT}"

if [[ ! -d "${INSTALLER_DIR}/.git" ]]; then
  case "${CLONE_PROTOCOL}" in
    ssh)
      git clone --branch "${INSTALLER_BRANCH}" --single-branch "git@github.com:${STACK_GITHUB_OWNER}/docker-stack-installer.git" "${INSTALLER_DIR}"
      ;;
    https)
      git clone --branch "${INSTALLER_BRANCH}" --single-branch "https://github.com/${STACK_GITHUB_OWNER}/docker-stack-installer.git" "${INSTALLER_DIR}"
      ;;
    *)
      echo "未対応のリポジトリ取得方式です: ${CLONE_PROTOCOL}" >&2
      exit 1
      ;;
  esac
else
  git -C "${INSTALLER_DIR}" fetch origin "${INSTALLER_BRANCH}"
  git -C "${INSTALLER_DIR}" checkout "${INSTALLER_BRANCH}"
  git -C "${INSTALLER_DIR}" pull --ff-only origin "${INSTALLER_BRANCH}"
fi

if [[ ! -v EXCLUDED_SERVICES ]]; then
  EXCLUDED_SERVICES="$(<"${INSTALLER_DIR}/repos/default-excluded-services.txt")"
  if [[ "${PUBLIC_ACCESS_MODE}" == tunnel ]]; then
    read -r -a default_exclusions <<<"${EXCLUDED_SERVICES}"
    EXCLUDED_SERVICES=""
    for excluded_service in "${default_exclusions[@]}"; do
      if [[ "${excluded_service}" != infra-cloudflared ]]; then
        EXCLUDED_SERVICES+="${EXCLUDED_SERVICES:+ }${excluded_service}"
      fi
    done
  fi
fi

if [[ "${GUIDED}" -eq 1 ]]; then
  clear_guided_screen "9. インストールしないDocker"
  cat >/dev/tty <<'EOF'
ここには「今回は入れないサービス名」を空白区切りで書きます。
Enter で表示中の除外設定を使います。除外を空にするには「-」を入力します。

現在の管理対象:
EOF
  print_available_services
  cat >/dev/tty <<'EOF'

例:
  app-openvpn app-syncthing

EOF
  prompt_value EXCLUDED_SERVICES "インストールしないサービス" "${EXCLUDED_SERVICES}"
  if [[ "${EXCLUDED_SERVICES}" == - ]]; then
    EXCLUDED_SERVICES=""
  fi
  read -r -a excluded_services <<<"${EXCLUDED_SERVICES}"
  if [[ -z "${OPENVPN_ADMIN_PASSWORD}" && " ${excluded_services[*]} " != *" app-openvpn "* ]]; then
    prompt_secret_confirm OPENVPN_ADMIN_PASSWORD "OpenVPN 管理者パスワード。空なら既存設定を維持します"
  fi

  if [[ "${PREPARE_ONLY}" -eq 0 ]]; then
    clear_guided_screen "10. インストール開始確認"
    install_now=1
    prompt_yes_no install_now "このままインストールと起動確認まで進めますか" "y"
    if [[ "${install_now}" -eq 0 ]]; then
      SKIP_INSTALL=1
    fi
  else
    SKIP_INSTALL=1
  fi
fi

(
  cd "${INSTALLER_DIR}"
  export STACK_ENV_FILE=/dev/null UNIFIED_ENV_FILE=/dev/null EXCLUDED_SERVICES
  source ./scripts/common.sh
  list_target_services >/dev/null
)
(
  umask 077
  printf 'STACK_ROOT=%q\nSTACK_GITHUB_OWNER=%q\nCLONE_PROTOCOL=%q\nINSTALLER_BRANCH=%q\nEXCLUDED_SERVICES=%q\nAUTO_ENABLE_HTTPS=%q\nPUBLIC_ACCESS_MODE=%q\n' \
    "${STACK_ROOT}" "${STACK_GITHUB_OWNER}" "${CLONE_PROTOCOL}" "${INSTALLER_BRANCH}" \
    "${EXCLUDED_SERVICES}" "${AUTO_ENABLE_HTTPS}" "${PUBLIC_ACCESS_MODE}" >"${INSTALLER_DIR}/stack.env.local"
)

env_set_file_local() {
  local file_path="$1"
  local key="$2"
  local value="$3"

  [[ -n "${value}" ]] || return 0
  printf -v value '%q' "${value}"

  if grep -qE "^${key}=" "${file_path}" 2>/dev/null; then
    local replacement
    replacement="${value//\\/\\\\}"
    replacement="${replacement//&/\\&}"
    replacement="${replacement//|/\\|}"
    sed -i "s|^${key}=.*|${key}=${replacement}|" "${file_path}"
  else
    printf '%s=%s\n' "${key}" "${value}" >>"${file_path}"
  fi
}

run_with_docker_group() {
  local command_string="$1"
  local wrapper_dir
  if docker info >/dev/null 2>&1; then
    bash -lc "${command_string}"
  elif command -v sg >/dev/null 2>&1; then
    sg docker -c "${command_string}"
  else
    wrapper_dir="$(mktemp -d)"
    TEMP_DIRS+=("${wrapper_dir}")
    cat >"${wrapper_dir}/docker" <<'EOF'
#!/usr/bin/env bash
exec sudo docker "$@"
EOF
    chmod +x "${wrapper_dir}/docker"
    set +e
    PATH="${wrapper_dir}:${PATH}" bash -lc "${command_string}"
    local command_status=$?
    set -e
    rm -rf "${wrapper_dir}"
    TEMP_DIRS=("${TEMP_DIRS[@]/${wrapper_dir}/}")
    return "${command_status}"
  fi
}

shell_quote() {
  printf '%q' "$1"
}

repo_cmd_prefix="cd $(shell_quote "${INSTALLER_DIR}")"
configure_cmd="${repo_cmd_prefix} && ./scripts/configure-default-envs.sh --domain $(shell_quote "${DOMAIN}") --root-host $(shell_quote "${ROOT_HOST}") --email $(shell_quote "${LETSENCRYPT_EMAIL}") --public-scheme $(shell_quote "${PUBLIC_SCHEME}") --basic-auth-user $(shell_quote "${BASIC_AUTH_USER}")"
if [[ -n "${BASIC_AUTH_PASSWORD}" ]]; then
  configure_cmd="${configure_cmd} --basic-auth-password $(shell_quote "${BASIC_AUTH_PASSWORD}")"
fi
if [[ -n "${OPENVPN_ADMIN_PASSWORD}" ]]; then
  configure_cmd="${configure_cmd} --openvpn-admin-password $(shell_quote "${OPENVPN_ADMIN_PASSWORD}")"
fi

run_with_docker_group "${repo_cmd_prefix} && ./scripts/bootstrap-repos.sh"
run_with_docker_group "${repo_cmd_prefix} && ./scripts/init-env-files.sh"

if [[ -n "${DOMAIN}" || -n "${HOST_DATA_ROOT}" || -n "${RECORDED_ROOT}" ]]; then
  unified_env_path="${INSTALLER_DIR}/stack.service.env.local"
  env_set_file_local "${unified_env_path}" "GLOBAL__DOMAIN" "${DOMAIN}"
  env_set_file_local "${unified_env_path}" "GLOBAL__ROOT_HOST" "${ROOT_HOST}"
  env_set_file_local "${unified_env_path}" "GLOBAL__PUBLIC_SCHEME" "${PUBLIC_SCHEME}"
  env_set_file_local "${unified_env_path}" "GLOBAL__LETSENCRYPT_EMAIL" "${LETSENCRYPT_EMAIL}"
  env_set_file_local "${unified_env_path}" "GLOBAL__BASIC_AUTH_USER" "${BASIC_AUTH_USER}"
  env_set_file_local "${unified_env_path}" "GLOBAL__BASIC_AUTH_PASSWORD" "${BASIC_AUTH_PASSWORD}"
  env_set_file_local "${unified_env_path}" "GLOBAL__HOST_DATA_ROOT" "${HOST_DATA_ROOT}"
  env_set_file_local "${unified_env_path}" "GLOBAL__RECORDED_ROOT" "${RECORDED_ROOT}"
  env_set_file_local "${unified_env_path}" "GLOBAL__PROXY_NETWORK_NAME" "proxy-network"
  env_set_file_local "${unified_env_path}" "GLOBAL__PROXY_LOG_DIR" "${STACK_ROOT%/}/infra-reverse-proxy/data/log"
fi

if [[ "${PREPARE_ONLY}" -eq 0 ]]; then
  run_with_docker_group "${configure_cmd}"
fi

run_with_docker_group "${repo_cmd_prefix} && ./scripts/doctor.sh"

if [[ "${PREPARE_ONLY}" -eq 1 ]]; then
  cat <<EOF
準備が完了しました。

インストーラリポジトリ:
  ${INSTALLER_DIR}

次の手順:
  cd ${INSTALLER_DIR}
  stack.env.local と stack.service.env.local を編集
  ./scripts/run-full-stack.sh
EOF
  exit 0
fi

if [[ "${SKIP_INSTALL}" -eq 0 ]]; then
  run_command="${repo_cmd_prefix} && ./scripts/run-full-stack.sh --skip-bootstrap --skip-init-env"
  if [[ "${SKIP_VERIFY}" -eq 1 ]]; then
    run_command="${run_command} --skip-verify"
  fi
  run_with_docker_group "${run_command}"
fi

cat <<EOF
Bootstrap が完了しました。

インストーラリポジトリ:
  ${INSTALLER_DIR}

次によく使うコマンド:
  cd ${INSTALLER_DIR}
  ./scripts/run-full-stack.sh
EOF
