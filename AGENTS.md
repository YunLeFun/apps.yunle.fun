# 云乐坊应用开发约定

## 模拟器测试约定

- 测试前先核对已有模拟器的状态与归属，优先复用当前项目可用且空闲的设备。不要仅因提交、候选版本或测试轮次不同就新建模拟器。
- 确需独立数据环境或并行测试时才创建临时模拟器，并记录本次创建的设备名称与 UDID。
- 测试结束并导出必要日志、截图和结果后，在同一次任务中关闭并删除自己创建的临时模拟器；测试失败或中止时也要完成清理，除非用户明确要求保留。
- 不抢占、关闭或删除其他任务正在使用的模拟器，不通过擦除已有设备数据来实现复用。
- 任务结束前再次核对设备列表，确保没有遗留本次创建的临时模拟器。

## 原生 UI 协议与跨端契约

- 渐进式原生 UI 架构、15 项能力位表、Web Resume 接入样板与 AI 速查见 [docs/guide/jsapi.md](./docs/guide/jsapi.md)、[docs/dev/ios-runtime-navigation.md](./docs/dev/ios-runtime-navigation.md) 以及 `YunLeFun/design` 的 `packages/guide/native-ui.md`。
- 协议边界常量、JSON Schema 与双端共享契约夹具位于 `YunLeFun/design`：`packages/vue/components/native-spec.ts`、`packages/vue/components/native-protocol.schema.json`、`test/fixtures/native-protocol-contract.json`。
- 修改或新增 iOS 原生导航 / 栏位 / 面板 / 零坐标浮层时，须同步维护 `WebViewController.nativeCapabilities(from:trusted:)` 与 `apps/ios/YunleFunTests/NativeProtocolContractTests.swift`，保证双端校验与夹具一致。
