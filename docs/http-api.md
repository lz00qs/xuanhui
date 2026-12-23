# 玄晖 HTTP API 参考

玄晖控制板内置离线 HTTP 服务（默认端口 80），用于配网、控制台交互、自动化查询和局域网 OTA。通信使用明文 HTTP，请仅在可信局域网内调用。

## 通用约定

- **会话认证**：通过 `POST /api/login` 获取管理员令牌，后续受保护请求在请求头携带 `X-XH-Session: <token>`。新登录会替换旧会话；主动退出、设备重启或满 1 小时会话失效。
- **写操作防跨站头**：所有 `POST` 请求必须携带 `X-XH-Request: 1`。
- **响应语言**：可选请求头 `X-XH-Language: zh` 或 `en`（默认 `zh`），用于控制错误提示和配网状态文案，不影响 HomeKit 配件名。
- **常见错误码**：
  - `400`：JSON 格式错误、字段非法或越界（整次请求拒绝，不部分生效）
  - `401`：未登录或会话已失效
  - `403`：缺少或错误的 `X-XH-Request` 请求头
  - `409`：当前处于 OTA、换网、恢复出厂或带载试验互斥状态，或当前供电/状态不允许开灯
  - `413`：请求体超长（如 `/api/light` 超过 192 字节）
  - `503`：恢复出厂清理进行中，暂不响应读请求

## 端点一览

| 方法与路径 | 鉴权 | 适用固件 | 用途 |
| --- | --- | --- | --- |
| `GET /api/status` | 匿名 / 会话 | 全部 | 设备身份、运行分区与版本；已登录时附带网络、维护热点、`lamp_power` 与 `homekit` 标志 |
| `GET /api/scan` | 配网 / 会话 | 全部 | 扫描周边 2.4 GHz Wi-Fi 列表 |
| `POST /api/setup` | 首次配网 / 会话 | 全部 | 首次配网（含设置管理密码）或已配网后更换 Wi-Fi |
| `POST /api/login` | 匿名 | 全部 | 使用管理密码换取会话令牌 |
| `POST /api/logout` | 会话 | 全部 | 立即注销当前管理会话 |
| `GET /api/light` | 会话 | 全部 | 读取灯光目标、实际寄存器回读与供电限亮摘要 |
| `POST /api/light` | 会话 | 全部 | 提交开关、亮度与色温目标（支持单字段部分更新） |
| `POST /api/lamp-power` | 会话 | 8 串样板 | 配置满亮/待机整机输入功率（mW）与亮度上下限（%） |
| `GET /api/homekit` | 会话 | 8 串样板 | 读取 HomeKit 服务状态、配件语言、配对状态（未配对且在线时含配对码与 QR 载荷） |
| `POST /api/homekit` | 会话 | 8 串样板 | 启停 HomeKit、切换配件名称语言或确认解除配对 |
| `GET /api/pd` | 会话 | 全部 | 读取 CH224Q 寄存器快照、功率策略、灯光插值、按键与记忆诊断信息 |
| `POST /api/ota` | 会话 | 全部 | 上传 ESP32-C3 应用镜像（`application/octet-stream`）并触发校验重启 |

---

## 核心接口详解

### `GET /api/status`

无需登录即可返回核心设备身份，便于客户端核对目标设备：

- `project`：固定为 `xuanhui-hub`
- `model`：固定为 `XH-HUB-01`
- `hostname`：带 `.local` 后缀的 mDNS 主机名（单机 `xuanhui-hub.local`，多机 `xuanhui-hub-xxxx.local`）
- `version`：应用镜像版本标识（如 `8s-1.17`）
- `image`：应用描述符中的 ELF SHA-256（小写十六进制）
- `boot`：本次启动的唯一随机标识（用于区分是否发生重启）
- `slot` / `target` / `capacity` / `valid`：当前运行分区、备用 OTA 分区、单槽容量（字节）与镜像确认状态

已携带有效 `X-XH-Session` 时，8 串样板还会返回 `lamp_power` 与 `homekit: true`。

### `GET / POST /api/light`

`POST /api/light` 仅接受非空 JSON 对象（最多 **192 字节**），字段名区分大小写，只接受布尔与十进制正整数字面量（不接受字符串数字、小数、前导零、`null`、重复键或未知字段）。例如：

```json
{"on": true, "brightness": 60, "cct_k": 3500}
```

- 仅提交 `brightness` 或 `cct_k` 时保持当前开关意图不变；重复提交相同目标不会递增 `version`。
- 8 串样板从关灯切到开灯前，先确认 `power.web_start_ready === true`。固件会在写入与下一控制周期再次校验供电。HTTP 200 仅表示目标已接收，需结合 `on`、`pending`、`output` 确认执行结果。开灯后该字段会变为 `false`。

主要响应字段说明：

| 字段 | 说明 |
| --- | --- |
| `on` / `brightness` / `cct_k` | 当前目标开关、亮度（1–100 整数，8 串样板按用户范围钳制）与色温（2700–5000 整数 K） |
| `boot` / `version` | 启动标识与本次启动的目标版本号（按键、网页、HomeKit 共用递增） |
| `pending` / `fading` | 控制任务是否尚未采纳最新目标、当前是否处于渐变过程中 |
| `output.applied_version` / `output.sample_ms` | 控制任务上次采纳的版本号与开机毫秒时间戳 |
| `output.state` / `output.en` / `output.active` | 当前输出状态、EN 读回与有效亮灯状态（EN 高且至少一路非零计数） |
| `output.warm_count` / `output.cool_count` / `output.period` | 当前周期 LEDC 暖/冷寄存器回读值与周期（8192） |
| `power.protocol` / `power.pd_state` | 协商协议与 CH224Q 证据等级（`inferred`、`ambiguous`、`unproven` 等） |
| `power.requested_position` / `requested_mv` / `advertised_mw` / `available_ma` | 当前请求的固定 PDO 位置、电压、标称能力与 `0x50` 可用电流（非实测值） |
| `power.measured_vbus_mv` / `measured_input_ma` / `measured_input_mw` | 当前硬件均返回 `null`，入口电压、电流和功率需用仪表测量 |
| `power.input_budget_mw` / `led_budget_mw` | 估算输入预算和 LED 预算。8 串样板无有效输入预算时前者为 `null`，后者始终为 `null` |
| `power.sample_offer_mw` / `pwm_cap_counts` | 8 串样板专用，按请求档位计算的供电能力及两路 PWM 合计上限（0–8192） |
| `power.scale_ppm` / `reason` / `confidence` | 线性占空比缩放比例（`1000000` 为未限亮）、限载原因（如 `lamp_input_unset`、`lamp_input_limit`、`uncalibrated`）与可信度 |
| `power.web_start_ready` / `min_pct` / `max_pct` | 8 串样板专用，表示是否允许从网页开灯，以及用户配置的亮度范围 |

### `POST /api/lamp-power`（8 串样板）

功率字段必填，单位为整数 **mW**，亮度上下限可选。下面的示例清除原功率配置，设备将保持禁灯。

```json
{"full_mw": 0, "idle_mw": 0}
```

- 正常配置要求 `0 ≤ idle_mw < full_mw ≤ 1000000`。数值上限仅供解析校验，整机输入仍受 3 A 和实际 PD 合同约束，具体数值按[功率配置说明](user-guide.md#2-首次点灯与功率配置)实测填写。
- 省略 `min_pct` 与 `max_pct` 时保留已有亮度范围。两者同时传入时须为整数，满足 `1 ≤ min_pct < max_pct ≤ 100`。缺一项或越界返回 `400`。
- 功率或亮度范围变更时，固件会先关灯再保存。未变更时该接口不执行关灯。保存成功返回四个配置字段，可通过登录后的 `GET /api/status` 复核 `lamp_power`。

8 串样板在其他检查通过时允许 `ambiguous` 和 `unproven` 状态参与预算计算。请求 5 / 9 V 时禁灯。请求 12 / 15 / 20 V 时，取请求档位电压与可用电流估算供电能力，电流不超过 PDO 标称值，再预留 10% 余量。设余量扣除后的输入预算为 `B`（mW），[双路计数上限](../firmware/main/power-policy.c)按下表计算。

| 条件 | `power.pwm_cap_counts` |
| --- | --- |
| 配置无效、未配置、无有效预算或 `B ≤ idle_mw` | 0 |
| `idle_mw < B < full_mw` | `floor(8192 × (B − idle_mw) / (full_mw − idle_mw))` |
| 已配置且 `B ≥ full_mw` | 8192 |

上限小于 82 计数时不允许点亮。上限达到 8192 仅表示未被供电预算限亮，实际是否满亮仍需结合目标亮度、输出计数与实测功率判断。

### `GET / POST /api/homekit`（8 串样板）

- `GET` 响应禁止缓存，返回 `language`、`name`、`instance`、`manufacturer`、`model`、在线与配对状态；仅在已启用、在线且未配对时返回配对码与二维码载荷。
- `POST` 每次只允许执行单一操作（混合操作返回 `400`）：
  - 启停：`{"enabled": true}` 或 `{"enabled": false}`
  - 切换配件名称语言：`{"language": "zh"}` 或 `{"language": "en"}`（会关灯重启，保留配对）
  - 解除全部配对：`{"unpair": true, "confirm": true}`（会关灯重启，清空 `xh_hap_ctrl`）

### `GET /api/pd`

只读返回板级诊断快照（不直接阻塞 I²C 总线），包含：

- 顶层 CH224Q 状态：`address`、`reg09`、`reg50`、`reg60_8f`（十六进制能力帧）、`requested_mv`、`available_ma`、`writes`、`io_errors`
- `power`：预算、限制原因、命令值、寄存器回读、8 串样板 PDM 统计（`pdm_channel`、`pdm_density`、`pdm_pulses`、`pdm_cycles`、`pdm_late`、`pdm_mismatches`）及 `dim_checks` / `dim_faults`
- 8 串样板的 `power.sample_budget_mw`、`power.sample_pwm_cap` 对应 `GET /api/light` 中的 `power.input_budget_mw`、`power.pwm_cap_counts`。在 `/api/pd` 中这两个样板字段为零时显示 `null`，请勿误读同路径下普通版的 `power.input_budget_mw` 或 `calibrated`。
- `light` 提供灯控插值中间值，`sw1` 和 `sw2` 分别记录 BOOT 按键与拨轮的状态和计数，`memory` 记录 NVS 偏好写入及待写状态。

## 客户端集成建议

- 拖动滑杆时建议保持 **最多 1 个在途 `POST /api/light`**，拖动期间每约 120 ms 合并一次最新编辑，松手后立即提交最终值。
- 常规空闲轮询间隔建议 1000 ms，处于升压、渐变或 `pending=true` 时可缩短至 ~240 ms。
- 发生超时或断线后，先 `GET /api/light` 核对当前状态与 `boot`，再决定是否继续写入，避免覆盖实体按键或 HomeKit 的最新输入。
