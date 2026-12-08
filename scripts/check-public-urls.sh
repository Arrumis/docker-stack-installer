#!/usr/bin/env bash
set +x
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

reverse_proxy_dir="$(service_abs_dir "infra-reverse-proxy")"
reverse_proxy_env="${reverse_proxy_dir}/$(service_env_file "infra-reverse-proxy")"

env_value() {
  local file_path="$1"
  local key="$2"
  local default_value="${3:-}"

  if [[ ! -f "${file_path}" ]]; then
    printf '%s\n' "${default_value}"
    return 0
  fi

  local value
  value="$(
    awk -F '=' -v target="${key}" '
      $0 !~ /^[[:space:]]*#/ && $1 == target {
        sub(/^[^=]*=/, "", $0)
        gsub(/^"|"$/, "", $0)
        print $0
        exit
      }
    ' "${file_path}"
  )"

  if [[ -n "${value}" ]]; then
    printf '%s\n' "${value}"
  else
    printf '%s\n' "${default_value}"
  fi
}

check_url() {
  local label="$1"
  local url="$2"
  local expected_unauthorized="${3:-0}"
  local auth_user="${4:-}"
  local auth_password="${5:-}"
  local curl_args=(
    -sS
    -L
    --max-time 20
    --retry 3
    --retry-delay 2
    --retry-connrefused
    -o /dev/null
    -w '%{http_code}'
  )
  local status
  local auth_header=""

  if [[ -n "${auth_user}" && -n "${auth_password}" ]]; then
    auth_header="$(printf '%s:%s' "${auth_user}" "${auth_password}" | base64 | tr -d '\n')"
  fi

  if [[ -n "${auth_header}" ]]; then
    status="$(printf 'header = "Authorization: Basic %s"\n' "${auth_header}" | curl --config - "${curl_args[@]}" "${url}" || true)"
  else
    status="$(curl "${curl_args[@]}" "${url}" || true)"
  fi

  if [[ "${status}" =~ ^([23][0-9][0-9])$ ]]; then
    echo "OK ${label}: ${url}"
  elif [[ "${expected_unauthorized}" == "1" && -z "${auth_password}" && "${status}" == "401" ]]; then
    echo "OK ${label}: ${url} (401 unauthorized as expected)"
  else
    echo "NG ${label}: ${url} (status=${status:-curl-error})"
    return 1
  fi
}

domain="$(env_value "${reverse_proxy_env}" "DOMAIN" "example.local")"
root_host="$(env_value "${reverse_proxy_env}" "ROOT_HOST" "${domain}")"
ttrss_host="$(env_value "${reverse_proxy_env}" "TTRSS_HOST" "ttrss.${domain}")"
munin_host="$(env_value "${reverse_proxy_env}" "MUNIN_HOST" "munin.${domain}")"
tategaki_host="$(env_value "${reverse_proxy_env}" "TATEGAKI_HOST" "tategaki.${domain}")"
syncthing_host="$(env_value "${reverse_proxy_env}" "SYNCTHING_HOST" "syncthing.${domain}")"
openvpn_host="$(env_value "${reverse_proxy_env}" "OPENVPN_HOST" "openvpn.${domain}")"
traefik_host="$(env_value "${reverse_proxy_env}" "TRAEFIK_HOST" "traefik.${domain}")"
mirakurun_host="$(env_value "${reverse_proxy_env}" "MIRAKURUN_HOST" "mirakurun.${domain}")"
epgrec_host="$(env_value "${reverse_proxy_env}" "EPGREC_HOST" "epgrec.${domain}")"
epgstation_host="$(env_value "${reverse_proxy_env}" "EPGSTATION_HOST" "${epgrec_host}")"
tanaban_host="$(env_value "${reverse_proxy_env}" "TANABAN_HOST" "")"
basic_auth_user="${PUBLIC_CHECK_BASIC_AUTH_USER:-$(env_value "${reverse_proxy_env}" "BASIC_AUTH_USER" "")}"
basic_auth_password="${PUBLIC_CHECK_BASIC_AUTH_PASSWORD:-$(env_value "${reverse_proxy_env}" "BASIC_AUTH_PASSWORD" "")}"

selection="$(list_target_services "$@")"
status=0
for service_name in ${selection}; do
  case "${service_name}" in
    app-wordpress) check_url "wordpress" "https://${root_host}/" || status=1 ;;
    app-ttrss) check_url "ttrss" "https://${ttrss_host}/tt-rss/" || status=1 ;;
    infra-munin) check_url "munin" "https://${munin_host}/" 1 "${basic_auth_user}" "${basic_auth_password}" || status=1 ;;
    app-tanaban)
      if [[ -n "${tanaban_host}" ]]; then
        check_url "tanaban" "https://${tanaban_host}/" 1 || status=1
      fi
      ;;
    app-tategaki) check_url "tategaki" "https://${tategaki_host}/" || status=1 ;;
    app-syncthing) check_url "syncthing" "https://${syncthing_host}/" || status=1 ;;
    app-openvpn) check_url "openvpn" "https://${openvpn_host}/" || status=1 ;;
    infra-reverse-proxy)
      if [[ "${PUBLIC_CHECK_TRAEFIK_DASHBOARD:-false}" == true ]]; then
        check_url "traefik" "https://${traefik_host}/dashboard/" 1 "${basic_auth_user}" "${basic_auth_password}" || status=1
      fi
      ;;
    app-mirakurun-epgstation)
      check_url "mirakurun" "https://${mirakurun_host}/" 1 "${basic_auth_user}" "${basic_auth_password}" || status=1
      check_url "epgrec" "https://${epgrec_host}/" 1 "${basic_auth_user}" "${basic_auth_password}" || status=1
      if [[ "${epgstation_host}" != "${epgrec_host}" ]]; then
        check_url "epgstation" "https://${epgstation_host}/" 1 "${basic_auth_user}" "${basic_auth_password}" || status=1
      fi
      ;;
  esac
done
exit "${status}"
