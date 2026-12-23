# Web 控制台测试

验证 `main/web/` 离线前端的状态合并逻辑、中英文界面与配件语言独立切换、配网/换网与 OTA 流程。接口定义见 [HTTP API 参考](../../../docs/http-api.md)。

## 主机逻辑与无头浏览器测试

需要 Node.js 22.4+ 及本机 Chrome / Chromium（可用 `CHROME_BIN` 指定路径）。在 `firmware/` 目录执行（完全离线，仅连接本机回环）：

```sh
node --test tests/web/*.test.mjs
node tests/web/browser.mjs
```

`browser.mjs` 支持 `--mobile-only`、`--desktop-only`、`--skip-ota` 选项，自动覆盖手机、桌面与 320 px 窄屏的登录、配网、调光、供电详情、HomeKit 语言切换及 OTA 各种边界提示。

## 实机验收脚本（需要已绑定 OTA 的 SW2 样板）

登录会替换当前浏览器管理会话；以下命令按实际工况单独执行：

| 命令 | 行为 |
| --- | --- |
| `python3 -B tests/web/device.py assets` | 无需登录，逐字节比对实机与本地工作区 `main/web/` 全部离线资源 |
| `python3 -B tests/web/device.py weak` | 5 V 维护供电下核对客户端维护状态与输出禁灯 |
| `python3 -B tests/web/device.py ranges` | 关灯状态下测试无效亮度范围拒绝、15%–80% 边界与还原 |
| `python3 -B tests/web/device.py switch --lamp-connected` | 已接灯板且供电就绪时预设 15% 短时开关验证并还原（需现场看护） |
| `python3 -B tests/web/device.py lit` | 已通过 SW2 点亮后测试自动调光/调色同步并关灯还原 |
| `python3 -B tests/web/device.py limited` | 临时设高满亮功率触发限亮提示，核对后自动关灯还原 |
| `python3 -B tests/web/browser-device.py` | 需 Playwright 与 Chromium；使用真实浏览器登录实机验证焦点与首页（加 `--install <bin>` 可测试网页 OTA） |
