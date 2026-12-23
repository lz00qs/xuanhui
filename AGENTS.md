# 玄晖（XuanHui）仓库约定

## 工程与命名

- 仓库标识为 `xuanhui`，短代号为 `XH`。工程和导出文件使用 `xuanhui-<模块>`，沿用现有修订号。硬件、结构、固件与文档入口见[项目首页](README.md)。
- 配件名为「玄晖」或「XuanHui」，控制台标题为「玄晖控制台」或「XuanHui Console」。网页语言与设备配件名独立设置。Hub 用于 PCB 型号和相关工程、网络标识，配件名不加 Hub。
- 固件工程位于 [firmware/](firmware/README.md)。设备身份和存储命名空间见 [identity.h](firmware/main/identity.h)。项目宏用 `XH_`，日志标签用 `xh_`。变更设备身份时同步校对固件、网页、OTA 工具和发现测试。
- 文档以面向复刻者的公开说明为准：硬件采购与整机配置以 [xuanhui-bom.xlsx](hardware/xuanhui-bom.xlsx) 和 [lamp-400](mechanical/lamp-400/README.md) 为单一事实来源，变更规格时同步更新既有文档，不新增临时核对清单或过程日志文档。

## 固件测试

优先自动完成编译、主机回归、OTA、状态回读和结果核对。需要现场接线、按键或外接仪表时，尽量合并操作，让脚本接手后续流程。记录实际覆盖的工况和缺少的测量数据。

在 `firmware/` 目录按[开发构建](firmware/README.md#开发构建)依次构建各版本。8 串样板使用 `idf.py -B build-8s -DXH_8S_SAMPLE=ON build`，首次烧录或分区变更使用 USB 完整烧录，后续更新使用 `./ota.py --8s`。对照[测试套件说明](firmware/tests/README.md)区分主机模拟结果与实机验收记录。

## Git 提交信息

本仓库所有新提交都必须遵循 [Conventional Commits 1.0.0（约定式提交）](https://www.conventionalcommits.org/zh-hans/v1.0.0/)，适用于硬件、软件、文档和项目配置。

```text
<类型>[(范围)][!]: <简短描述>

[正文]

[脚注]
```

- 方括号表示可选项。标题使用英文半角冒号，后接一个空格。沿用仓库惯例，类型用小写英文，描述优先用简洁、具体的中文。
- 新增功能用 `feat`，修复缺陷用 `fix`。其他变更按实际内容选用 `docs`、`refactor`、`perf`、`test`、`build`、`ci`、`style`、`chore`、`revert` 等类型。
- 范围用于说明受影响的模块，写在类型后的英文圆括号内，例如 `hw`、`mech`、`pd`、`light`、`web`、`ota` 或 `fw`。
- 正文可说明变更原因和影响。正文和脚注区各与前一部分空一行。普通脚注采用 `Refs: #123` 等 Git trailer 格式。
- 破坏性变更必须在标题冒号前紧贴 `!` 并在描述中说明不兼容之处，或添加大写的 `BREAKING CHANGE: <说明>` 脚注，也可同时使用两种标记。
- 每次提交前，对照暂存内容检查最终提交信息的类型、范围、描述和破坏性变更标记。仅在用户明确要求时才为调整提交信息改写已有提交。

### 示例

```text
feat(hw): 增加冷暖双色温驱动电路
fix(pd): 修复电源降档后仍沿用旧功率预算的问题
docs: 补充固件烧录步骤
```

```text
feat(api)!: 将灯光接口的色温字段改为 cct_k

BREAKING CHANGE: 客户端需将原先的 cct 字段更名为 cct_k，单位为开尔文。
```
