# Agent2API fnOS 包装器

给飞牛私有云（fnOS）做的 Agent2API 原生安装包：安装时不打包程序本体，而是安装时从 [Agent2API 官网](https://agent2api.dev/downloads) 的 CDN 下载官方 Linux 无界面服务端包（`agent2api-server-linux-amd64.tar.gz`），校验 SHA-256 后解包运行。

> 仅供自用（第三方未签名 fpk），请勿将端口暴露到公网。

## 做了什么

- **应用名 `Agent2API`**：与原来第三方 Agent2API 应用同名，数据目录同样是 `/vol1/@appdata/Agent2API`。卸载旧应用时选「保留数据」，再装本应用即可直接沿用原有账号、密码、网关密钥、插件和数据库，无需重新配置。
- **非 root**：`config/privilege` 用 `run-as: package`，服务和生命周期脚本都以专用用户 `Agent2API` 运行。
- **不设底层代理**：不向进程注入 `http_proxy`/`HTTPS_PROXY`，出网代理完全由面板内的「网络代理 / 更新设置」管理。
- **浏览器新窗口打开**：桌面入口 `type: url` + `protocol: http`，点图标用浏览器新窗口打开 Web 面板（`http://NAS地址:3065/`），不是飞牛桌面内嵌窗口。
- **安装时下载**：`install_callback` 读官方版本清单 `https://cdn.agent2api.dev/agent2api/feeds/updates/releases.json`，取最新稳定版的 Linux 服务端包与 `.sha256`，校验通过后只解包 `agent2api-server` 与 `ui/`；下载失败或校验失败不会留下半成品。
- **升级**：`upgrade_callback` 重新下载最新版，停服务 → 替换程序与界面 → 重启，数据目录原样保留。面板内「软件更新」只下载安装包不会原地升级，所以升级方式就是重新导入新版 fpk（升级安装）一次。
- **卸载**：向导里可选「保留数据」或「删除所有数据」；保留数据时重新安装即可恢复。
- **守护**：`cmd/main` 是守护循环，进程异常退出 3 秒后自动重启；启动后轮询 `/health` 确认就绪才报成功。

## 目录结构

```
Agent2API/
  manifest                应用清单（appname=Agent2API, version=1.0.0）
  config/privilege        run-as=package
  config/resource         {}
  app/lib/common.sh       公共函数：下载/校验/解包、设置读写
  app/ui/config           桌面入口（type=url, protocol=http, port=${wizard_port}）
  cmd/main                start/stop/status 守护循环
  cmd/install_callback    下载并安装最新官方服务端包
  cmd/upgrade_callback    重新下载最新版替换程序（保留数据）
  cmd/config_callback     改端口后重启
  cmd/uninstall_init      停服务 + 按选择删除或保留数据
  wizard/                 install / upgrade / config / uninstall 向导
```

## 构建

```bash
./build.sh     # 生成 dist/Agent2API-<version>.fpk 和 .sha256（自动下载 fnpack）
```

## 安装 / 升级

1. 卸载飞牛应用中心里的第三方 Agent2API，**选择「保留数据」**。
2. 应用中心 → 手动安装 → 选择 `dist/Agent2API-<version>.fpk`（端口默认 3065，与原应用一致）。
3. 安装完成后点桌面图标，浏览器会新开窗口打开面板，用原来的管理员账号登录。
4. 以后要升级：等本仓库发布新 fpk，重新手动安装一次（会走升级流程，保留全部数据）。

## 数据位置

- 程序：`/vol1/@appcenter/Agent2API/server/`（`agent2api-server` + `ui/`）
- 数据：`/vol1/@appdata/Agent2API/`（`agent2api.db`、`account.key`、`plugins/`、`runtimes/`、`wasm-cache/`）
- 日志：`/vol1/@appdata/Agent2API/app.log`
- 环境变量：`AGENT2API_HOST=0.0.0.0`、`AGENT2API_PROXY_PORT=<端口>`、`AGENT2API_PROXY_HOME=<数据目录>`、`AGENT2API_UI_DIR=<ui目录>`、`AGENT2API_CAPTCHA_ENABLED=0`（内网使用，关闭面板登录人机验证）
