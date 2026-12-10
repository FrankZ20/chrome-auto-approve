# ChromeAutoApprove

macOS 轻量菜单栏小工具：在你使用 `chrome-devtools-mcp --autoConnect`（或 Playwright / Puppeteer）连接本机 Chrome 时，自动批准 Chrome 弹出的「要允许远程调试吗？ / Allow remote debugging?」确认框，省去反复切窗口手动点「允许」。

## 工作原理与安全边界

1. **基于官方 macOS Accessibility API（`AXUIElement`）**：不篡改 Chrome 二进制、不修改 Chrome 内部状态、不绕过 macOS TCC；需要在系统设置中由你显式授予本应用「辅助功能」权限。
2. **严禁穿透网页 DOM（防网页钓鱼误点）**：遍历 Chrome 原生窗口与 Sheet 时硬编码跳过 `AXWebArea`、`AXMenuBar`、`AXTabGroup`、`AXToolbar`，绝不会点击网页内部伪造的「允许」按钮。
3. **精准弹窗指纹校验**：
   - 仅检查白名单浏览器（默认 Google Chrome / Beta / Canary / Dev / Chromium）。
   - 同时校验 Chrome 原生远程调试文案（简体中文 / 英文 / 繁体中文）+ 精确按钮文案（`允许` / `Allow` / `允許`）+ 同弹窗存在取消/拒绝按钮。
   - 不触碰无关弹窗（如「要允许开发者工具修改文件吗？」、通知权限等）。
4. **来源追踪与本机自动化守护（默认开启）**：通过 macOS 原生 `libproc` 反查连接到 Chrome `DevToolsActivePort` 的本机回环 TCP 对端进程、父进程调用链与工作目录（`cwd`），并在弹窗出现前后对比新增连接，精准归因发起请求的来源（例如 `Ghostty → agy → chrome-devtools-mcp（项目目录，pid=...）`）。
   - 系统通知会显示简洁来源，审计日志 (`approve.log`) 与菜单栏「最近记录」会记录完整来源链、PID、端口对及工作目录。
   - 若检测到**新连入调试端口的非白名单进程**（例如未知脚本或非授权工具），自动拦截并记录 `[GUARD]` 日志，拒绝放行。
5. **适配 Chromium 防误触保护**：检测到新弹窗后默认等待 550ms 再执行后台 `AXPress`（不抢焦点），若弹窗未关闭按 400ms 间隔最多重试 6 次，确认弹窗关闭后记录审计日志。
6. **随时开关 + 定时自动暂停**：菜单栏支持一键开启/暂停、临时开启 30 分钟 / 2 小时、开关开机自启（LaunchAgent），并可查看当前活跃的 Chrome 调试连接来源。

## 构建与安装

```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
```

构建完成后会生成 `/Applications/ChromeAutoApprove.app`。也可以直接构建并启动：

```bash
LAUNCH_AFTER_BUILD=1 ./scripts/build-app.sh
```

## 首次使用（授权辅助功能）

1. 启动 `/Applications/ChromeAutoApprove.app`，顶部菜单栏会出现盾牌图标。
2. 若尚未授权，图标显示感叹号盾牌；点击菜单栏图标 → **「立即授权辅助功能权限...」**。
3. 在「系统设置 → 隐私与安全性 → 辅助功能」中打开 **ChromeAutoApprove**（若列表中没有，可点击 `+` 添加 `/Applications/ChromeAutoApprove.app`）。
4. 授权完成后图标自动变为带勾盾牌，即可生效。

> 注意：如果使用默认 ad-hoc 签名重新构建覆盖 `.app`，macOS 可能需要你在「辅助功能」里把 `ChromeAutoApprove` 开关重新关闭再打开一次（或先减号移除再添加）。

## 配置文件与日志

- 配置文件：`~/.config/chrome-auto-approve/config.json`（可在菜单栏点击「编辑配置文件」直接打开）
- 审计日志：`~/Library/Logs/ChromeAutoApprove/approve.log`
- 开机自启 LaunchAgent：`~/Library/LaunchAgents/dev.chromeautoapprove.app.plist`（可在菜单栏一键开关）

## 命令行诊断模式

```bash
# 查看权限、Chrome 进程、本机 MCP 进程与 LaunchAgent 状态
/Applications/ChromeAutoApprove.app/Contents/MacOS/ChromeAutoApprove --status

# 诊断当前 Chrome 原生窗口/弹窗的 AX 结构（已跳过网页 AXWebArea）
/Applications/ChromeAutoApprove.app/Contents/MacOS/ChromeAutoApprove --inspect

# 单次检测并在匹配时点击允许
/Applications/ChromeAutoApprove.app/Contents/MacOS/ChromeAutoApprove --once
```

## License

MIT © [FrankZ20](LICENSE)
