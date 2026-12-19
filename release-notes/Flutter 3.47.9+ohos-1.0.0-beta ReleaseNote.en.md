# Flutter 3.47.9+ohos-1.0.0-beta Release Notes

> **Version Status**: beta<br/>
> **Release Date**: 2026-12-18<br/>
> **Flutter Upstream Baseline**: [![Flutter Version](https://img-transfer.gitcode.com?p=https%3A%2F%2Fimg.shields.io%2Fbadge%2FFlutter-3.47.9-blue.svg%3Flogo%3Dflutter&projectId=CPF-Flutter&pageUrl=https%3A%2F%2Fgitcode.com%2FCPF-Flutter)](https://github.com/flutter/flutter/commit/c197ca5199e9ee5661e865596c9c07294dfab51c)

---

## Version Overview

This version is the Flutter OpenHarmony platform 1.0.0-beta version, adapted from Flutter 3.47.9. This version uses the `+ohos` build metadata format, with precedence equivalent to the upstream stable release. It adds support for multiple OHOS device types in project templates and fixes multiple defects involving window sub-view stability, multi-engine page visibility, window sizing constraints, and candidate word fallback.

## Version Compatibility

| Item | Version | Notes |
| --- | --- | --- |
| Flutter SDK | [3.47.9+ohos-1.0.0-beta](https://gitcode.com/CPF-Flutter/flutter_flutter/tree/3.47.9+ohos-1.0.0-beta) | The version number uses the `+ohos` build metadata format |
| DevEco Studio | DevEco Studio 26.0.0 Beta2 | Development tool (IDE), [Download](https://developer.huawei.com/consumer/cn/download/deveco-studio) |
| Command Line Tools | Command Line Tools 26.0.0 Beta2 | Development toolset, [Download](https://developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos) |
| Minimum engine build SDK | 26.0.0 | Set the `DEVECO_SDK_HOME` environment variable to the SDK path |
| Minimum app compile SDK | 26.0.0 | Configure in [build-profile.json5](https://developer.huawei.com/consumer/en/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619): "compileSdkVersion": "26.0.0" |
| Minimum app runtime SDK | 26.0.0 | Configure in [build-profile.json5](https://developer.huawei.com/consumer/en/doc/doccenter-deveco-studio/ide-hvigor-build-profile-app#section45865492619): "compatibleSdkVersion": "26.0.0" |

## Major Changes

### Added

- [3.47]feat(Templates): support multiple ohos device types

### Fixed

- fix: FlutterEngine visibility counter was not robust in multi-engine/multi-page scenarios
- fix(Windowing): clamp sized-to-content constraint range by display size
- fix(Windowing): floor subwindow positioner size at 1px instead of full-size fallback
- fix(ohos): tear down sub-view swapchain before resize to stop rebuild storm
- fix: resolve framework issue #2914
- fix: Fallback candidate word first position

### Documentation

- add trademark notice to README

## Changelog

- [CHANGELOG_OHOS.md](../CHANGELOG_OHOS.md#version20261218)

## Enabling Documentation

- [Documentation](https://gitcode.com/CPF-Flutter/flutter_samples/blob/master/docs/ohos/README.en.md)
