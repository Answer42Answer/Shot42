# Safe Shot 的 macOS 发行流程

日常开发沿用 `./script/build_and_run.sh --verify` 和本地开发签名。发行脚本从源代码另建应用，不覆盖正在使用的开发包，不修改屏幕或麦克风的系统授权。

## 在发布用的 Mac 上配置一次

1. 在 Xcode → Settings → Apple Accounts 选中 Apple Developer Program 的团队，进入 Manage Certificates。由账户持有人创建 **Developer ID Application**，或导入团队已签发的证书及其配对私钥。请保留已有证书。若有多张可用的发行证书，通过 `SAFE_SHOT_DEVELOPER_ID` 指定对应签名身份的 40 位指纹。详见 [Apple 证书指南](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)。
2. 双击 [configure_notary.command](../script/configure_notary.command)，或在终端运行 `xcrun notarytool store-credentials SafeShot-Notary`。在本机按提示输入 Apple 账户、所属团队的 Team ID 和 [App 专用密码](https://support.apple.com/zh-cn/102654)。也可使用已有的钥匙串配置，通过 `SAFE_SHOT_NOTARY_PROFILE` 指定名称。私钥、密码和验证码均留在本机。
3. 在项目根目录运行 `./script/notarize.sh --check`。它只检查签名身份和公证服务认证，不会上传应用。可用 `./script/notarize.sh --rehearse` 单独测试开发签名、强化运行时、音频输入权限、挂载和复制。演练包仅留在 `.build`，不能发布。

## 创建发行包

按 [版本规则](../AGENTS.md) 检查版本和构建号，提交本次发行代码，确保工作区干净，使用以下命令。

```sh
./script/notarize.sh --release
```

脚本运行回归测试并构建 Release，使用 Developer ID Application、强化运行时和 Apple 时间戳签名。只启用录音所需的音频输入授权。第一次提交应用压缩包，Apple 接受后将公证票据附到应用。再用 `package_dmg.sh` 打包，签名并公证 DMG。两个票据都随安装包交付。详见 [Apple 公证工作流](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)。

审核超过 30 分钟或网络中断时，在相同提交上重新运行即可继续查询已保存的提交编号。若 Apple 拒绝，请检查 `.build/notary-*/` 中的审核日志，修复后提交再构建。只有通过签名、票据、Gatekeeper、安装副本和系统分发检查的 DMG 会复制到 `dist`。脚本不会向 GitHub 发布。

## 发布和复验

在原私有仓库使用对应提交创建版本标签和 Release。仅上传已验证的 DMG。发布后重新下载到其他目录，比对 SHA-256，并在对应源码版本运行 `./script/verify_distribution.sh 下载文件路径`。不要移除下载隔离属性或修改系统安全设置。首次打开时系统仍可能确认下载来源，屏幕与麦克风权限由用户按需授予。
