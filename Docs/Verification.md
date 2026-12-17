# Safe Shot 0.2.0 · 本机验收记录

2026-12-18，MacBook Pro，Apple M1 Max，32 GB，macOS 26.6.2，Xcode 27.2，Swift 6.4.2，arm64。最低部署目标 macOS 14。本地开发签名，未公证。原始压缩包未改动，Git 起点为 `aa9df4f`。

## 测试结论

| 范围 | 结果与边界 |
| --- | --- |
| 原始回归 | [构建和测试原始记录](Verification/Release.txt) 中的 C 测试覆盖 10,000 组遮挡、97 个偏移、固定栏、边界及不匹配输入，12 项 XCTest 通过。以最终链接方式再跑 [11 项非采集测试](Verification/NativeSDK.txt)，全部通过。 |
| PNG 独立性 | 五种样式、四种配色与 1、1.25、1.5、2 倍坐标测试。替换矩形内像素，保持参数和种子不变，比较 PNG 字节并逐像素检查解码后的 Alpha。另测透明输入、重叠遮挡和后加高亮。 |
| 元数据和边缘 | 注入虚构 PNG 描述与 EXIF 注释，检查导出不含标记、非必要区块或尾随数据。检查裁剪、向外取整、非法范围、极端步长和内存上限。 |
| 输出通道 | 独立 NSPasteboard 的 PNG 和落盘文件与安全输出逐字节相等。系统派生的 TIFF 解码后逐像素一致。拖拽提供器只声明 PNG，实际读取其数据验证相等。贴图使用同一已处理位图，有实窗截图。没有向第三方聊天应用发送文件。 |
| 双屏采集 | 在已有权限的 XCTest 宿主下，ScreenCaptureKit 仅允许测试窗口。两块屏幕均为 2×。内屏 3456 × 2234，外屏有负坐标，分别测过 [5120 × 2880](Verification/InitialDualDisplay.txt) 和 3840 × 2160。整屏、区域和单窗口抽样对齐，1280 × 820 选区移动 200 px 后拼为 1280 × 1020。 |
| 拼接恢复 | 检查固定头尾、空白、重复模式、重复帧、跳帧、变化区域、回滚恢复、合并像素与缩略图。超出置信阈值时拒绝追加。 |
| 网页 | [WebKit 实测](Verification/Walkthrough.txt) 使用本地固定头尾网页与 [Swift.org](https://www.swift.org/about/) 公开网页。每页 1700 × 1220，5 次预期位移均为 276、358、0、480、210 px，均匹配，结果高度 2544 px。采样使用 WKWebView 窗口快照。 |
| 实窗操作 | [调试版界面回归](Verification/Interface.txt) 在 .app 内发送 AppKit 键鼠事件。检查工具选择、拖动、删除、撤销重做、文字输入、边距、遮挡撤销重做后 PNG 相等、悬停暂停与恢复。使用虚构登机牌。 |
| 外观 | [窗口截图](Screenshots) 覆盖八个设置页、浅深色、安全打码、主副工具栏、选区、放大镜、编辑器、浮窗、贴图和滚动状态。部分窗口截图时处于非活动状态，滚动状态展示的是测试数据。 |

## 本次复现并修复的问题

1. 系统编码器即使接收新位图也可能添加 eXIf。现保留单帧 PNG 必需块和颜色信息，拒绝未知关键块。
2. 裁剪后无效遮挡曾被跳过。当前导出要求有效范围，失败停止。测试中拉伸画布造成预览与原图坐标偏移，现检测比例异常并停止显示及输出。
3. 小图原来位于编辑器左上角，已改为居中。文字工具重复请求焦点可能导致输入框消失，已改用既有的字段编辑器。
4. 双屏测试曾观察到整屏与局部像素偏移 200 px。整屏也显式指定本地 sourceRect，复测通过。
5. Xcode 27.2 的默认 SwiftPM 路径将二进制链接 SDK 记为 14.0，系统控件呈现旧版外观。增加链接 SDK 检查，必要时调用另一条 SwiftPM 构建路径。后者在当前工具链中已弃用，升级 Xcode 后要复查。

## 已知限制和后续验证

- 长图按用户手动向下滚动拼接，高度上限 32,000 px，总量上限 3,600 万像素。重复内容、动态布局和极端滚速仍可能导致拒绝或误匹配。对外分享前需人工复核。
- 单次选区限单屏，未用 1× 外接屏进行混合实机测试。尚未覆盖 macOS 14 和 15 真机、降低透明度和减少动态效果的系统开关、持续高刷性能或长时间内存稳定性。
- 预览拖出的是 PNG 数据。微信、钉钉、飞书等接收方是否接受该类型尚未逐个验证。登录项未实际打开，未经重启验收。
- 先完善长图边界、签名公证和跨版本测试，再评估离线 OCR、仅存已处理结果的历史库和其他扩展。

## 性能和检查工具

- 最终签名包链接 SDK 27.2，最低系统 14.0。检查使用 `xcrun vtool -show-build` 和 `codesign --verify --strict`，结果附在构建记录末尾。
- AddressSanitizer 和 UndefinedBehaviorSanitizer 下执行 C 回归通过。单独在 M1 Max 上以 -O3 跑 1920 × 1080 的合成数据，五种遮挡各 12 次，单次平均值为 6.09 至 7.18 ms。12 对随机图像的匹配均值 2.90 ms。[原始数字](Verification/Timing.txt) 只计 C 计算，未计屏幕采样、GPU 显示、PNG 编码或界面延迟。
- Release 进程在设置窗口打开时的一次快照为 105,232 KiB RSS 和 0.0% CPU。此为瞬时读数，不能用来推断长时间功耗或内存峰值。

```sh
clang -std=c11 -O3 -I Sources/Pixels/include Sources/Pixels/Pixels.c Tests/Portable/timing.c -o .build/Timing
.build/Timing
clang -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer -I Sources/Pixels/include Sources/Pixels/Pixels.c Tests/Portable/check.c -o .build/checkedPixels
.build/checkedPixels
```

## Release 实测进度

已通过菜单栏图标检查四个截图入口、打开图片、设置和退出，未出现注册冲突提示。已发起系统权限请求并打开录屏设置页。最近一次检查时，[正式包的通用页](Screenshots/release-general.png) 仍提示需要权限。测试宿主的既有权限与 Safe Shot 的应用权限分开。待用户确认后，用虚构窗口复核四个全局快捷键、悬停窗口选择、滚动采集与编辑器衔接，不把测试宿主的结果当作此项已完成。
