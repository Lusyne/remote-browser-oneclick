# remote-browser-oneclick

Ubuntu VPS 上的按需远程浏览器：**Firefox + 无头 Sway + wayvnc + noVNC**。
复用已有 HTTPS Nginx 站点，通过网页手动操作浏览器，适合偶尔登录和授权。

```text
你的浏览器 → HTTPS + Basic Auth → Nginx /browser/
                                → 127.0.0.1:6080 websockify
                                → 127.0.0.1:5900 wayvnc → Sway → Firefox
```

默认关闭、不设置开机自启。用完显式 `stop`，关闭网页不会自动停止服务。
首版是**同机回环模式**，不包含 WireGuard、多机中转或自动空闲检测。

## 要求

- Ubuntu 22.04 / 24.04、systemd、root/sudo、Python 3、curl、tar、flock。
- 已有运行正常的 Nginx、域名和有效 HTTPS 证书。本工具不申请证书、不新增公网监听或防火墙规则。
- 指定站点文件必须有唯一的 `server_name` 精确匹配、`listen ... ssl` 的 server 块；支持 xui-cf 的 `127.0.0.1:8443 ssl http2` 后端。
- `/browser/`、本机 5900/6080 未被其他业务使用。
- 建议至少 1 GB **可用内存**。2 GB 总内存且已有其他服务时仅适合单标签短时使用；4 GB 总内存更宽裕。

Ubuntu 22.04 已实机验证；24.04 尚需更多实机验证。Firefox 使用 Mozilla 官方 APT 仓库，安装时核对其签名密钥指纹，不禁用浏览器沙箱。

## 安装管理脚本

仓库公开，无需 GitHub 账号、令牌或 SSH 密钥。在 VPS 上执行：

```bash
bash -c 'set -e; f=$(mktemp); trap "rm -f \"$f\"" EXIT; curl -fsSL https://raw.githubusercontent.com/Lusyne/remote-browser-oneclick/main/install.sh -o "$f"; sudo bash "$f"; sudo remote-browser'
```

这条命令下载安装管理脚本并打开中文菜单。首次选择 **1. 安装 / 重新配置**，按提示填写现有 HTTPS 域名和 Nginx 站点文件路径；安装完成后选择 **2. 启动浏览器**。脚本不会自动创建域名或签发证书。

### 本地安装（可选）

```bash
gh repo clone Lusyne/remote-browser-oneclick
cd remote-browser-oneclick
sudo bash install.sh --local
```

也可以在自己电脑克隆后，把目录上传到 VPS，再执行 `sudo bash install.sh --local`。
安装器仅复制代码白名单，不复制 `.git`、凭据、浏览器资料或本地环境文件。

如需固定版本，可先下载对应提交/标签的 `install.sh`，再设置 `RB_GITHUB_REF` 为同一提交/标签后执行。默认跟随 `main`；安装器验证 HTTPS 下载和归档路径，但不提供独立发布签名。

私有 fork 仍可设置 `RB_GITHUB_REPO`，并通过 `RB_GITHUB_TOKEN_FILE` 或 `GH_TOKEN` / `GITHUB_TOKEN` 提供只读令牌；本仓库不需要这些配置。

## 部署浏览器

```bash
sudo remote-browser install \
  --domain browser.example.com \
  --nginx-site /etc/nginx/sites-enabled/browser.example.com
```

不传参数时交互输入；已有配置时沿用。安装完成保持关闭。安装/重新配置会停止本工具的桌面，因此请先结束正在进行的登录操作。

工具只在目标 HTTPS server 中增加：

```nginx
include /etc/nginx/snippets/remote-browser.conf;
```

现有 HTTP 跳转、订阅、WebSocket 等其他路径不改。修改前备份站点及本工具的片段，`nginx -t` 或 reload 失败会恢复配置。已有的默认 `remote-browser` 手动部署可接管：保留用户、Firefox profile 和 Basic Auth 密码。

## 日常使用

```bash
sudo remote-browser         # 中文菜单
sudo remote-browser start   # 启动并检查服务、Firefox、HTTP 和 VNC
sudo remote-browser info    # 显示地址和凭据，请勿把输出贴到聊天或 issue
sudo remote-browser stop    # 关闭整个桌面和网关，释放内存
sudo remote-browser status
```

打开 `info` 显示的 HTTPS 地址，输入 Basic Auth 账号密码。默认用户名为 `browser`，密码随机生成。网页不再要求 VNC 密码，因为 VNC 仅接受本机连接、外部访问统一经过 Nginx 认证。

Firefox 的 Cookie、历史、登录资料保存在 `/home/remote-browser/firefox-profile`，关闭后保留；默认启动空白页，不主动恢复上次标签。网页访问的出口由 VPS 路由决定，不是访问 noVNC 的电脑出口。

### 资源与开机行为

- 桌面 `MemoryHigh=500M`、`MemoryMax=600M`、`CPUQuota=100%`、`TasksMax=256`；网关另限 100 MB。
- 不生成 `[Install]` 开机启动目标。新部署重启服务器后需要手动 start。
- 复杂网页可能超过内存限制而退出；限制不是“必定能流畅运行”的保证。
- 可用 `systemctl edit remote-browser` 设置资源 drop-in，调整后停止再启动。若放宽限制，应先核对整机余量。

## 升级与反代修复

```bash
sudo remote-browser upgrade
```

升级只更新 `/opt/remote-browser/sh` 的管理代码，旧代码另存于同级 `backup-*`；不会自动重启桌面、修改 profile 或重设密码。需要应用新的服务模板时再执行 `install`。

如果 xui-cf 或其他工具重新生成了站点配置，可能覆盖上述 include。启动检查会提示，此时执行：

```bash
sudo remote-browser repair-nginx
```

## 卸载

```bash
sudo remote-browser uninstall
```

输入 `yes` 后停止服务、移除本工具的 systemd 单元和 Nginx include/片段。不回滚整个站点文件，避免覆盖后来添加的其他业务。
**保留**浏览器用户、profile、认证文件、管理脚本、Firefox 等软件包以及 Mozilla 软件源；不会清理其他项目的依赖。
要重新部署到不同域名，先卸载，另行移走 `/etc/remote-browser/config.env` 后再 install。

## 路径与排障

| 路径 | 用途 |
| --- | --- |
| `/opt/remote-browser/sh` | 管理脚本与模板 |
| `/etc/remote-browser/config.env` | 域名、Nginx 站点路径，0600 |
| `/etc/remote-browser/credentials.txt` | 新安装的明文连接凭据，0600 |
| `/etc/nginx/remote-browser.htpasswd` | Basic Auth 密码哈希，root:www-data 0640 |
| `/etc/remote-browser/nginx-backup.*` | 修改前的 Nginx 配置备份 |
| `/home/remote-browser/firefox-profile` | 私有浏览器资料 |

```bash
sudo journalctl -u remote-browser -u remote-browser-web -n 80 --no-pager
sudo nginx -t
sudo ss -lntp | grep -E ':(5900|6080) '
```

运行时只能看到 `127.0.0.1:5900` 和 `127.0.0.1:6080`；停止后这两个监听消失。匿名访问 `/browser/` 应返回 401，认证后桌面未启动时返回 502 是正常的。
无头 Sway 的 `drmGetDevices2` / `No DRM backend` 日志可能出现；实际启动检查依赖 Firefox 和 VNC 是否可用。

这个桌面能访问其用户有权访问的内容。不要关闭 Firefox 沙箱、暴露 5900/6080、共享访问密码或把登录资料提交到 Git。OAuth、支付、身份验证由使用者本人操作；需要摄像头的流程不保证兼容。

## 开发验证

```bash
bash -n install.sh remote-browser.sh
shellcheck install.sh remote-browser.sh
python3 -B -m unittest discover -s tests -v
git diff --check
```

测试覆盖 TLS 站点精确匹配、重复安装、Nginx 校验/重载失败回滚、保留其他路径与已有密码、启动失败清理，以及仅回环监听和不自启契约。
`tests/install-smoke.sh` 只能在一次性 Docker 容器内运行，验证首次/重复安装、私有下载凭据处理和拒绝不安全归档；CI 也会执行，禁止在宿主机直接运行。
