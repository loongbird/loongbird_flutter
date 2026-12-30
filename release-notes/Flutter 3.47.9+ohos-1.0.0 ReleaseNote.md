# Flutter 3.47.9+ohos-1.0.0 Release Notes

> **版本状态**：release<br/>
> **发布日期**：2026-12-24<br/>
> **Flutter 上游社区基线版本**：[![Flutter Version](https://img-transfer.gitcode.com?p=https%3A%2F%2Fimg.shields.io%2Fbadge%2FFlutter-3.47.9-blue.svg%3Flogo%3Dflutter&projectId=CPF-Flutter&pageUrl=https%3A%2F%2Fgitcode.com%2FCPF-Flutter)](https://github.com/flutter/flutter/commit/c197ca5199e9ee5661e865596c9c07294dfab51c)

---

## 版本概述

本版本为 Flutter OpenHarmony 平台 1.0.0 Release 版本，基于 Flutter 3.47.9 版本适配。在 1.0.0-beta 基础上合入多项稳定性修复：恢复多窗口场景下每视图局部重绘与空损害帧跳过所依赖的直接视图表面渲染，修复原始按键消息缺少 KeyData 的问题，并修复 Vulkan swapchain 在 surface 销毁后收到 resize 通知的空指针崩溃。

## 版本配套

| 配套 | 版本 | 说明 |
| --- | --- | --- |
| Flutter SDK | [3.47.9+ohos-1.0.0](https://gitcode.com/CPF-Flutter/flutter_flutter/tree/3.47.9+ohos-1.0.0) | 版本号采用 `+ohos` build metadata 格式 |
| DevEco Studio | DevEco Studio 26.0.0 Release 及以上版本 | 开发工具（IDE），[前往下载](https://developer.huawei.com/consumer/cn/download/deveco-studio) |
| Command Line Tools | Command Line Tools 26.0.0 Release 及以上版本 | 开发工具集，[前往下载](https://developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos) |
| 引擎构建最低 SDK | 26.0.0 | 配置 `DEVECO_SDK_HOME` 环境变量指向 SDK 路径 |
| 应用编译最低 SDK | 26.0.0 | 在 [build-profile.json5](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619) 中配置："compileSdkVersion": "26.0.0" |
| 应用运行最低 SDK | 26.0.0 | 在 [build-profile.json5](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619) 中配置："compatibleSdkVersion": "26.0.0" |

## Changelog

全部变更详见 [CHANGELOG_OHOS.md](../CHANGELOG_OHOS.md#version20261224)。

## 资料文档

- [文档](https://gitcode.com/CPF-Flutter/flutter_samples/blob/master/docs/ohos/README.md)
