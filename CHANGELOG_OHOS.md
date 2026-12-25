# Changelog

<a id="version20261224"></a>
## [3.47.9+ohos-1.0.0] - `2026-12-24`

### Fixed

- fix: guard vulkan swapchain resize after surface teardown [!2945](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2945)
- fix: always send a KeyData before raw key messages [!2946](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2946)
- fix(ohos): restore direct view surface rendering for per-view partial repaint [!2953](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2953)

<a id="version20261218"></a>
## [3.47.9+ohos-1.0.0-beta] - `2026-12-18`

### Added

- [3.47]feat(Templates): support multiple ohos device types [!2569](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2569)

### Fixed

- fix: FlutterEngine visibility counter was not robust in multi-engine/multi-page scenarios [!2547](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2547)
- fix(Windowing): clamp sized-to-content constraint range by display size [!2581](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2581)
- fix(Windowing): floor subwindow positioner size at 1px instead of full-size fallback [!2582](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2582)
- fix(ohos): tear down sub-view swapchain before resize to stop rebuild storm [!2625](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2625)
- fix: resolve framework issue #2914 [!2704](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2704)
- fix: Fallback candidate word first position [!2733](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2733)

### Documentation

- add trademark notice to README [!2614](https://gitcode.com/CPF-Flutter/flutter_flutter/merge_requests/2614)

## 3.47.9-ohos-0.0.1
- 启用 OHOS 侧 DevTools 内存分析支持,devtools 依赖由 CIPD 切换为 Git 产物仓,([c470f55a85d](https://gitcode.com/CPF-Flutter/flutter_flutter/commit/c470f55a85d24c3599ac3e40a0ee826689fec611?ref=oh-3.47.9-dev))
- 修复标准消息编解码器对负数 BigInt 的解码错误,([9670189e485](https://gitcode.com/CPF-Flutter/flutter_flutter/commit/9670189e4852d802beb541ba376a07bc3d214c64?ref=oh-3.47.9-dev))
- 修复 Windowing embedder 在非 Impeller Vulkan 后端下的崩溃问题,([dae50aa723f](https://gitcode.com/CPF-Flutter/flutter_flutter/commit/dae50aa723ff99b41bbc3e8246a7cee1ce0e26bc?ref=oh-3.47.9-dev))
- 修复 flutter build hap 报错问题,([21eca4a7273](https://gitcode.com/CPF-Flutter/flutter_flutter/commit/21eca4a727375dd8503f458a96856727043c6b47?ref=oh-3.47.9-dev))
- 修复 Linux 侧 engine 编译报错问题,([c27bdfe3b98](https://gitcode.com/CPF-Flutter/flutter_flutter/commit/c27bdfe3b987c5f3f5dd2ed9405e361071a40687?ref=oh-3.47.9-dev))
