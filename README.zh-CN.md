<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<h1 align="center">
  <img src="Resources/Shot42.iconset/icon_256x256.png" width="96" alt=""><br>
  Shot42
</h1>

<p align="center">
  <strong>随心截取，只分享你想分享的。</strong><br>
  Shot42 是答案42（Answer42）为 Mac 打造的原生截图与录屏工具，打码在本机完成。
</p>

<p align="center">
  <strong><a href="https://github.com/Answer42Answer/SafeShot/releases/download/v0.4.1/Safe-Shot-0.4.1-macOS-arm64.dmg">下载 Safe Shot v0.4.1 Mac 版（DMG）</a></strong> ·
  <a href="https://github.com/Answer42Answer/SafeShot/releases/tag/v0.4.1">更新说明</a><br>
  Apple 芯片 Mac · macOS 14 或更高版本 · 中文界面
</p>

<p align="center">
  <img src="Docs/Screenshots/Appearance/selection-mask.png" width="760" alt="Shot42 框选了一张示例登机牌，乘客姓名已打码，航班号 NW 042 清晰可见，条形码留在选区外。"><br>
  <em>把航班号发给接机的朋友，遮住姓名，条形码留在选区外。</em>
</p>

## 安装与首次打开

Shot42 的 v0.4.1 预览版仍沿用旧名 **Safe Shot**。下载前，请先登录有此私有仓库访问权限的 GitHub 账号。

打开 DMG，把 **Safe Shot** 拖到「**应用程序**」文件夹，再从那里启动。首次截图时，按系统提示允许屏幕录制。

这个版本尚未通过 Apple 公证。如果 macOS 阻止打开，请参阅 [Apple 的安全打开说明](https://support.apple.com/zh-cn/102445)。

## 截一张图，遮住姓名

1. 按 <kbd>Control</kbd> + <kbd>Shift</kbd> + <kbd>4</kbd>，单击高亮的窗口，或拖动鼠标框选区域。
2. 拖动选区调整位置，拉动边线调整大小。按 <kbd>M</kbd>，框住整个姓名，四周稍微留一点余量。
3. 按 <kbd>回车</kbd> 复制打码后的图片，或按 <kbd>⌘</kbd> + <kbd>S</kbd> 保存为 PNG。

Shot42 会在本机用不透明的图案替换打码区域里的像素。发出去之前，再看一眼图里其他地方有没有出现同样的信息。

## 还能这样用

| 想做什么 | 怎么操作 |
| --- | --- |
| 把一篇文章截成长图 | 按 <kbd>⌃⇧6</kbd>，只框选正文，慢慢向下滚动，按 <kbd>回车</kbd> 完成拼接。 |
| 把参考图贴在屏幕上 | 点图钉固定截图，拖动图片换位置，滚动缩放。点铅笔可以再加箭头、文字或步骤编号。 |
| 录一段操作演示 | 按 <kbd>⌃⇧7</kbd> 录区域、<kbd>⌃⇧8</kbd> 录窗口、<kbd>⌃⇧9</kbd> 录全屏。开录前可以设倒计时，分别开关麦克风和系统声音。 |

常用的截图和录屏快捷键都可以在「**设置 → 快捷键**」里修改。

**长图里有敏感信息？** 建议先在「**设置 → 截图**」关闭「确认截图时自动复制」，以免刚拼好的长图还没打码就进了剪贴板。

## 剪掉停顿，给移动的内容打码

在浮动工具栏点停止，录屏会自动进入剪辑。你可以剪掉中间的停顿，关闭某条音轨，或用追踪打码遮住跟着页面滚动的姓名。位置不变的信息，用固定打码就好。

时间轴上的橙色横条标出了需要复核的追踪片段。逐段检查后导出 MP4，分享前记得打开声音，把成片从头到尾看一遍。

<details>
<summary>查看录屏剪辑界面</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Screenshots/Appearance/studio-dark.png">
    <img src="Docs/Screenshots/Appearance/studio-small.png" width="760" alt="Shot42 录屏剪辑界面，包含已打码的登机牌、播放控件和剪辑时间轴。">
  </picture>
</p>

</details>

---

[完整使用指南](Docs/Guide.zh-CN.md) · [开发与发布](Docs/Development.md) · [历史版本](https://github.com/Answer42Answer/SafeShot/releases)
