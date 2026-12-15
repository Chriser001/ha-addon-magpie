# Magpie — Home Assistant Add-on（二进制分离版）

[magpie](https://github.com/yetone/magpie) 的 Home Assistant add-on 封装：本地 AI 网关 + MCP 集中管理。

- **一个网关**：`http://<host>:3425` 同时讲 OpenAI Chat/Responses、Anthropic Messages、Gemini，并转发翻译（流式 / 工具调用 / 推理）。
- **一个 MCP hub**：`http://<host>:3425/mcp/magpie/hub[/<agent>]`，把 Library 里所有 MCP server 归一到一个 Streamable HTTP 端点。
- **二进制分离**：镜像里**不含** magpie 二进制；首次启动从 usemagpie 官方源下载到 `/data/bin/magpie`（SHA-256 校验），之后由 magpie 自己更新（覆盖 `/data/bin/magpie` 并原地 re-exec）。
- **版本节奏可控**：`update_channel` 默认 `stable`（每周一取上周五前发布且满 3 天的最新版），还有 `daily`（每天一个通过测试的版本）和 `every`（每个版本）。

## 选项

| 选项 | 默认 | 说明 |
|---|---|---|
| `update_channel` | `stable` | 更新渠道：`stable` / `daily` / `every`。既决定首次下载哪个版本，也写入 magpie 的 `updateChannel` 设置。 |
| `auto_download` | `true` | magpie 自动检查并下载更新（每天最多一次，紧急修复立即下）。关闭后只手动更新。 |
| `auto_restart` | `false` | 新版本下载好后自动重启到新版本（会短暂重启网关进程）。 |
| `gateway_key` | 空 = 自动生成 | 局域网客户端调用 3425 的 API key（`Authorization: Bearer <key>`）。留空时首次启动生成随机 key 并保存在 `/data/gateway_key.txt`、写入日志；填写后每次启动都会确保名为 `HA clients` 的网关密钥等于该值（改了会自动 rotate）。 |
| `web_key` | 空 = 自动生成 | Web UI 的访问 key（`http://<host>:3430/?k=<web_key>`）。留空时生成并保存在 `/data/web_key.txt`；固定后浏览器登录可保持 400 天。 |
| `public_url` | 空 | 可选，对应 `MAGPIE_PUBLIC_URL`：告诉 magpie 其他机器访问它时用的外部地址，如 `http://192.168.0.155:3425`（网关端口）。留空则 magpie 用容器自己的地址（日志里那种 172.x，对局域网客户端不准，但只影响它打印出来的连接示例/链接）。 |
| `git_mirror` | 空 | 可选，GitHub 镜像前缀，如 `https://gh.gitwarp.top/https://github.com/`。设置后写入 git 系统配置 `url.<mirror>.insteadOf = https://github.com/`，让 git 来源的插件/技能（magpie 调用 `git`）走镜像；留空则清除该改写。本机容器直连 github.com 超时时使用。 |
| `no_accounts` | `false` | 关闭订阅帐号发现/读取（导出 `MAGPIE_NO_ACCOUNTS=1`，只影响本次运行）。默认 `false`：保持开启，插件和配额读取订阅 plan 正常工作。 |

启动后看 add-on 日志最前面的几行即可拿到网关 key 和 Web UI 链接：

```
[wrapper] gateway (OpenAI/Anthropic/Gemini API + MCP hub): http://<host-ip>:3425  key: <gateway_key>
[wrapper] web UI: http://<host-ip>:3430/?k=<web_key>
```

## 端口

| 端口 | 用途 |
|---|---|
| `3425/tcp` | 网关 + MCP hub |
| `3430/tcp` | Web UI（管理 providers / 路由组 / 网关密钥 / Library / 更新设置） |

局域网直连（add-on 端口默认发布在宿主机所有网卡）。Web UI 没有做 HA ingress：magpie 的页面是独立 SPA，不认 ingress 子路径。用日志里的 `?k=` 链接打开即可。

## 数据位置（都在 `/data`，持久化且随 HA 备份）

```
/data/bin/magpie            # 二进制（自更新替换的就是它）
/data/bin/magpie.version    # 首次 bootstrap 时的版本记录（仅参考）
/data/config/magpie/        # settings.json、caller-keys.json、library.json、plugins.yml …
/data/gateway_key.txt       # 自动生成的网关 key
/data/web_key.txt           # 自动生成的 Web key
/data/cache /data/data /data/state /data/home
/data/options.json          # Supervisor 自己的配置，wrapper 只读
```

## 首次启动与更新流程

1. `run.sh` 读 `/data/options.json`，确定 `update_channel`。
2. 若 `/data/bin/magpie` 不存在：请求 `https://usemagpie.ai/api/latest?channel=<channel>`，获得该渠道当前版本、资产 URL 和 SHA-256；下载 `magpie-cli-linux-<arch>` 到 `/data/bin`，校验 SHA-256 后落位。
3. 把 `updateChannel` / `noAutoDownload` / `autoRestart` 对齐到 add-on 选项。
4. 确保网关密钥存在；导出 `MAGPIE_WEB_KEY`；`exec magpie serve --web=0.0.0.0:3430`。
5. 之后每次启动直接复用已有二进制（不会重复下载）。更新由 magpie 自己完成：它下载完整包（相邻版本会自动走官方 `.zst` 补丁，跨版本直接下全包），校验 ed25519 签名 + SHA-256 + SLSA 构建证明，覆盖 `/data/bin/magpie`，然后**原地 re-exec**（容器 PID 1 不变）。
   - 下载的更新默认在下次 add-on 重启时生效；打开 `auto_restart` 后自动重启生效。
   - 想立刻升级：Web UI → 设置 → 关于 → 检查；或设置→关于里选择「仅重启」。
   - 改了 `update_channel` 后重启 add-on：已装的二进制不会重下（版本号变了才会在下次更新时切换）；想立刻换到新渠道的版本，去 Web UI 点检查更新。

## 说明与注意

- **遥测默认关**：镜像里设了 `DO_NOT_TRACK=1`。订阅帐号发现默认开启（`no_accounts: false`，对应 `MAGPIE_NO_ACCOUNTS` 不设置）——插件和配额读取订阅 plan 需要它；要关闭可在选项里打开 `no_accounts`。
- **Library 的运行环境**：镜像带 node 24（npm/npx）+ uv/uvx + python3 shim（Python 3.14 由 uv 首次使用时下载到 `/data`），与官方镜像一致，Library 里基于 npx / uvx 的 MCP server 可直接启动。
- **git**：镜像带 Debian 的 `git`（apt `--no-install-recommends`，约 +52MB）——magpie 安装 git 仓库形式的插件/技能时会直接调用 `git` 命令（BusyBox 没有 git applet，替代不了）。纯 npx/npm 插件不需要它，但装上后 `git` 来源的插件/技能可用。
- **网络**：首次拉二进制和以后自更新都走 `usemagpie.ai`（国内比 GitHub 快很多，失败时官方会自动回退 GitHub），无需代理。
- **更新渠道延迟**：`stable` 是「每周取 3 天前的最新版」，可能比最新版落后数天；`daily` 是前一天的最后版本；`every` 是每次发版（上游发版非常频繁，可能一天多次）。
- **安全**：add-on 端口发布在局域网，任何拿到 gateway key 的客户端都能用网关；请自行决定是否暴露到公网（建议只在内网/VPN/Tailscale 使用）。
- **许可**：magpie 本体 MIT（yetone/magpie），本 add-on 封装 MIT。

## 卸载/回滚

- 卸载 add-on 不会删除 `/data` 下 add-on 的数据；在 HA 的 add-on 页面里选择「重置为默认」或删除 add-on 数据才会清掉二进制和配置。
- 回滚到旧版本：把 add-on 的 `update_channel` 改回之前的渠道并重启，然后在 Web UI 里让 magpie 重新检查更新；或直接在 `/data/bin/magpie` 里替换为对应版本的 `magpie-cli-linux-<arch>`（需 chmod +x）。
