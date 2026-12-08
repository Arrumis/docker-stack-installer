#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
STACK_ENV_FILE="${STACK_ENV_FILE:-${REPO_ROOT}/stack.env.local}"
UNIFIED_ENV_FILE="${UNIFIED_ENV_FILE:-${REPO_ROOT}/stack.service.env.local}"
SERVICES_FILE="${SERVICES_FILE:-${REPO_ROOT}/repos/services.tsv}"
LEGACY_SERVICES_FILE="${LEGACY_SERVICES_FILE:-${REPO_ROOT}/repos/legacy-services.local.tsv}"

if [[ -f "${STACK_ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${STACK_ENV_FILE}"
  set +a
fi

if [[ -f "${UNIFIED_ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${UNIFIED_ENV_FILE}"
  set +a
fi

STACK_ROOT="${STACK_ROOT:-$(cd "${REPO_ROOT}/.." && pwd)}"
STACK_GITHUB_OWNER="${STACK_GITHUB_OWNER:-your-github-user}"
CLONE_PROTOCOL="${CLONE_PROTOCOL:-https}"
EXCLUDED_SERVICES="${EXCLUDED_SERVICES-$(<"${REPO_ROOT}/repos/default-excluded-services.txt")}"

normalize_stack_path() {
  local path_value="$1"

  case "${path_value}" in
    "~")
      printf '%s\n' "${HOME}"
      ;;
    "~/"*)
      printf '%s/%s\n' "${HOME}" "${path_value#\~/}"
      ;;
    */~/*)
      printf '%s\n' "${path_value//\/~\//\/}"
      ;;
    *)
      printf '%s\n' "${path_value}"
      ;;
  esac
}

env_get_file() {
  local file_path="$1"
  local key="$2"

  if [[ ! -f "${file_path}" ]]; then
    return 1
  fi

  awk -F '=' -v target="${key}" '
    $0 !~ /^[[:space:]]*#/ && $1 == target {
      sub(/^[^=]*=/, "", $0)
      print $0
      exit
    }
  ' "${file_path}"
}

env_set_file() {
  local file_path="$1"
  local key="$2"
  local value="$3"
  local replacement

  umask 077
  if [[ ! -f "${file_path}" ]]; then
    touch "${file_path}"
  fi

  if grep -qE "^${key}=" "${file_path}"; then
    replacement="${value//\\/\\\\}"
    replacement="${replacement//&/\\&}"
    replacement="${replacement//|/\\|}"
    sed -i "s|^${key}=.*|${key}=${replacement}|" "${file_path}"
  else
    printf '%s=%s\n' "${key}" "${value}" >>"${file_path}"
  fi
  chmod 600 "${file_path}"
}

service_env_prefix() {
  local service_name="$1"
  printf '%s\n' "${service_name}" | tr '[:lower:]-' '[:upper:]_'
}

service_default_data_subdir() {
  local service_name="$1"
  case "${service_name}" in
    app-wordpress) printf 'wp\n' ;;
    app-ttrss) printf 'ttrss\n' ;;
    app-tategaki) printf 'tategaki\n' ;;
    app-syncthing) printf 'sync\n' ;;
    app-openvpn) printf 'openvpn\n' ;;
    app-mirakurun-epgstation) printf '.\n' ;;
    infra-reverse-proxy) printf 'reverse-proxy\n' ;;
    infra-fail2ban) printf 'fail2ban\n' ;;
    infra-munin) printf 'munin\n' ;;
    *) printf '%s\n' "${service_name}" ;;
  esac
}

join_data_root() {
  local root="$1"
  local subdir="$2"

  case "${subdir}" in
    ""|".")
      if [[ "${root}" == "/" ]]; then
        printf '/\n'
      else
        printf '%s\n' "${root%/}"
      fi
      ;;
    *)
      if [[ "${root}" == "/" ]]; then
        printf '/%s\n' "${subdir#/}"
      else
        printf '%s/%s\n' "${root%/}" "${subdir#/}"
      fi
      ;;
  esac
}

select_epg_layout_root() {
  local service_root="$1"

  if [[ -d "${service_root}/mirakurun/conf" || -d "${service_root}/epgstation/config" ]]; then
    printf '%s\n' "${service_root}"
    return 0
  fi

  if [[ -d "${service_root}/mirakurun-epgstation/mirakurun" || -d "${service_root}/mirakurun-epgstation/epgstation" ]]; then
    printf '%s/mirakurun-epgstation\n' "${service_root}"
    return 0
  fi

  printf '%s\n' "${service_root}"
}

select_epg_db_dir() {
  local service_root="$1"
  local layout_root="$2"
  local candidate

  # 現行の稼働実績に合わせ、EPGStation DB は mirakurun/mira_sql を第一候補にする。
  # 古い ./mariadb が残っている環境では、存在チェックだけで mariadb を選ぶと
  # 録画ファイルより古い DB を参照して一覧が途中で止まるため、後方互換候補へ回す。
  for candidate in \
    "${layout_root}/mirakurun/mira_sql" \
    "${service_root}/mirakurun/mira_sql" \
    "${service_root}/mirakurun-epgstation/mirakurun/mira_sql" \
    "${service_root}/mariadb" \
    "${service_root}/mirakurun-epgstation/mariadb" \
    "${layout_root}/mariadb"
  do
    if [[ -d "${candidate}/mysql" && -d "${candidate}/epgstation" ]]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done

  printf '%s/mirakurun/mira_sql\n' "${layout_root}"
}

apply_unified_global_layout_for_service() {
  local service_name="$1"
  local service_dir
  local env_file
  local domain
  local root_host
  local public_scheme
  local letsencrypt_email
  local timezone
  local puid
  local pgid
  local basic_auth_user
  local basic_auth_password
  local basic_auth_exempt_source_ranges
  local proxy_network_name
  local proxy_log_dir
  local discord_webhook_url
  local discord_notify_container
  local discord_notify_state_dir
  local discord_notify_log_file

  [[ -f "${UNIFIED_ENV_FILE}" ]] || return 0

  service_dir="$(service_abs_dir "${service_name}")"
  env_file="$(service_env_file "${service_name}")"
  [[ -n "${env_file}" ]] || return 0
  [[ -f "${service_dir}/${env_file}" ]] || return 0

  domain="${GLOBAL__DOMAIN:-}"
  root_host="${GLOBAL__ROOT_HOST:-${domain}}"
  public_scheme="${GLOBAL__PUBLIC_SCHEME:-https}"
  letsencrypt_email="${GLOBAL__LETSENCRYPT_EMAIL:-}"
  timezone="${GLOBAL__TZ:-}"
  puid="${GLOBAL__PUID:-}"
  pgid="${GLOBAL__PGID:-}"
  basic_auth_user="${GLOBAL__BASIC_AUTH_USER:-}"
  basic_auth_password="${GLOBAL__BASIC_AUTH_PASSWORD:-}"
  basic_auth_exempt_source_ranges="${GLOBAL__BASIC_AUTH_EXEMPT_SOURCE_RANGES:-}"
  proxy_network_name="${GLOBAL__PROXY_NETWORK_NAME:-}"
  proxy_log_dir="${GLOBAL__PROXY_LOG_DIR:-}"
  discord_webhook_url="${GLOBAL__DISCORD_WEBHOOK_URL:-}"
  discord_notify_container="${GLOBAL__DISCORD_NOTIFY_CONTAINER:-}"
  discord_notify_state_dir="${GLOBAL__DISCORD_NOTIFY_STATE_DIR:-}"
  discord_notify_log_file="${GLOBAL__DISCORD_NOTIFY_LOG_FILE:-}"

  if [[ -z "${letsencrypt_email}" && -n "${domain}" ]]; then
    letsencrypt_email="admin@${domain}"
  fi

  case "${service_name}" in
    infra-reverse-proxy)
      if [[ -n "${domain}" ]]; then
        env_set_file "${service_dir}/${env_file}" "DOMAIN" "${domain}"
        env_set_file "${service_dir}/${env_file}" "ROOT_HOST" "${root_host}"
        env_set_file "${service_dir}/${env_file}" "TTRSS_HOST" "ttrss.${domain}"
        env_set_file "${service_dir}/${env_file}" "MUNIN_HOST" "munin.${domain}"
        env_set_file "${service_dir}/${env_file}" "TATEGAKI_HOST" "tategaki.${domain}"
        env_set_file "${service_dir}/${env_file}" "SYNCTHING_HOST" "syncthing.${domain}"
        env_set_file "${service_dir}/${env_file}" "OPENVPN_HOST" "openvpn.${domain}"
        env_set_file "${service_dir}/${env_file}" "TRAEFIK_HOST" "traefik.${domain}"
        env_set_file "${service_dir}/${env_file}" "MIRAKURUN_HOST" "mirakurun.${domain}"
        env_set_file "${service_dir}/${env_file}" "EPGREC_HOST" "epgrec.${domain}"
        env_set_file "${service_dir}/${env_file}" "EPGSTATION_HOST" "epgstation.${domain}"
      fi
      if [[ -n "${letsencrypt_email}" ]]; then
        env_set_file "${service_dir}/${env_file}" "LETSENCRYPT_EMAIL" "${letsencrypt_email}"
      fi
      if [[ -n "${basic_auth_user}" ]]; then
        env_set_file "${service_dir}/${env_file}" "BASIC_AUTH_USER" "${basic_auth_user}"
      fi
      if [[ -n "${basic_auth_password}" ]]; then
        env_set_file "${service_dir}/${env_file}" "BASIC_AUTH_PASSWORD" "${basic_auth_password}"
      fi
      if [[ -n "${basic_auth_exempt_source_ranges}" ]]; then
        env_set_file "${service_dir}/${env_file}" "BASIC_AUTH_EXEMPT_SOURCE_RANGES" "${basic_auth_exempt_source_ranges}"
      fi
      if [[ -n "${timezone}" ]]; then
        env_set_file "${service_dir}/${env_file}" "TZ" "${timezone}"
      fi
      if [[ -n "${proxy_network_name}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PROXY_NETWORK_NAME" "${proxy_network_name}"
      fi
      ;;
    app-ttrss)
      if [[ -n "${domain}" ]]; then
        env_set_file "${service_dir}/${env_file}" "TTRSS_SELF_URL_PATH" "${public_scheme}://ttrss.${domain}/tt-rss/"
      fi
      if [[ -n "${puid}" ]]; then
        env_set_file "${service_dir}/${env_file}" "OWNER_UID" "${puid}"
      fi
      if [[ -n "${pgid}" ]]; then
        env_set_file "${service_dir}/${env_file}" "OWNER_GID" "${pgid}"
      fi
      if [[ -n "${timezone}" ]]; then
        env_set_file "${service_dir}/${env_file}" "TZ" "${timezone}"
      fi
      if [[ -n "${proxy_network_name}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PROXY_NETWORK_NAME" "${proxy_network_name}"
      fi
      ;;
    app-syncthing|app-openvpn)
      if [[ -n "${puid}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PUID" "${puid}"
      fi
      if [[ -n "${pgid}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PGID" "${pgid}"
      fi
      if [[ -n "${timezone}" ]]; then
        env_set_file "${service_dir}/${env_file}" "TZ" "${timezone}"
      fi
      if [[ -n "${proxy_network_name}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PROXY_NETWORK_NAME" "${proxy_network_name}"
      fi
      ;;
    app-mirakurun-epgstation)
      if [[ -n "${domain}" ]]; then
        env_set_file "${service_dir}/${env_file}" "MIRAKURUN_HOSTNAME" "mirakurun.${domain}"
      fi
      if [[ -n "${puid}" ]]; then
        env_set_file "${service_dir}/${env_file}" "EPGSTATION_UID" "${puid}"
      fi
      if [[ -n "${pgid}" ]]; then
        env_set_file "${service_dir}/${env_file}" "EPGSTATION_GID" "${pgid}"
      fi
      if [[ -n "${timezone}" ]]; then
        env_set_file "${service_dir}/${env_file}" "TZ" "${timezone}"
      fi
      if [[ -n "${proxy_network_name}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PROXY_NETWORK_NAME" "${proxy_network_name}"
      fi
      ;;
    infra-fail2ban)
      if [[ -n "${timezone}" ]]; then
        env_set_file "${service_dir}/${env_file}" "TZ" "${timezone}"
      fi
      if [[ -n "${proxy_log_dir}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PROXY_LOG_DIR" "${proxy_log_dir}"
      fi
      if [[ -n "${discord_webhook_url}" ]]; then
        env_set_file "${service_dir}/${env_file}" "DISCORD_WEBHOOK_URL" "${discord_webhook_url}"
      fi
      if [[ -n "${discord_notify_container}" ]]; then
        env_set_file "${service_dir}/${env_file}" "DISCORD_NOTIFY_CONTAINER" "${discord_notify_container}"
      fi
      if [[ -n "${discord_notify_state_dir}" ]]; then
        env_set_file "${service_dir}/${env_file}" "DISCORD_NOTIFY_STATE_DIR" "${discord_notify_state_dir}"
      fi
      if [[ -n "${discord_notify_log_file}" ]]; then
        env_set_file "${service_dir}/${env_file}" "DISCORD_NOTIFY_LOG_FILE" "${discord_notify_log_file}"
      fi
      ;;
    infra-munin|app-tategaki|app-wordpress)
      if [[ -n "${timezone}" ]]; then
        env_set_file "${service_dir}/${env_file}" "TZ" "${timezone}"
      fi
      if [[ -n "${proxy_network_name}" ]]; then
        env_set_file "${service_dir}/${env_file}" "PROXY_NETWORK_NAME" "${proxy_network_name}"
      fi
      ;;
  esac
}

apply_unified_data_layout_for_service() {
  local service_name="$1"
  local service_dir
  local env_file
  local prefix
  local data_root
  local recorded_root
  local data_subdir_var
  local recorded_subdir_var
  local data_subdir
  local recorded_subdir
  local service_root
  local epg_layout_root

  [[ -f "${UNIFIED_ENV_FILE}" ]] || return 0

  data_root="$(normalize_stack_path "${GLOBAL__HOST_DATA_ROOT:-}")"
  recorded_root="$(normalize_stack_path "${GLOBAL__RECORDED_ROOT:-}")"
  [[ -n "${data_root}" || -n "${recorded_root}" ]] || return 0

  service_dir="$(service_abs_dir "${service_name}")"
  env_file="$(service_env_file "${service_name}")"
  [[ -n "${env_file}" ]] || return 0
  [[ -f "${service_dir}/${env_file}" ]] || return 0

  prefix="$(service_env_prefix "${service_name}")__"
  data_subdir_var="${prefix}DATA_SUBDIR"
  recorded_subdir_var="${prefix}RECORDED_SUBDIR"
  data_subdir="${!data_subdir_var:-$(service_default_data_subdir "${service_name}")}"
  recorded_subdir="${!recorded_subdir_var:-${data_subdir}}"

  if [[ -n "${data_root}" ]]; then
    service_root="$(join_data_root "${data_root}" "${data_subdir}")"
    case "${service_name}" in
      app-wordpress)
        env_set_file "${service_dir}/${env_file}" "HOST_DATA_DIR" "${service_root}"
        env_set_file "${service_dir}/${env_file}" "WORDPRESS_HTML_DIR" "${service_root}/html"
        env_set_file "${service_dir}/${env_file}" "WORDPRESS_DB_DIR" "${service_root}/db_data"
        ;;
      app-ttrss)
        env_set_file "${service_dir}/${env_file}" "HOST_DATA_DIR" "${service_root}"
        env_set_file "${service_dir}/${env_file}" "TTRSS_DB_DIR" "${service_root}/ttrss_db"
        env_set_file "${service_dir}/${env_file}" "TTRSS_APP_DIR" "${service_root}/ttrss_app"
        env_set_file "${service_dir}/${env_file}" "TTRSS_CONFIG_DIR" "${service_root}/config.d"
        ;;
      app-tategaki)
        env_set_file "${service_dir}/${env_file}" "HOST_DATA_DIR" "${service_root}"
        env_set_file "${service_dir}/${env_file}" "TATEGAKI_DATA_DIR" "${service_root}"
        ;;
      app-syncthing)
        env_set_file "${service_dir}/${env_file}" "HOST_DATA_DIR" "${service_root}"
        env_set_file "${service_dir}/${env_file}" "SYNCTHING_CONFIG_DIR" "${service_root}/config"
        env_set_file "${service_dir}/${env_file}" "SYNCTHING_STORAGE_DIR" "${service_root}/data"
        ;;
      app-openvpn)
        env_set_file "${service_dir}/${env_file}" "HOST_DATA_DIR" "${service_root}"
        env_set_file "${service_dir}/${env_file}" "OPENVPN_CONFIG_DIR" "${service_root}"
        ;;
      app-mirakurun-epgstation)
        epg_layout_root="$(select_epg_layout_root "${service_root}")"
        env_set_file "${service_dir}/${env_file}" "HOST_DATA_DIR" "${epg_layout_root}"
        env_set_file "${service_dir}/${env_file}" "MIRAKURUN_CONFIG_DIR" "${epg_layout_root}/mirakurun/conf"
        env_set_file "${service_dir}/${env_file}" "MIRAKURUN_DATA_DIR" "${epg_layout_root}/mirakurun/data"
        env_set_file "${service_dir}/${env_file}" "EPG_DB_DIR" "$(select_epg_db_dir "${service_root}" "${epg_layout_root}")"
        env_set_file "${service_dir}/${env_file}" "EPGSTATION_CONFIG_DIR" "${epg_layout_root}/epgstation/config"
        env_set_file "${service_dir}/${env_file}" "EPGSTATION_DATA_DIR" "${epg_layout_root}/epgstation/data"
        env_set_file "${service_dir}/${env_file}" "EPGSTATION_THUMBNAIL_DIR" "${epg_layout_root}/epgstation/thumbnail"
        env_set_file "${service_dir}/${env_file}" "EPGSTATION_LOGS_DIR" "${epg_layout_root}/epgstation/logs"
        ;;
    esac
  fi

  if [[ -n "${recorded_root}" && "${service_name}" == "app-mirakurun-epgstation" ]]; then
    env_set_file "${service_dir}/${env_file}" "RECORDED_DIR" "$(join_data_root "${recorded_root}" "${recorded_subdir}")"
  fi
}

apply_unified_overrides_for_service() {
  local service_name="$1"
  local service_dir
  local env_file
  local prefix
  local var_name
  local key
  local value

  [[ -f "${UNIFIED_ENV_FILE}" ]] || return 0

  service_dir="$(service_abs_dir "${service_name}")"
  env_file="$(service_env_file "${service_name}")"

  [[ -n "${env_file}" ]] || return 0
  [[ -f "${service_dir}/${env_file}" ]] || return 0

  apply_unified_global_layout_for_service "${service_name}"
  apply_unified_data_layout_for_service "${service_name}"

  prefix="$(service_env_prefix "${service_name}")__"

  while IFS= read -r var_name; do
    key="${var_name#${prefix}}"
    case "${key}" in
      DATA_SUBDIR|RECORDED_SUBDIR|COMPOSE_OVERRIDE)
        continue
        ;;
    esac
    value="${!var_name}"
    env_set_file "${service_dir}/${env_file}" "${key}" "${value}"
  done < <(compgen -A variable "${prefix}" || true)
}

load_services() {
  grep -v '^[[:space:]]*#' "${SERVICES_FILE}" | grep -v '^[[:space:]]*$'
}

service_exists() {
  local service_name="$1"
  load_services | awk -F '\t' -v svc="${service_name}" '$1 == svc { found=1 } END { exit(found ? 0 : 1) }'
}

list_default_services() {
  if [[ -n "${SERVICES:-}" ]]; then
    local -a defaults
    read -r -a defaults <<<"${SERVICES//$'\n'/ }"
    printf '%s\n' "${defaults[@]}"
  else
    load_services | awk -F '\t' '$7 == "" { print $1 }'
  fi
}

is_excluded_service() {
  local service_name="$1"
  local excluded

  for excluded in ${EXCLUDED_SERVICES:-}; do
    if [[ "${excluded}" == "${service_name}" ]]; then
      return 0
    fi
  done

  return 1
}

filter_excluded_services() {
  local service_name

  while IFS= read -r service_name; do
    [[ -z "${service_name}" ]] && continue
    if is_excluded_service "${service_name}"; then
      continue
    fi
    printf '%s\n' "${service_name}"
  done
}

resolve_service_row() {
  local service_name="$1"
  load_services | awk -F '\t' -v svc="${service_name}" '$1 == svc { print $0 }'
}

service_repo_dir() {
  local service_name="$1"
  resolve_service_row "${service_name}" | awk -F '\t' '{ print $2 }'
}

service_env_file() {
  local service_name="$1"
  resolve_service_row "${service_name}" | awk -F '\t' '{ print $3 }'
}

service_compose_override_file() {
  local service_name="$1"
  local override_file
  local override_key
  local service_dir
  local detected_profile

  override_key="$(service_env_prefix "${service_name}")__COMPOSE_OVERRIDE"
  if [[ -n "${!override_key:-}" ]]; then
    override_file="${!override_key}"
  else
    override_file="$(resolve_service_row "${service_name}" | awk -F '\t' '{ print $4 }')"
  fi
  [[ "${override_file}" != none ]] || return 0

  if [[ "${service_name}" == "app-mirakurun-epgstation" && "${override_file}" == "auto" ]]; then
    service_dir="$(service_abs_dir "${service_name}")"
    detected_profile="${APP_MIRAKURUN_EPGSTATION__TUNER_HARDWARE_PROFILE:-auto}"
    if [[ "${detected_profile}" == auto ]]; then
      detected_profile=unknown
      if [[ -x "${service_dir}/scripts/detect-tuner-hardware.sh" ]]; then
        detected_profile="$("${service_dir}/scripts/detect-tuner-hardware.sh" 2>/dev/null)" || detected_profile=unknown
      fi
    fi

    case "${detected_profile}" in
      pxw3u4)
        printf 'compose.hardware.pxw3u4.example.yaml\n'
        ;;
      dvb|pt3|unknown|*)
        printf 'compose.hardware.example.yaml\n'
        ;;
    esac
    return 0
  fi

  printf '%s\n' "${override_file}"
}

service_compose_override_path() {
  local service_name="$1"
  local override_file
  local service_dir

  override_file="$(service_compose_override_file "${service_name}")"
  [[ -n "${override_file}" ]] || return 0

  service_dir="$(service_abs_dir "${service_name}")"

  case "${override_file}" in
    /*)
      if [[ -f "${override_file}" ]]; then
        printf '%s\n' "${override_file}"
        return
      fi
      ;;
    *)
      # app-mirakurun-epgstation のハードウェア追加設定はサービス用リポジトリ側にある。
      # 親リポジトリで実行時互換を吸収する追加設定は REPO_ROOT 側に置く。
      if [[ -f "${service_dir}/${override_file}" ]]; then
        printf '%s\n' "${service_dir}/${override_file}"
        return
      elif [[ -f "${REPO_ROOT}/${override_file}" ]]; then
        printf '%s\n' "${REPO_ROOT}/${override_file}"
        return
      fi
      ;;
  esac
  printf '追加Composeファイルが見つかりません (%s): %s\n' "${service_name}" "${override_file}" >&2
  return 1
}

service_legacy_compose_file() {
  local service_name="$1"
  if [[ -f "${LEGACY_SERVICES_FILE}" ]]; then
    awk -F '\t' -v svc="${service_name}" '$1 == svc { print $2 }' "${LEGACY_SERVICES_FILE}"
    return 0
  fi

  resolve_service_row "${service_name}" | awk -F '\t' '{ print $5 }'
}

service_abs_dir() {
  local service_name="$1"
  local repo_dir
  repo_dir="$(service_repo_dir "${service_name}")"
  printf '%s/%s\n' "${STACK_ROOT}" "${repo_dir}"
}

service_compose_file() {
  local service_name="$1"
  printf '%s/compose.yaml\n' "$(service_abs_dir "${service_name}")"
}

service_compose_args() {
  local service_name="$1"
  local service_dir env_file compose_override_path local_override

  service_dir="$(service_abs_dir "${service_name}")"
  env_file="$(service_env_file "${service_name}")"
  compose_override_path="$(service_compose_override_path "${service_name}")" || return 1

  printf -- "-f\n%s\n" "${service_dir}/compose.yaml"
  if [[ -n "${compose_override_path}" ]]; then
    printf -- "-f\n%s\n" "${compose_override_path}"
  fi
  local_override="${service_dir}/compose.override.yaml"
  if [[ -f "${local_override}" && ! "${local_override}" -ef "${compose_override_path}" ]]; then
    printf -- "-f\n%s\n" "${local_override}"
  fi
  if [[ -n "${env_file}" && -f "${service_dir}/${env_file}" ]]; then
    printf -- "--env-file\n%s\n" "${service_dir}/${env_file}"
  fi
}

legacy_compose_args() {
  local service_name="$1"
  local legacy_compose

  legacy_compose="$(service_legacy_compose_file "${service_name}")"
  if [[ -z "${legacy_compose}" || ! -f "${legacy_compose}" ]]; then
    return 1
  fi

  printf -- "-f\n%s\n" "${legacy_compose}"
}

run_new_compose() {
  local service_name="$1"
  shift
  local args service_dir
  local -a compose_args
  service_dir="$(service_abs_dir "${service_name}")"
  if [[ "${1:-}" == "up" || "${1:-}" == "create" || "${1:-}" == "run" ]]; then
    if [[ "${service_name}" == app-imagegen ]] && ! findmnt --mountpoint /mnt/llm-models >/dev/null; then
      echo '画像生成用の /mnt/llm-models がマウントされていません。' >&2
      return 1
    fi
    apply_unified_overrides_for_service "${service_name}" || return 1
    local secrets_check="${service_dir}/scripts/init-secrets.py"
    if [[ -f "${secrets_check}" ]]; then
      python3 "${secrets_check}" --check || return 1
    fi
  fi
  args="$(service_compose_args "${service_name}")" || return 1
  mapfile -t compose_args <<<"${args}"
  (cd "${service_dir}" && docker compose "${compose_args[@]}" "$@")
}

run_legacy_compose() {
  local service_name="$1"
  shift
  mapfile -t compose_args < <(legacy_compose_args "${service_name}")
  docker compose "${compose_args[@]}" "$@"
}

service_is_local() {
  resolve_service_row "$1" | awk -F '\t' '$7 == "local" { found=1 } END { exit(found ? 0 : 1) }'
}

service_repo_url() {
  local service_name="$1"
  local repo_name
  repo_name="$(resolve_service_row "${service_name}" | awk -F '\t' '{ print ($6 == "" ? $2 : $6) }')"

  case "${CLONE_PROTOCOL}" in
    ssh)
      printf 'git@github.com:%s/%s.git\n' "${STACK_GITHUB_OWNER}" "${repo_name}"
      ;;
    https)
      printf 'https://github.com/%s/%s.git\n' "${STACK_GITHUB_OWNER}" "${repo_name}"
      ;;
    *)
      echo "Unsupported CLONE_PROTOCOL: ${CLONE_PROTOCOL}" >&2
      return 1
      ;;
  esac
}

validate_service_names() {
  local service
  for service in "$@"; do
    if ! service_exists "${service}"; then
      printf '不明なサービス名: %s\n' "${service}" >&2
      return 1
    fi
  done
}

list_target_services() {
  local -a excluded=() defaults=()
  local selection
  if [[ "$#" -gt 0 ]]; then
    validate_service_names "$@" || return 1
    printf '%s\n' "$@"
    return
  fi

  read -r -a excluded <<<"${EXCLUDED_SERVICES//$'\n'/ }"
  local configured_services="${SERVICES:-}"
  read -r -a defaults <<<"${configured_services//$'\n'/ }"
  validate_service_names "${excluded[@]}" "${defaults[@]}" || return 1
  selection="$(list_default_services | filter_excluded_services)" || return 1
  if [[ -z "${selection}" ]]; then
    echo "対象サービスがありません。" >&2
    return 1
  fi
  printf '%s\n' "${selection}"
}
