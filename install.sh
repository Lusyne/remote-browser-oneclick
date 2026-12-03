#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

REPO="${RB_GITHUB_REPO:-wzh195879702/remote-browser-oneclick}"
REF="${RB_GITHUB_REF:-main}"
TARGET=/opt/remote-browser/sh

main() (
  [ "$EUID" -eq 0 ] || { echo '请使用 sudo bash install.sh [--local]' >&2; exit 1; }
  local mode="${1:-remote}" temp src parent
  case "$mode" in remote|--local) ;; *) echo '用法: bash install.sh [--local]' >&2; exit 1 ;; esac
  [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$REF" =~ ^[A-Za-z0-9._-]+$ ]] || { echo '无效仓库或分支/标签' >&2; exit 1; }
  exec 9>/var/lock/remote-browser-install.lock
  flock -n 9 || { echo '另一个安装进程正在运行' >&2; exit 1; }
  parent="$(dirname "$TARGET")"
  install -d -m 755 "$parent"
  temp="$(mktemp -d "$parent/.stage.XXXXXX")"
  trap 'rm -rf -- "$temp"' EXIT
  if [ "$mode" = --local ]; then
    src="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
  else
    local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
    if [ -n "${RB_GITHUB_TOKEN_FILE:-}" ]; then token="$(cat "$RB_GITHUB_TOKEN_FILE")"; fi
    local -a auth=()
    if [ -n "$token" ]; then
      [[ "$token" != *$'\n'* && "$token" != *$'\r'* ]] || { echo '无效令牌格式' >&2; exit 1; }
      printf 'Authorization: Bearer %s\n' "$token" >"$temp/headers"
      auth=(--header "@$temp/headers")
    fi
    unset token GH_TOKEN GITHUB_TOKEN
    curl --fail --silent --show-error --location --proto '=https' --connect-timeout 20 --max-time 120 \
      "${auth[@]}" "https://api.github.com/repos/$REPO/tarball/$REF" -o "$temp/repo.tar.gz"
    mkdir "$temp/unpack"
    # Only GitHub's authenticated archive is consumed. Reject unsafe members.
    python3 - "$temp/repo.tar.gz" "$temp/unpack" <<'PY'
import sys, tarfile
from pathlib import PurePosixPath
with tarfile.open(sys.argv[1]) as archive:
    for member in archive.getmembers():
        path = PurePosixPath(member.name)
        if path.is_absolute() or '..' in path.parts or not (member.isfile() or member.isdir()):
            raise SystemExit('归档包含不安全路径或链接')
    archive.extractall(sys.argv[2])
PY
    local -a roots=("$temp/unpack"/*)
    [ "${#roots[@]}" -eq 1 ] || { echo '归档根目录无效' >&2; exit 1; }
    src="${roots[0]}"
  fi
  mkdir "$temp/sh"
  # Allowlist: never copy .git, credentials, browser profiles, or local state.
  local file
  for file in install.sh remote-browser.sh README.md src templates; do
    [ -e "$src/$file" ] || { echo "程序包缺少 $file" >&2; exit 1; }
    cp -R "$src/$file" "$temp/sh/"
  done
  bash -n "$temp/sh/install.sh" "$temp/sh/remote-browser.sh"
  chmod -R u=rwX,go=rX "$temp/sh"
  chmod 755 "$temp/sh/install.sh" "$temp/sh/remote-browser.sh"
  chown -R root:root "$temp/sh"
  local backup=''
  if [ -e "$TARGET" ]; then
    backup="$parent/backup-$(date +%Y%m%d%H%M%S)-$$"
    mv "$TARGET" "$backup"
  fi
  if ! mv "$temp/sh" "$TARGET"; then
    [ -z "$backup" ] || mv "$backup" "$TARGET"
    exit 1
  fi
  if [ -f /usr/local/bin/remote-browser ]; then cp -p /usr/local/bin/remote-browser "$parent/previous-command"; fi
  printf '#!/usr/bin/env bash\nexec /opt/remote-browser/sh/remote-browser.sh "$@"\n' > /usr/local/bin/remote-browser
  chmod 755 /usr/local/bin/remote-browser
  echo '管理脚本已安装。运行 sudo remote-browser 打开菜单。'
  echo '首次部署请执行 install；升级代码不自动修改运行中的桌面。'
)

if [[ "${BASH_SOURCE[0]}" = "$0" ]]; then main "$@"; fi
