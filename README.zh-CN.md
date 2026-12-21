<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp; <strong>简体中文</strong>
</p>

<h1 align="center">
  <img src="Docs/Readme/cover-zh.webp" width="100%" alt="Shot42 随心截取，只分享你想分享的。示例登机牌上的乘客姓名已打码，下方是截图工具栏和五种打码样式。">
</h1>

<p align="center">
  <strong>在 Mac 上截图、录屏和打码，在 iPhone 上拼长图、做标注。</strong><br>
  图片和视频都在本机处理。<a href="iOS/README.md">了解 iPhone 版 →</a>
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/homebrew-shot42/releases/download/v0.4.17/Shot42-0.4.17-macOS-arm64.dmg"><img src="Docs/Readme/download-zh.svg" width="164" height="44" alt="下载 Shot42 0.4.17 Mac 版（DMG）"></a>
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/homebrew-shot42/releases/tag/v0.4.17">v0.4.17 内测版与更新说明</a> &nbsp;·&nbsp; Apple 芯片 Mac &nbsp;·&nbsp; macOS 14 或更高版本 &nbsp;·&nbsp; 中英文界面
</p>

## 在 Mac 上安装

已安装 [Homebrew](https://brew.sh/) 的用户可以打开「终端」，运行下面的命令。安装包来自[公开分发仓库](https://github.com/Answer42Answer/homebrew-shot42)，无需登录 GitHub。

```sh
brew install --cask answer42answer/shot42/shot42
# 后续通过 Homebrew 命令行更新至最新版：
brew update && brew upgrade --cask --greedy answer42answer/shot42/shot42
# 若连接 GitHub Release 下载慢或中断，可临时切换到阿里云 OSS 镜像兜底（同样校验 SHA-256）：
HOMEBREW_SHOT42_MIRROR=oss brew update && HOMEBREW_SHOT42_MIRROR=oss brew upgrade --cask --greedy answer42answer/shot42/shot42
```

也可以点击上方按钮下载 DMG，把 **Shot42** 拖入「应用程序」，再从那里打开。

### 在客户端内更新

1. 点击 **Shot42 → 检查更新…**，或点菜单栏的 Shot42 图标，选择「检查更新…」。
2. 有新版本时，确认下载。保存好手头的工作后，选择安装并重启。

需要更新提醒时，在 **设置 → 关于** 开启「每天自动检查更新」。这项功能默认关闭，开启后仍由你决定何时安装。

**0.4.3 检查更新一直转圈？** 可以先用上方的 DMG 手动升级一次。从 0.4.4 起，手动检查更新时，主地址超过 5 秒未响应会自动尝试备用地址。检查失败时会显示域名和错误详情，便于交给公司网络管理员排查。

**还在使用 0.4.2 或更早版本？** 先退出旧版，通过 DMG 手动安装一次 0.4.3 或更高版本，之后就能在客户端内更新。

<details>
<summary><strong>偏好设置与权限</strong></summary>

从 Safe Shot 升级时，原有设置和自定义快捷键都会保留。

首次截图或录屏时，按系统提示允许屏幕录制。需要录制讲解时再授权麦克风。直接打开本地图片做标注，无需屏幕录制权限。

</details>

公开预览版使用临时签名，未经 Apple 公证。macOS 可能阻止首次打开，升级后也可能需要重新授权。[查看 Apple 的安全打开说明](https://support.apple.com/zh-cn/102445)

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

## iPhone 版 Shot42

在相册里滑选多张图片，点「自动长截图」去掉重复区域。也可以选择纵向或横向拼接，点接缝分别拖动两侧图片，手动对齐。分享前，直接在图上涂抹打码、输入文字或添加水印。

iPhone 应用和「照片」分享扩展支持 iOS 17 及更高版本，目前通过 [Xcode 工程](iOS/Shot42.xcodeproj) 构建安装。[查看手机版使用与构建说明](iOS/README.md)。

---

<p align="center">
  <a href="Docs/Guide.zh-CN.md">完整使用指南</a> &nbsp;·&nbsp; <a href="Docs/Development.md">开发与发布</a> &nbsp;·&nbsp; <a href="https://github.com/Answer42Answer/homebrew-shot42/releases">历史版本</a><br>
  <sub>答案42 · Answer42</sub>
</p>
