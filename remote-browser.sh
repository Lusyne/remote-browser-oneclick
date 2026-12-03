#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR=/etc/remote-browser
CONFIG_FILE="$STATE_DIR/config.env"
NGINX_DIR=/etc/nginx
PROFILE_HOME=/home/remote-browser
UNIT_DIR=/etc/systemd/system
SERVICE_USER=remote-browser

die() { printf '[错误] %s\n' "$*" >&2; exit 1; }
info() { printf '[信息] %s\n' "$*"; }
need_root() { [ "$EUID" -eq 0 ] || die '请使用 sudo remote-browser'; }
load_config() {
  [ -f "$CONFIG_FILE" ] || die '尚未配置，请先执行 install'
  # Only root can write this file.
  # shellcheck source=/dev/null
  . "$CONFIG_FILE"
}
url() { printf 'https://%s/browser/vnc.html?autoconnect=true&resize=scale&path=browser/websockify\n' "$DOMAIN"; }

check_platform() {
  # shellcheck source=/dev/null
  . /etc/os-release
  if [ "$ID" != ubuntu ] || [[ "$VERSION_ID" != 22.04 && "$VERSION_ID" != 24.04 ]]; then
    die '首版支持 Ubuntu 22.04 / 24.04'
  fi
  command -v systemctl >/dev/null || die '需要 systemd'
  command -v nginx >/dev/null || die '请先配置 Nginx、域名和有效 HTTPS 证书'
  nginx -t || die '现有 Nginx 配置不通过，未安装'
}

configure() {
  DOMAIN='' NGINX_SITE=''
  local old_domain='' old_site=''
  if [ -f "$CONFIG_FILE" ]; then
    load_config
    old_domain="$DOMAIN"; old_site="$NGINX_SITE"
  fi
  while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || die "参数缺少值：$1"
    case "$1" in
      --domain) DOMAIN="$2" ;;
      --nginx-site) NGINX_SITE="$2" ;;
      *) die "未知选项：$1" ;;
    esac
    shift 2
  done
  if [ -z "$DOMAIN" ]; then read -r -p '现有 HTTPS 域名（不含协议）: ' DOMAIN; fi
  if [ -z "$NGINX_SITE" ]; then read -r -p '现有 Nginx 站点配置绝对路径: ' NGINX_SITE; fi
  [[ "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && "$DOMAIN" == *.* ]] || die '无效域名'
  [[ "$NGINX_SITE" = /* && -f "$NGINX_SITE" ]] || die '站点配置必须是存在的绝对文件路径'
  NGINX_SITE="$(readlink -f -- "$NGINX_SITE")"
  install -d -m 700 "$STATE_DIR"
  if [ -f "$CONFIG_FILE" ]; then
    if [ "$old_domain" != "$DOMAIN" ] || [ "$old_site" != "$NGINX_SITE" ]; then
      die '已有部署不支持直接迁移站点；请先 uninstall（保留数据），再重新安装'
    fi
  fi
  # Validate without changing the site before installing packages.
  python3 - "$SCRIPT_DIR" "$NGINX_SITE" "$DOMAIN" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, str(Path(sys.argv[1]) / 'src'))
from nginx_site import edit
edit(Path(sys.argv[2]).read_text(), sys.argv[3])
PY
  { printf 'DOMAIN=%q\n' "$DOMAIN"; printf 'NGINX_SITE=%q\n' "$NGINX_SITE"; } >"$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE"
}

install_packages() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y sway wayvnc novnc websockify dbus-x11 apache2-utils fonts-noto-cjk curl gnupg ca-certificates python3
  # Mozilla's native package avoids Ubuntu's Firefox snap transition package.
  local key
  key="$(mktemp)"
  curl --fail --silent --show-error --location --proto '=https' --max-time 60 \
    https://packages.mozilla.org/apt/repo-signing-key.gpg -o "$key" || { rm -f "$key"; die '下载 Mozilla 签名密钥失败'; }
  if ! gpg --show-keys --with-colons "$key" 2>/dev/null | grep -q '^fpr:::::::::35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3:'; then
    rm -f "$key"; die 'Mozilla 签名密钥指纹不匹配，停止安装'
  fi
  install -d -m 755 /etc/apt/keyrings
  install -m 644 "$key" /etc/apt/keyrings/packages.mozilla.org.asc
  rm -f "$key"
  printf 'deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main\n' >/etc/apt/sources.list.d/mozilla.list
  printf 'Package: firefox*\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' >/etc/apt/preferences.d/mozilla
  chmod 644 /etc/apt/sources.list.d/mozilla.list /etc/apt/preferences.d/mozilla
  apt-get update
  apt-get install -y firefox
}

install_desktop() {
  if getent passwd "$SERVICE_USER" >/dev/null; then
    [ "$(getent passwd "$SERVICE_USER" | cut -d: -f6)" = "$PROFILE_HOME" ] || die 'remote-browser 用户的主目录冲突'
    [ "$(id -u "$SERVICE_USER")" -ne 0 ] || die '桌面用户不能是 root'
  else
    useradd --create-home --shell /usr/sbin/nologin "$SERVICE_USER"
  fi
  install -d -m 700 -o "$SERVICE_USER" -g "$SERVICE_USER" "$PROFILE_HOME/.config/sway" "$PROFILE_HOME/firefox-profile"
  install -m 600 -o "$SERVICE_USER" -g "$SERVICE_USER" "$SCRIPT_DIR/templates/sway.conf" "$PROFILE_HOME/.config/sway/config"
  # Never overwrite the user's browser preferences on upgrade.
  if [ ! -f "$PROFILE_HOME/firefox-profile/user.js" ]; then
    install -m 600 -o "$SERVICE_USER" -g "$SERVICE_USER" "$SCRIPT_DIR/templates/user.js" "$PROFILE_HOME/firefox-profile/user.js"
  fi
  install -m 644 "$SCRIPT_DIR/templates/remote-browser.service" "$UNIT_DIR/remote-browser.service"
  install -m 644 "$SCRIPT_DIR/templates/remote-browser-web.service" "$UNIT_DIR/remote-browser-web.service"
  systemctl daemon-reload
}

ensure_credentials() {
  # Adopt the manual deployment without changing its existing password.
  if [ -s "$NGINX_DIR/remote-browser.htpasswd" ]; then
    info '保留已有 Basic Auth 密码'
    return
  fi
  python3 - "$NGINX_DIR/remote-browser.htpasswd" "$STATE_DIR/credentials.txt" <<'PY'
import grp, os, secrets, subprocess, sys
from pathlib import Path
password = secrets.token_urlsafe(24)
hashed = subprocess.run(['openssl', 'passwd', '-6', '-stdin'], input=password+'\n',
                        capture_output=True, text=True, check=True).stdout.strip()
auth = Path(sys.argv[1]); auth.write_text('browser:'+hashed+'\n')
os.chmod(auth, 0o640); os.chown(auth, 0, grp.getgrnam('www-data').gr_gid)
secret = Path(sys.argv[2]); secret.write_text('Username: browser\nPassword: '+password+'\n')
os.chmod(secret, 0o600)
PY
}

rollback_nginx() {
  local code="$1" backup="$2" i=0 file
  shift 2
  if [ "$code" -ne 0 ]; then
    for file in "$@"; do
      if [ -f "$backup/$i" ]; then cp -p "$backup/$i" "$file"; else rm -f "$file"; fi
      i=$((i + 1))
    done
    if nginx -t; then systemctl reload nginx || true; fi
    printf 'Nginx 修改失败，已恢复原配置；备份：%s\n' "$backup" >&2
  fi
}

configure_nginx() (
  # Transaction: restore files on validation/reload failure. No full-file rollback
  # during uninstall, because other services may have edited the site since.
  local backup file
  backup="$(mktemp -d "$STATE_DIR/nginx-backup.XXXXXX")"
  local files=("$NGINX_SITE" "$NGINX_DIR/snippets/remote-browser.conf" "$NGINX_DIR/conf.d/remote-browser-map.conf")
  for file in "${!files[@]}"; do
    if [ -f "${files[$file]}" ]; then cp -p "${files[$file]}" "$backup/$file"; fi
  done
  trap 'rollback_nginx "$?" "$backup" "${files[@]}"' EXIT
  if [ "${1:-install}" = remove ]; then
    python3 "$SCRIPT_DIR/src/nginx_site.py" "$NGINX_SITE" "$DOMAIN" remove
    rm -f "$NGINX_DIR/snippets/remote-browser.conf" "$NGINX_DIR/conf.d/remote-browser-map.conf"
  else
    install -d -m 755 "$NGINX_DIR/snippets"
    install -m 644 "$SCRIPT_DIR/templates/nginx-location.conf" "$NGINX_DIR/snippets/remote-browser.conf"
    install -m 644 "$SCRIPT_DIR/templates/nginx-map.conf" "$NGINX_DIR/conf.d/remote-browser-map.conf"
    python3 "$SCRIPT_DIR/src/nginx_site.py" "$NGINX_SITE" "$DOMAIN"
  fi
  nginx -t
  systemctl reload nginx
)

install_all() {
  need_root
  check_platform
  command -v python3 >/dev/null || die '请先 apt-get install python3'
  configure "$@"
  install_packages
  stop_desktop
  if ss -H -lnt | awk '{print $4}' | grep -Eq ':(5900|6080)$'; then
    die '5900 或 6080 已被其他服务占用，未覆盖监听'
  fi
  install_desktop
  ensure_credentials
  configure_nginx
  info '安装完成；桌面保持关闭，不设置开机自启。执行 sudo remote-browser start 启动。'
  info "连接信息：sudo remote-browser info；配置：$CONFIG_FILE"
}

stop_desktop() {
  local unit
  for unit in remote-browser.service remote-browser-web.service; do
    if [ -f "$UNIT_DIR/$unit" ]; then systemctl stop "$unit"; fi
  done
}

start_desktop() {
  need_root; load_config
  [ -f "$UNIT_DIR/remote-browser.service" ] || die '服务尚未安装'
  # Detect an include overwritten by tools such as xui-cf before starting.
  grep -Fq 'include /etc/nginx/snippets/remote-browser.conf;' "$NGINX_SITE" || die '站点反代 include 丢失，请执行 repair-nginx'
  nginx -t
  systemctl start remote-browser.service
  local _attempt
  for _attempt in $(seq 1 15); do
    if systemctl is-active --quiet remote-browser.service &&
       systemctl is-active --quiet remote-browser-web.service &&
       curl -fsS --max-time 2 http://127.0.0.1:6080/vnc.html >/dev/null &&
       pgrep -u "$SERVICE_USER" -x firefox >/dev/null &&
       python3 -c 'import socket; s=socket.create_connection(("127.0.0.1",5900),2); assert s.recv(12).startswith(b"RFB "); s.close()' 2>/dev/null; then
      url; return 0
    fi
    sleep 1
  done
  stop_desktop
  die '桌面启动检查失败，已停止；用 journalctl -u remote-browser -u remote-browser-web 查看日志'
}

show_info() {
  need_root; load_config
  url
  if [ -f "$STATE_DIR/credentials.txt" ]; then cat "$STATE_DIR/credentials.txt"
  elif [ -f /root/remote-browser-connection.txt ]; then
    sed -n '/^Username: /p; /^Password: /p' /root/remote-browser-connection.txt
  else info '使用既有 Basic Auth 凭据；脚本没有保存明文副本。'; fi
  info '浏览器资料保存在 /home/remote-browser/firefox-profile，用完执行 stop。'
}

uninstall_all() {
  need_root; load_config
  local answer
  read -r -p '卸载服务与反代（保留用户、登录资料、凭据和依赖）？输入 yes: ' answer
  [ "$answer" = yes ] || return 0
  stop_desktop
  configure_nginx remove
  rm -f "$UNIT_DIR/remote-browser.service" "$UNIT_DIR/remote-browser-web.service"
  systemctl daemon-reload
  info '已卸载服务。资料、凭据、软件包和管理脚本均保留，可重新 install。'
}

menu() {
  local choice
  while true; do
    printf '\n远程浏览器管理\n  1. 安装 / 重新配置\n  2. 启动浏览器\n  3. 关闭浏览器\n  4. 查看状态\n  5. 查看连接信息（含密码）\n  6. 修复 Nginx 反代\n  7. 升级管理脚本\n  8. 卸载服务（保留资料）\n  0. 退出\n请选择: '
    read -r choice || return 0
    case "$choice" in
      1) install_all ;;
      2) start_desktop ;;
      3) stop_desktop ;;
      4) systemctl --no-pager status remote-browser remote-browser-web || true ;;
      5) show_info ;;
      6) load_config; configure_nginx ;;
      7) bash "$SCRIPT_DIR/install.sh" ;;
      8) uninstall_all ;;
      0) return 0 ;;
      *) info '无效选择' ;;
    esac
  done
}

main() {
  need_root
  local cmd="${1:-menu}"
  [ "$#" -eq 0 ] || shift
  case "$cmd" in
    menu) menu ;;
    install) install_all "$@" ;;
    start) start_desktop ;;
    stop) stop_desktop ;;
    status) systemctl --no-pager status remote-browser remote-browser-web ;;
    info) show_info ;;
    repair-nginx) load_config; configure_nginx ;;
    upgrade) bash "$SCRIPT_DIR/install.sh" ;;
    uninstall) uninstall_all ;;
    help|-h|--help) echo 'sudo remote-browser [menu|install --domain DOMAIN --nginx-site FILE|start|stop|status|info|repair-nginx|upgrade|uninstall]' ;;
    *) die '未知命令；运行 remote-browser help' ;;
  esac
}
if [[ "${BASH_SOURCE[0]}" = "$0" ]]; then main "$@"; fi
