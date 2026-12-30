# Flutter 3.47.9+ohos-1.0.0 Release Notes

> **Version Status**: release<br/>
> **Release Date**: 2026-12-24<br/>
> **Flutter Upstream Baseline**: [![Flutter Version](https://img-transfer.gitcode.com?p=https%3A%2F%2Fimg.shields.io%2Fbadge%2FFlutter-3.47.9-blue.svg%3Flogo%3Dflutter&projectId=CPF-Flutter&pageUrl=https%3A%2F%2Fgitcode.com%2FCPF-Flutter)](https://github.com/flutter/flutter/commit/c197ca5199e9ee5661e865596c9c07294dfab51c)

---

## Version Overview

This version is the Flutter OpenHarmony platform 1.0.0 Release, based on Flutter 3.47.9. Building on 1.0.0-beta, it merges a batch of stability fixes: it restores direct view surface rendering for per-view partial repaint and empty-damage frame skipping in multi-window scenarios; fixes raw key messages arriving without a preceding KeyData; and fixes a null-pointer crash when a Vulkan swapchain resize arrives after surface teardown.

## Version Compatibility

| Item | Version | Notes |
| --- | --- | --- |
| Flutter SDK | [3.47.9+ohos-1.0.0](https://gitcode.com/CPF-Flutter/flutter_flutter/tree/3.47.9+ohos-1.0.0) | The version number uses the `+ohos` build metadata format |
| DevEco Studio | DevEco Studio 26.0.0 Release or later | Development tool (IDE), [Download](https://developer.huawei.com/consumer/en/download/deveco-studio) |
| Command Line Tools | Command Line Tools 26.0.0 Release or later | Development toolset, [Download](https://developer.huawei.com/consumer/en/download/command-line-tools-for-hmos) |
| Minimum Engine Build SDK | 26.0.0 | Set the `DEVECO_SDK_HOME` environment variable to point to the SDK path |
| Minimum App Compile SDK | 26.0.0 | Configure in [build-profile.json5](https://developer.huawei.com/consumer/en/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619): "compileSdkVersion": "26.0.0" |
| Minimum App Runtime SDK | 26.0.0 | Configure in [build-profile.json5](https://developer.huawei.com/consumer/en/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619): "compatibleSdkVersion": "26.0.0" |

## Changelog

For the full list of changes, see [CHANGELOG_OHOS.md](../CHANGELOG_OHOS.md#version20261224).

## Enabling Documentation

- [Documentation](https://gitcode.com/CPF-Flutter/flutter_samples/blob/master/docs/ohos/README.en.md)
