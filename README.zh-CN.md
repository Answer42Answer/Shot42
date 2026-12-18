<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp; <strong>简体中文</strong>
</p>

<h1 align="center">
  <img src="Docs/Readme/cover-zh.webp" width="100%" alt="Shot42 随心截取，只分享你想分享的。示例登机牌上的乘客姓名已打码，下方是截图工具栏和五种打码样式。">
</h1>

<p align="center">
  <strong>Shot42 是一款内置隐私打码功能的 Mac 原生截图与录屏工具。</strong><br>
  把整篇文章截成长图，贴一张参考图，或剪一段操作演示。图片和视频都在本机处理。
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/Shot42/releases/download/v0.4.2/Shot42-0.4.2-macOS-arm64.dmg"><img src="Docs/Readme/download-zh.svg" width="164" height="44" alt="下载 Shot42 0.4.2 Mac 版（DMG）"></a>
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/Shot42/releases/tag/v0.4.2">v0.4.2 内测版与更新说明</a> &nbsp;·&nbsp; Apple 芯片 Mac &nbsp;·&nbsp; macOS 14 或更高版本 &nbsp;·&nbsp; 中文界面
</p>

<details>
<summary><strong>安装与权限设置</strong></summary>

请先登录有此私有仓库访问权限的 GitHub 账号。从 Safe Shot 升级时，请先退出旧版。打开 DMG，把 **Shot42** 拖到「应用程序」，再从那里启动。原有设置和自定义快捷键都会保留。

首次截图或录屏时，按系统提示允许屏幕录制。需要录制讲解时再授权麦克风。直接打开本地图片做标注，无需屏幕录制权限。

</details>

内测版使用 Apple Development 开发签名，未经 Apple 公证，首次打开可能被 macOS 拦截。[查看 Apple 的安全打开说明](https://support.apple.com/zh-cn/102445)

## 把航班号发给朋友，遮住乘客姓名

1. 按 <kbd>Control</kbd> + <kbd>Shift</kbd> + <kbd>4</kbd>，单击高亮的窗口，或拖动鼠标框选区域。
2. 调好选区的大小和位置，按 <kbd>M</kbd> 框住整个姓名，四周稍微留一点余量。
3. 按 <kbd>回车</kbd> 复制打码后的图片，或按 <kbd>⌘S</kbd> 保存为 PNG。

<p align="center">
  <img src="Docs/Readme/textures.png" width="740" alt="Shot42 以浅色紫罗兰配色生成的五种不透明打码纹理"><br>
  <sub>像素 &nbsp; · &nbsp; 柔雾 &nbsp; · &nbsp; 纯色 &nbsp; · &nbsp; 颗粒 &nbsp; · &nbsp; 斜纹</sub>
</p>

五种样式都会替换导出图片中被遮住的像素。分享前再看一眼，别漏掉其他地方重复出现的姓名、条形码或能透露身份的细节。

## 参考图贴在手边，长文章一张截完

- 点**图钉**把截图贴在其他窗口上方。拖动换位置，滚动缩放。点铅笔加箭头、标步骤，再点图钉就能原位更新。
- 按 <kbd>⌃⇧6</kbd> 开始**滚动长截图**，只框选正文，慢慢向下滚动。按 <kbd>回车</kbd> 完成拼接，按 <kbd>Esc</kbd> 取消。

如果文档里有敏感信息，建议先在「**设置 → 截图**」关闭「确认截图时自动复制」，以免长图还没打码就进了剪贴板。

## 录一段演示，剪掉多余的停顿

按 <kbd>⌃⇧7</kbd> 录区域、<kbd>⌃⇧8</kbd> 录窗口、<kbd>⌃⇧9</kbd> 录全屏。开录前可以设倒计时，分别开关麦克风和系统声音。点浮动工具栏上的停止按钮，直接进入剪辑。

<p align="center">
  <img src="Docs/Readme/studio.webp" width="760" alt="Shot42 录屏剪辑界面，登机牌上的姓名已打码，时间轴选中了第 1.2 秒到第 7.6 秒的片段">
</p>

拖动时间轴两端，保留或删除选中的片段。你也可以关闭某条音轨、给固定位置打码，或让打码框跟着滚动的姓名移动。橙色横条标出了需要复核的追踪片段。逐段检查后导出 MP4，分享前记得打开声音，把成片从头到尾看一遍。

截图、录屏和录制控制的快捷键都可以在「**设置 → 快捷键**」里修改。

---

<p align="center">
  <a href="Docs/Guide.zh-CN.md">完整使用指南</a> &nbsp;·&nbsp; <a href="Docs/Development.md">开发与发布</a> &nbsp;·&nbsp; <a href="https://github.com/Answer42Answer/Shot42/releases">历史版本</a><br>
  <sub>答案42 · Answer42</sub>
</p>
