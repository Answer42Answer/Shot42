# Shot42 开发与发布

[中文首页](../README.zh-CN.md) · [English](../README.md) · [使用指南](Guide.zh-CN.md)

## 版本与发布

0.4.0 之后的常规发布按 0.4.1、0.4.2 等顺序递增。仅在项目负责人明确确认大迭代时升级至 0.5.0。完整约定见 [AGENTS.md](../AGENTS.md)。

正式发行按[签名和公证说明](Distribution.md)执行。先用 `./script/notarize.sh --check` 检查 Developer ID Application 和钥匙串配置，再用 `./script/notarize.sh --release` 构建、签名、公证并验证安装包。单独运行 `./script/package_dmg.sh` 仅打包本机开发版，不能作为公证发行包。

## 本地构建

SwiftPM 工程，最低部署目标 macOS 14，建议 Xcode 26 或更高版本。在本机使用 Xcode 27.2。SwiftPM 会从 GitHub 下载固定版本的 Sparkle 更新框架并校验 SHA-256。双击 `Run Shot42.command` 或执行以下入口。日常使用直接打开已构建的 App，无需每次编译。

```sh
./script/build_and_run.sh --verify
```

脚本依次运行 C 回归、XCTest 和 Release 构建，嵌入并签名 Sparkle，正常退出本目录中旧版本，打包图标与 Info.plist，签名并校验启动进程。若有编辑或贴图任务，先保留或完成任务。可选参数包括 `--build-only`、`--settings`、`--logs`、`--debug` 和主动发起系统权限请求的 `--request-access`。Codex 的 Run 动作使用同一脚本。

本机采用 Apple Development 开发签名，未公证，供本机验收。登录启动默认关闭。构建脚本先签名并校验候选包，确认它满足原包的签名要求后再正常退出旧进程并替换。已有编辑任务时可以取消退出。不要将其他证书或临时签名直接覆盖已授权的构建。

脚本优先使用环境变量 `SAFE_SHOT_SIGN_IDENTITY`，其次读取工程根目录中不入库的 `.safeshot-signing`（单行、40 位十六进制签名身份指纹）。私钥由本机钥匙串管理。新检出且无配置时才会以 ad hoc 方式首次构建。后续重新编译可能需要重新授权，详见[本机签名实测](Verification/Signing.txt)。

## 测试与界面检查

在项目根目录按需执行以下命令。后两项会打开调试应用并自动操作测试窗口。

```sh
./script/check.sh
xcrun swift test
SAFE_SHOT_LIVE_TEST=1 xcrun swift test
./script/review.sh
./script/review.sh --web
```

常规测试跳过可选的双屏采集测试。使用 `SAFE_SHOT_LIVE_TEST=1 ./script/build_and_run.sh --verify` 可同时运行双屏测试、构建和启动。实时测试只在已有相应权限时运行，只包含测试进程创建的窗口。界面回归使用独立 Debug 包、虚构登机牌和独立偏好设置，图片和日志留在 `.build/review-*`。加 `--web` 后还会访问 Swift.org 的公开网页。[原离线 HTML 体验版](../Preview/Shot42.html)保留在 Preview 中，与 macOS 发布包分开。

## 更新首页配图

在有图形会话的 Mac 上安装好 `cwebp` 后，从项目根目录手动运行 `./script/readme_assets.sh`。脚本链接当前版本的截图工具栏、打码和剪辑组件，在壁纸层背后绘制虚构的登机牌和合成视频。它只按自建窗口的编号取图。普通启动、构建和测试都不会执行这一步。

检查 [Docs/Readme](Readme) 中的两张封面、纹理样例与剪辑图。确认两排工具的玻璃底板、打码范围、播放器画面和时间轴都清晰可见。下方的历史验收截图单独保留。

## 项目资料

- [外观与图标](Appearance.md) · [交互设计](Design.md) · [历次界面截图](Screenshots)
- [截图验收](Verification.md) · [录屏与剪辑验收](Recording.md) · [签名与公证](Distribution.md)
