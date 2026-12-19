# Flutter 3.47.9+ohos-1.0.0-beta Release Notes

> **版本状态**：beta<br/>
> **发布日期**：2026-12-18<br/>
> **Flutter 上游社区基线版本**：[![Flutter Version](https://img-transfer.gitcode.com?p=https%3A%2F%2Fimg.shields.io%2Fbadge%2FFlutter-3.47.9-blue.svg%3Flogo%3Dflutter&projectId=CPF-Flutter&pageUrl=https%3A%2F%2Fgitcode.com%2FCPF-Flutter)](https://github.com/flutter/flutter/commit/c197ca5199e9ee5661e865596c9c07294dfab51c)

---

## 版本概述

本版本为 Flutter OpenHarmony 平台 1.0.0-beta 版本，基于 Flutter 3.47.9 版本适配。本版本采用 +ohos build metadata 版本格式（与上游稳定版等价优先级），新增多设备类型工程模板支持，并修复多项缺陷，涉及窗口子视图稳定性、多引擎页面可见性、窗口尺寸约束与候选词回退等场景。

## 版本配套

| 配套 | 版本 | 说明 |
| --- | --- | --- |
| Flutter SDK | [3.47.9+ohos-1.0.0-beta](https://gitcode.com/CPF-Flutter/flutter_flutter/tree/3.47.9+ohos-1.0.0-beta) | 版本号采用 `+ohos` build metadata 格式 |
| DevEco Studio | DevEco Studio 26.0.0 Beta2 | 开发工具（IDE），[前往下载](https://developer.huawei.com/consumer/cn/download/deveco-studio) |
| Command Line Tools | Command Line Tools 26.0.0 Beta2 | 开发工具集，[前往下载](https://developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos) |
| 引擎构建最低 SDK | 26.0.0 | 配置 `DEVECO_SDK_HOME` 环境变量指向 SDK 路径 |
| 应用编译最低 SDK | 26.0.0 | 在 [build-profile.json5](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619) 中配置："compileSdkVersion": "26.0.0" |
| 应用运行最低 SDK | 26.0.0 | 在 [build-profile.json5](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619) 中配置："compatibleSdkVersion": "26.0.0" |

## 主要变更

### 新增

- [3.47]feat(Templates): support multiple ohos device types

### 修复

- fix: FlutterEngine visibility counter was not robust in multi-engine/multi-page scenarios
- fix(Windowing): clamp sized-to-content constraint range by display size
- fix(Windowing): floor subwindow positioner size at 1px instead of full-size fallback
- fix(ohos): tear down sub-view swapchain before resize to stop rebuild storm
- fix: resolve framework issue #2914
- fix: Fallback candidate word first position

### 文档

- add trademark notice to README

## Changelog

- [CHANGELOG_OHOS.md](../CHANGELOG_OHOS.md#version20261218)

## 资料文档

- [文档](https://gitcode.com/CPF-Flutter/flutter_samples/blob/master/docs/ohos/README.md)
