# Safe Shot 0.4.1 · 外观与界面

在菜单栏选择「外观」，或进入「设置 → 通用」。默认跟随系统。浅色和深色只作用于 Safe Shot，不切换 macOS 的系统外观。选项保存在本机，打开新窗口和重新启动时沿用。

| [浅色](Screenshots/Appearance/theme-light.png) | [深色](Screenshots/Appearance/theme-dark.png) |
| --- | --- |
| ![浅色](Screenshots/Appearance/theme-light.png) | ![深色](Screenshots/Appearance/theme-dark.png) |

## 使用玻璃材质

根据 [Apple 材质指南](https://developer.apple.com/design/human-interface-guidelines/materials) 和 [自定义玻璃控件](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views) 的建议，交互控件与内容分层。打开[跟随系统](Screenshots/Appearance/theme-system.png)可以预览当前环境下的效果。

| 界面材质 | 呈现方式 |
| --- | --- |
| [液态玻璃](Screenshots/Appearance/editor-dark.png) | macOS 26 起，设置分组、截图工具栏和属性栏、录屏选项与剪辑播放控件使用 SwiftUI 原生 Liquid Glass。系统提供高光和阴影，窗口保留中性背景。 |
| [磨砂玻璃](Screenshots/Appearance/editor-frost.png) | 使用原生常规材质，适合希望减少反光效果的用户。macOS 14 和 15 默认使用此项。 |
| [不透明](Screenshots/Appearance/editor-solid.png) | 自定义浮栏与面板使用实色。系统启用「降低透明度」后优先采用此效果，并保留原来的材质选择。 |

系统标题栏、菜单、侧栏和文件选择器继续采用 macOS 自身的样式。减少动态效果时，应用会跳过工具转换、弹簧和浮窗过渡。标注色使用固定的 sRGB 色值，界面主题不会更改打码纹理的深浅偏好。

## 从截图到剪辑

- **截图**　[悬停高亮](Screenshots/Appearance/hover-window.png)后单击截取窗口，拖动自由框选。[框选打码](Screenshots/Appearance/selection-mask.png)时，工具栏按绘制、输出和属性分组。复制保留文字，打码样式显示独立生成的纹理样本。可比较[浅色编辑器](Screenshots/Appearance/editor-light.png)、[深色编辑器](Screenshots/Appearance/editor-dark.png)和[快捷预览](Screenshots/Appearance/preview.png)。
- **设置**　通用页切换主题、界面材质和 Dock 图标。关掉 Dock 图标后仍可从菜单栏进入。右上角工具栏提供截图、录屏、打开图片。可在[安全打码](Screenshots/Appearance/privacy.png)预览「跟随周围」配色。[快捷键](Screenshots/Appearance/shortcuts.png)的按键标签按深浅背景调整字色。选中项有边框和勾选标记。
- **录屏**　[范围和遮挡预览](Screenshots/Appearance/film-masked.png)与声音、指针、帧率和倒计时分列。底部显示所选声音和开录延迟。浮条明确区分[倒计时](Screenshots/Appearance/film-countdown.png)、[录制中](Screenshots/Appearance/film-live.png)和[暂停](Screenshots/Appearance/film-paused.png)。
- **剪辑**　顶部集中选择预览、固定和追踪，播放按钮居中。[拖动时间轴选段](Screenshots/Appearance/film-range.png)，[删除中段后补打码](Screenshots/Appearance/film-play.png)。橙线标记剪切位置。缩略图与画面都使用当前的遮挡结果。

![深色录屏剪辑，使用虚构登机牌](Screenshots/Appearance/studio-dark.png)

## 0.4.1 本机检查

构建 13 在双屏下检查了设置窗口跟随指针、关闭和恢复 Dock 图标，以及菜单栏入口保留。

构建 12 已通过 30 项 XCTest 和 10,000 组遮挡回归。界面截图来自独立调试应用。它使用单独的权限和偏好，因此通用页显示的屏幕权限状态可能与本机开发版不同。虚构登机牌用于核对箭头、马赛克、窗口高亮与选区。双屏测试只捕获自建测试窗口，分别比较单击取窗与直接抓取的像素，并验证从同一位置拖动的输出尺寸。

## 0.4.0 验证记录

2026 年 12 月 18 日，Apple M1 Max，macOS 26.6.2，Xcode 27.2，arm64。0.4.0 build 10 使用原有 Apple Development 开发签名，满足 0.3.0 build 9 的签名要求，解压复验通过。未公证。

- [签名版实测](Verification/Live-0.4.0.txt)通过菜单栏打开设置，分别点击深色、浅色、跟随系统。偏好写入符合预期，截屏授权保留。使用虚构航班窗口进行无声区域录制、暂停、恢复和停止，剪掉中段并增加第二处遮挡，确认预览和缩略图更新。录屏临时会话已清理。
- [构建和测试](Verification/Build-0.4.0.txt)包含 25 项 XCTest 和双屏集成，以及 10,000 组遮挡与 97 种滚动距离的 C 回归。外观测试覆盖偏好隔离、系统材质回退及七种标注色在深浅环境下的导出一致性。另用[本机 SDK 复跑 24 项非采集测试](Verification/NativeSDK-0.4.0.txt)，全部通过。
- [独立调试包的窗口验收](Verification/Interface-0.4.0.txt)使用单独的偏好和剪贴板。生成虚构登机牌及视频，比较切换主题与材质前后的 PNG，验证最小窗口大小和顶栏点击。检查[录屏 812 × 532](Screenshots/Appearance/setup-small.png)和[剪辑 856 × 590](Screenshots/Appearance/studio-small.png)。小窗口中右侧选项可以滚动。测试页和 Swift.org 长图匹配各 5/5。调试包所示开关用于布局预览，没有实际开启声音采集。
- 未改动 macOS 辅助功能设置。「降低透明度」通过回退逻辑测试与不透明界面检查验证。未在 macOS 14、15 或系统级「降低透明度」开启的设备上目视验收。

在工程目录执行以下命令可重复验证。脚本会使用本机的独立调试应用，界面截图只来自该应用创建的测试窗口。

```sh
SAFE_SHOT_LIVE_TEST=1 SAFE_SHOT_NATIVE=1 bash script/build_and_run.sh --verify
SAFE_SHOT_NATIVE=1 bash script/review.sh --studio-only
SAFE_SHOT_NATIVE=1 bash script/review.sh --web
```
