#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

RUN_BOOTSTRAP=1
RUN_INIT_ENV=1
RUN_DOCTOR=1
RUN_LAYOUT_CHECK=1
BUILD_IMAGES=1
PLAN_ONLY=0

usage() {
  cat <<'EOF'
使い方: ./scripts/install-full-stack.sh [オプション] [サービス名 ...]

オプション:
  --skip-bootstrap   関連リポジトリの取得または更新を行いません
  --skip-init-env    設定ファイルの初期化を省略します
  --skip-doctor      ホストとDockerの確認を省略します
  --skip-check       サービスの配置確認を省略します
  --no-build         イメージのビルドを省略します
  --plan             対象サービスと実行予定を表示します
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-bootstrap)
      RUN_BOOTSTRAP=0
      shift
      ;;
    --skip-init-env)
      RUN_INIT_ENV=0
      shift
      ;;
    --skip-doctor)
      RUN_DOCTOR=0
      shift
      ;;
    --skip-check)
      RUN_LAYOUT_CHECK=0
      shift
      ;;
    --plan)
      PLAN_ONLY=1
      shift
      ;;
    --no-build)
      BUILD_IMAGES=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      break
      ;;
  esac
done

selection="$(list_target_services "$@")"
mapfile -t target_services <<<"${selection}"

if [[ "${PLAN_ONLY}" -eq 1 ]]; then
  printf '対象サービス\n'
  for service_name in "${target_services[@]}"; do
    if service_is_local "${service_name}"; then
      printf '  %s（ローカル配置）\n' "${service_name}"
    else
      printf '  %s\n' "${service_name}"
    fi
  done
  printf 'リポジトリ取得・更新=%s 初期設定=%s 環境確認=%s 配置確認=%s ビルド=%s\n' \
    "${RUN_BOOTSTRAP}" "${RUN_INIT_ENV}" "${RUN_DOCTOR}" "${RUN_LAYOUT_CHECK}" "${BUILD_IMAGES}"
  printf '公開方式=%s 自動HTTPS=%s\n' "${PUBLIC_ACCESS_MODE:-direct}" "${AUTO_ENABLE_HTTPS:-1}"
  exit 0
fi

run_service_script_if_present() {
  local service_name="$1"
  local script_rel_path="$2"
  local service_dir

  service_dir="$(service_abs_dir "${service_name}")"
  if [[ -x "${service_dir}/${script_rel_path}" ]]; then
    echo "== init ${service_name}: ${script_rel_path} =="
    (
      cd "${service_dir}"
      "./${script_rel_path}"
    )
  fi
}

run_sudo_if_needed() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
    return 0
  fi

  sudo "$@"
}

setup_openvpn_host_kernel() {
  local modules_file="/etc/modules-load.d/openvpn-as.conf"
  local tmp_file
  local module
  local modules=(
    tun
    ip_tables
    iptable_filter
    ip6_tables
    ip6table_filter
  )

  if ! command -v modprobe >/dev/null 2>&1; then
    echo "WARN app-openvpn: modprobe が無いためカーネルモジュール確認をスキップします"
    return 0
  fi

  echo "== prepare app-openvpn: kernel modules =="
  echo "OpenVPN AS が iptables/tun を使えるよう、必要なカーネルモジュールを確認します。"

  for module in "${modules[@]}"; do
    if run_sudo_if_needed modprobe "${module}"; then
      echo "OK module: ${module}"
    else
      echo "WARN module: ${module} をロードできませんでした"
    fi
  done

  tmp_file="$(mktemp)"
  {
    echo "# docker-stack-installer: OpenVPN AS が再起動後も iptables/tun を使うための設定です。"
    for module in "${modules[@]}"; do
      echo "${module}"
    done
  } >"${tmp_file}"
  run_sudo_if_needed install -m 0644 "${tmp_file}" "${modules_file}"
  rm -f "${tmp_file}"
  echo "OK modules-load: ${modules_file}"
}

repair_mirakurun_config_permissions() {
  local service_name="app-mirakurun-epgstation"
  local service_dir
  local env_file
  local config_dir
  local current_uid
  local current_gid
  local entries=()
  local path
  local needs_repair=0
  local did_repair=0

  service_dir="$(service_abs_dir "${service_name}")"
  env_file="$(service_env_file "${service_name}")"

  [[ -n "${env_file}" && -f "${service_dir}/${env_file}" ]] || return 0

  apply_unified_overrides_for_service "${service_name}"

  config_dir="$(env_get_file "${service_dir}/${env_file}" "MIRAKURUN_CONFIG_DIR" 2>/dev/null || true)"
  config_dir="${config_dir:-}"
  [[ -n "${config_dir}" && -d "${config_dir}" ]] || return 0

  # 旧HDDから引き継いだ Mirakurun 設定が root:root 0600 のままだと、
  # init-data-dirs.sh が server.yml を grep/更新できずに止まる。
  # 録画データや他サービスには触れず、Mirakurun の conf 直下だけを補正する。
  current_uid="$(id -u)"
  current_gid="$(id -g)"

  if [[ ! -r "${config_dir}" || ! -w "${config_dir}" || ! -x "${config_dir}" ]]; then
    echo "== repair app-mirakurun-epgstation: Mirakurun 設定権限 =="
    echo "Mirakurun 設定ディレクトリを init-data-dirs.sh が読めるように補正します: ${config_dir}"
    run_sudo_if_needed chown "${current_uid}:${current_gid}" "${config_dir}"
    run_sudo_if_needed chmod u+rwx "${config_dir}"
    did_repair=1
  fi

  while IFS= read -r -d '' path; do
    entries+=("${path}")
    if [[ ! -r "${path}" || ! -w "${path}" ]]; then
      needs_repair=1
    fi
  done < <(find "${config_dir}" -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) -print0)

  [[ "${needs_repair}" -eq 1 ]] || return 0

  if [[ "${did_repair}" -eq 0 ]]; then
    echo "== repair app-mirakurun-epgstation: Mirakurun 設定権限 =="
    echo "Mirakurun 設定ファイルを init-data-dirs.sh が読めるように補正します: ${config_dir}"
  fi

  if [[ "${#entries[@]}" -gt 0 ]]; then
    run_sudo_if_needed chown "${current_uid}:${current_gid}" "${entries[@]}"
    run_sudo_if_needed chmod u+rw "${entries[@]}"
  fi
}

setup_munin_host_node() {
  local service_name="infra-munin"
  local service_dir
  local env_file
  local docker_cidr

  service_dir="$(service_abs_dir "${service_name}")"
  env_file="$(service_env_file "${service_name}")"

  if [[ ! -x "${service_dir}/scripts/setup-host-munin-node.sh" ]]; then
    return 0
  fi

  docker_cidr="$(
    env_get_file "${service_dir}/${env_file}" "MUNIN_ALLOWED_CIDR" 2>/dev/null || true
  )"
  docker_cidr="${docker_cidr:-172.16.0.0/12}"

  echo "== init infra-munin: scripts/setup-host-munin-node.sh =="
  (
    cd "${service_dir}"
    ./scripts/setup-host-munin-node.sh 127.0.0.1 "${docker_cidr}"
  )
}

preinstall_service() {
  local service_name="$1"
  case "${service_name}" in
    infra-reverse-proxy)
      run_service_script_if_present "${service_name}" "scripts/init-layout.sh"
      run_service_script_if_present "${service_name}" "scripts/create-network.sh"
      ;;
    infra-fail2ban)
      run_service_script_if_present "${service_name}" "scripts/init-runtime.sh"
      ;;
    infra-munin)
      run_service_script_if_present "${service_name}" "scripts/init-layout.sh"
      setup_munin_host_node
      ;;
    app-wordpress|app-ttrss|app-syncthing|app-openvpn|app-tategaki|app-mirakurun-epgstation)
      if [[ "${service_name}" == "app-mirakurun-epgstation" ]]; then
        run_service_script_if_present "${service_name}" "scripts/prepare-host.sh"
        repair_mirakurun_config_permissions
      fi
      if [[ "${service_name}" == "app-openvpn" ]]; then
        setup_openvpn_host_kernel
      fi
      run_service_script_if_present "${service_name}" "scripts/init-data-dirs.sh"
      ;;
  esac
}

postinstall_service() {
  local service_name="$1"
  local service_dir
  local env_file
  local openvpn_admin_password

  case "${service_name}" in
    app-openvpn)
      service_dir="$(service_abs_dir "${service_name}")"
      env_file="$(service_env_file "${service_name}")"
      openvpn_admin_password="$(env_get_file "${service_dir}/${env_file}" "OPENVPN_ADMIN_PASSWORD" 2>/dev/null || true)"
      case "${openvpn_admin_password}" in
        ""|change-me)
          echo "SKIP app-openvpn: OPENVPN_ADMIN_PASSWORD が未指定のため admin パスワード変更は行いません"
          ;;
        *)
          run_service_script_if_present "${service_name}" "scripts/set-admin-password.sh"
          ;;
      esac
      ;;
    app-ttrss)
      run_service_script_if_present "${service_name}" "scripts/capture-admin-password.sh"
      ;;
  esac
}

if [[ "${RUN_BOOTSTRAP}" -eq 1 ]]; then
  "${SCRIPT_DIR}/bootstrap-repos.sh" "${target_services[@]}"
fi

if [[ "${RUN_INIT_ENV}" -eq 1 ]]; then
  "${SCRIPT_DIR}/init-env-files.sh" "${target_services[@]}"
fi

if [[ "${RUN_DOCTOR}" -eq 1 ]]; then
  "${SCRIPT_DIR}/doctor.sh" "${target_services[@]}"
fi

if [[ "${RUN_LAYOUT_CHECK}" -eq 1 ]]; then
  "${SCRIPT_DIR}/check-layout.sh" "${target_services[@]}"
fi

for service_name in "${target_services[@]}"; do
  case "${service_name}" in
    infra-cloudflared|app-tanaban|app-imagegen|app-recorded-samba)
      service_dir="$(service_abs_dir "${service_name}")"
      env_file="$(service_env_file "${service_name}")"
      if [[ ! -f "${service_dir}/${env_file}" ]] || ! run_new_compose "${service_name}" config --quiet >/dev/null 2>&1; then
        echo "起動設定が不足しています: ${service_name}。対象サービスの README に沿って認証情報を設定してください。" >&2
        exit 1
      fi
      ;;
  esac
done

for service_name in "${target_services[@]}"; do
  service_dir="$(service_abs_dir "${service_name}")"
  if [[ ! -d "${service_dir}" ]]; then
    echo "SKIP ${service_name}: リポジトリディレクトリが見つかりません: ${service_dir}"
    continue
  fi

  preinstall_service "${service_name}"

  echo "== starting ${service_name} =="
  compose_up_args=(up -d)
  if [[ "${BUILD_IMAGES}" -eq 1 ]]; then
    compose_up_args+=(--build)
  fi
  if [[ "${service_name}" == app-tanaban ]]; then
    compose_up_args+=(--wait)
  fi
  run_new_compose "${service_name}" "${compose_up_args[@]}"

  postinstall_service "${service_name}"
done

"${SCRIPT_DIR}/enable-https-if-possible.sh" "${target_services[@]}"

echo "Full stack install finished for: ${target_services[*]}"
