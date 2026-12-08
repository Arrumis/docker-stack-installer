#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

mkdir -p "${STACK_ROOT}"

git_with_auth() {
  if [[ "${CLONE_PROTOCOL}" == https ]] && command -v gh >/dev/null && gh auth status --hostname github.com >/dev/null 2>&1; then
    git -c 'credential.https://github.com.helper=' \
        -c 'credential.https://github.com.helper=!gh auth git-credential' "$@"
  else
    git "$@"
  fi
}

clone_repo() {
  local service_name="$1"
  local service_dir="$2"
  local repo_url
  repo_url="$(service_repo_url "${service_name}")"

  if ! git_with_auth clone "${repo_url}" "${service_dir}"; then
    echo "取得に失敗しました。取得方式と、非公開リポジトリのアクセス権を確認してください: ${service_name}" >&2
    return 1
  fi
}

update_repo() {
  local service_dir="$1"
  git_with_auth -C "${service_dir}" pull --ff-only
}

selection="$(list_target_services "$@")"

while IFS= read -r service_name; do
  service_dir="$(service_abs_dir "${service_name}")"

  if service_is_local "${service_name}"; then
    if [[ ! -f "${service_dir}/compose.yaml" ]]; then
      echo "ローカルサービスの Compose ファイルを配置してください: ${service_name}" >&2
      exit 1
    fi
    echo "ローカル配置を使用: ${service_name}"
    continue
  fi
  if [[ ! -e "${service_dir}/.git" ]]; then
    echo "== cloning ${service_name} =="
    clone_repo "${service_name}" "${service_dir}"
    continue
  fi

  echo "== updating ${service_name} =="
  update_repo "${service_dir}"
done <<<"${selection}"
