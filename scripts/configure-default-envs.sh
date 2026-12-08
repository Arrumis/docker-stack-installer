#!/usr/bin/env bash
set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

DOMAIN="${DOMAIN:-}"
ROOT_HOST="${ROOT_HOST:-}"
LETSENCRYPT_EMAIL="${LETSENCRYPT_EMAIL:-}"
PUBLIC_SCHEME="${PUBLIC_SCHEME:-http}"
OPENVPN_ADMIN_PASSWORD="${OPENVPN_ADMIN_PASSWORD:-}"
BASIC_AUTH_USER="${BASIC_AUTH_USER:-admin}"
BASIC_AUTH_PASSWORD="${BASIC_AUTH_PASSWORD:-}"

usage() {
  cat <<'EOF'
使い方: ./scripts/configure-default-envs.sh [オプション] [サービス名 ...]

Options:
  --domain <domain>              Base public domain, e.g. sample.com
  --root-host <host>             Root host served by WordPress (default: same as domain)
  --email <email>                Email address used by certbot metadata
  --public-scheme <http|https>   Public URL scheme used for generated app URLs
  --openvpn-admin-password <pw>  OpenVPN admin password to store in .env.local
  --basic-auth-user <user>       Basic auth user for protected proxy routes
  --basic-auth-password <pw>     Basic auth password for protected proxy routes
  --excluded-services <list>     Space-separated services to store in stack.env.local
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
    --excluded-services)
      EXCLUDED_SERVICES_OVERRIDE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --*)
      echo "不明なオプションです: $1" >&2
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

if [[ -z "${DOMAIN}" ]]; then
  echo "--domain is required" >&2
  exit 1
fi

ROOT_HOST="${ROOT_HOST:-${DOMAIN}}"
LETSENCRYPT_EMAIL="${LETSENCRYPT_EMAIL:-admin@${DOMAIN}}"

random_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 16
  else
    python3 -c 'import secrets; print(secrets.token_hex(32))'
  fi
}

BASIC_AUTH_PASSWORD="${BASIC_AUTH_PASSWORD:-$(random_secret)}"

env_set_if_placeholder() {
  local file_path="$1"
  local key="$2"
  local fallback_value="$3"
  local current_value

  current_value="$(env_get_file "${file_path}" "${key}" || true)"
  case "${current_value}" in
    ""|change-me|change-me-root|example.local|admin@example.local|http://localhost:8280/tt-rss/)
      env_set_file "${file_path}" "${key}" "${fallback_value}"
      ;;
  esac
}

env_set_if_placeholder_or_default() {
  local file_path="$1"
  local key="$2"
  local fallback_value="$3"
  local default_value="$4"
  local current_value

  current_value="$(env_get_file "${file_path}" "${key}" || true)"
  if [[ "${current_value}" == "${default_value}" ]]; then
    env_set_file "${file_path}" "${key}" "${fallback_value}"
    return 0
  fi

  env_set_if_placeholder "${file_path}" "${key}" "${fallback_value}"
}

primary_interface() {
  ip route show default 2>/dev/null | awk '/default/ { print $5; exit }'
}

primary_ip() {
  ip route get 1.1.1.1 2>/dev/null | awk '
    {
      for (i = 1; i <= NF; i++) {
        if ($i == "src") {
          print $(i + 1)
          exit
        }
      }
    }
  '
}

HOST_IFACE="$(primary_interface || true)"
HOST_IP="$(primary_ip || true)"
HOST_SHORTNAME="$(hostname -s 2>/dev/null || hostname)"
MUNIN_PROXY_UPSTREAM="127.0.0.1:8081"

if [[ -v EXCLUDED_SERVICES_OVERRIDE ]]; then
  EXCLUDED_SERVICES="${EXCLUDED_SERVICES_OVERRIDE}"
fi
selection="$(list_target_services "$@")"
mapfile -t target_services <<<"${selection}"

if [[ -v EXCLUDED_SERVICES_OVERRIDE ]]; then
  printf -v quoted_exclusions '%q' "${EXCLUDED_SERVICES}"
  env_set_file "${STACK_ENV_FILE}" EXCLUDED_SERVICES "${quoted_exclusions}"
fi

# 既存DBに対し、起動設定だけを新しいパスワードへ変更しない。
for service_name in "${target_services[@]}"; do
  case "${service_name}" in
    app-wordpress|app-ttrss|app-mirakurun-epgstation)
      secrets_script="$(service_abs_dir "${service_name}")/scripts/init-secrets.py"
      if [[ ! -f "${secrets_script}" ]]; then
        echo "認証情報の初期化に対応したサービス版へ更新してください: ${service_name}" >&2
        exit 1
      fi
      python3 "${secrets_script}"
      ;;
  esac
done

for service_name in "${target_services[@]}"; do
  case "${service_name}" in
    infra-reverse-proxy)
      reverse_proxy_env="$(service_abs_dir "infra-reverse-proxy")/$(service_env_file "infra-reverse-proxy")"
      env_set_file "${reverse_proxy_env}" "DOMAIN" "${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "ROOT_HOST" "${ROOT_HOST}"
      env_set_file "${reverse_proxy_env}" "TTRSS_HOST" "ttrss.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "MUNIN_HOST" "munin.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "TATEGAKI_HOST" "tategaki.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "SYNCTHING_HOST" "syncthing.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "OPENVPN_HOST" "openvpn.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "TRAEFIK_HOST" "traefik.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "EPGREC_HOST" "epgrec.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "EPGSTATION_HOST" "epgstation.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "MIRAKURUN_HOST" "mirakurun.${DOMAIN}"
      env_set_file "${reverse_proxy_env}" "WORDPRESS_UPSTREAM" "127.0.0.1:8080"
      env_set_file "${reverse_proxy_env}" "TTRSS_UPSTREAM" "127.0.0.1:8280"
      env_set_file "${reverse_proxy_env}" "MUNIN_UPSTREAM" "${MUNIN_PROXY_UPSTREAM}"
      env_set_file "${reverse_proxy_env}" "TATEGAKI_UPSTREAM" "127.0.0.1:3000"
      env_set_file "${reverse_proxy_env}" "SYNCTHING_UPSTREAM" "127.0.0.1:8384"
      env_set_file "${reverse_proxy_env}" "OPENVPN_ADMIN_UPSTREAM" "127.0.0.1:943"
      env_set_file "${reverse_proxy_env}" "OPENVPN_CLIENT_UPSTREAM" "127.0.0.1:9443"
      env_set_file "${reverse_proxy_env}" "MIRAKURUN_UPSTREAM" "127.0.0.1:40772"
      env_set_file "${reverse_proxy_env}" "EPGSTATION_UPSTREAM" "127.0.0.1:8888"
      env_set_file "${reverse_proxy_env}" "TLS_CERT_NAME" "${ROOT_HOST}"
      env_set_file "${reverse_proxy_env}" "LETSENCRYPT_EMAIL" "${LETSENCRYPT_EMAIL}"
      env_set_file "${reverse_proxy_env}" "BASIC_AUTH_USER" "${BASIC_AUTH_USER}"
      env_set_if_placeholder "${reverse_proxy_env}" "BASIC_AUTH_PASSWORD" "${BASIC_AUTH_PASSWORD}"
      ;;
    app-wordpress)
      wordpress_env="$(service_abs_dir "app-wordpress")/$(service_env_file "app-wordpress")"
      env_set_if_placeholder_or_default "${wordpress_env}" "WORDPRESS_DB_NAME" "wp-db" "wordpress"
      env_set_if_placeholder_or_default "${wordpress_env}" "WORDPRESS_DB_USER" "wp-db-user" "wordpress"
      env_set_if_placeholder "${wordpress_env}" "WORDPRESS_DB_PASSWORD" "$(random_secret)"
      env_set_if_placeholder "${wordpress_env}" "MYSQL_ROOT_PASSWORD" "$(random_secret)"
      ;;
    app-ttrss)
      ttrss_env="$(service_abs_dir "app-ttrss")/$(service_env_file "app-ttrss")"
      env_set_if_placeholder "${ttrss_env}" "TTRSS_DB_PASS" "$(random_secret)"
      env_set_file "${ttrss_env}" "TTRSS_SELF_URL_PATH" "${PUBLIC_SCHEME}://ttrss.${DOMAIN}/tt-rss/"
      ;;
    infra-munin)
      munin_env="$(service_abs_dir "infra-munin")/$(service_env_file "infra-munin")"
      env_set_file "${munin_env}" "MUNIN_HTTP_PORT" "8081"
      env_set_file "${munin_env}" "MUNIN_NODE_NAME" "${HOST_SHORTNAME}"
      env_set_file "${munin_env}" "MUNIN_NODE_ADDRESS" "host.docker.internal"
      env_set_file "${munin_env}" "MUNIN_ALLOWED_CIDR" "172.16.0.0/12"
      ;;
    app-syncthing)
      syncthing_env="$(service_abs_dir "app-syncthing")/$(service_env_file "app-syncthing")"
      env_set_file "${syncthing_env}" "HOSTNAME" "${HOST_SHORTNAME}"
      ;;
    app-openvpn)
      openvpn_env="$(service_abs_dir "app-openvpn")/$(service_env_file "app-openvpn")"
      if [[ -n "${HOST_IFACE}" ]]; then
        env_set_file "${openvpn_env}" "INTERFACE" "${HOST_IFACE}"
      fi
      if [[ -n "${OPENVPN_ADMIN_PASSWORD}" ]]; then
        env_set_file "${openvpn_env}" "OPENVPN_ADMIN_PASSWORD" "${OPENVPN_ADMIN_PASSWORD}"
      fi
      ;;
    app-mirakurun-epgstation)
      epg_env="$(service_abs_dir "app-mirakurun-epgstation")/$(service_env_file "app-mirakurun-epgstation")"
      env_set_if_placeholder "${epg_env}" "EPG_DB_PASSWORD" "$(random_secret)"
      env_set_if_placeholder "${epg_env}" "EPG_DB_ROOT_PASSWORD" "$(random_secret)"
      ;;
  esac
  apply_unified_overrides_for_service "${service_name}"
  secrets_check="$(service_abs_dir "${service_name}")/scripts/init-secrets.py"
  if [[ -f "${secrets_check}" ]]; then
    python3 "${secrets_check}" --check
  fi
done

cat <<EOF
Configured default env files for:
- domain: ${DOMAIN}
- root host: ${ROOT_HOST}
- public scheme: ${PUBLIC_SCHEME}
- host interface: ${HOST_IFACE:-unknown}
- host ip: ${HOST_IP:-unknown}
- munin upstream: ${MUNIN_PROXY_UPSTREAM}
- basic auth user: ${BASIC_AUTH_USER}
EOF
