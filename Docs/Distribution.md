# Shot42 的 macOS 发行流程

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

## 公开预览版

本机开发版通过 `./script/build_and_run.sh --verify` 使用原有开发证书。不要公开这个副本，开发证书的元数据可能包含姓名和邮箱。需要保留这台 Mac 的开发签名时，请继续通过本地脚本升级。应用内下载对应的是公开版本。

运行 `./script/package_preview.sh --adhoc` 生成单独的临时签名预览包。此包未经 Apple 公证，首次打开可能受阻，换版可能需要重新授权。仅作为预发布版分发。使用下面的相同流程生成更新清单与配方，第一步传入实际生成的预览 DMG 路径。

## 发布和复验

源码仓库 `Answer42Answer/Shot42` 已在 GitHub 公开开源。独立的公开分发仓库 [Answer42Answer/homebrew-shot42](https://github.com/Answer42Answer/homebrew-shot42) 只提交下载说明、`appcast.xml`、`docs/appcast.xml`、`docs/.nojekyll` 和 `Casks/shot42.rb`。DMG 只作为 GitHub Release 附件上传。

1. 安装包完成后，在本机执行 `./script/prepare_updates.sh dist/Shot42-版本-macOS-arm64.dmg 更新说明.txt`。当前支持 Apple 芯片。脚本用钥匙串账户 `studio.safeshot.mac.updates` 为 GitHub 主清单与阿里云 OSS 兜底清单（`oss/appcast.xml`）签名，复核公钥、签名、构建号、版本和附件地址。保管好该账户的密钥。私钥不要提交、上传或随安装包分发。
2. 使用独立克隆的公开仓库创建 `v版本号` 的 Release，上传 DMG。预发布构建使用 `--prerelease`，在 Release 和首页披露签名与公证状态。先匿名重新下载，核对 SHA-256。正式版还要运行 `./script/verify_distribution.sh 下载文件路径`。
3. 如需同步阿里云 OSS 兜底镜像，运行 `./script/publish_oss_mirror.sh dist/Shot42-版本-macOS-arm64.dmg 临时目录/oss/appcast.xml`（使用本机 `~/.ossutilconfig`，凭据不入库；脚本会自动回下并核对 DMG 与 `appcast.xml` 的校验和）。
4. 将生成的 `Casks/shot42.rb`、`appcast.xml`、`docs/appcast.xml` 和 `docs/.nojekyll` 原样复制到分发仓库，更新下载说明，逐个暂存，核对文件列表。推送到 main 后等待 GitHub Pages 从 main 的 `/docs` 构建完成，检查 [主地址](https://raw.githubusercontent.com/Answer42Answer/homebrew-shot42/main/appcast.xml) 和 [备用地址](https://answer42answer.github.io/homebrew-shot42/appcast.xml) 均与本地文件逐字节一致。不要直接编辑已签名的 XML。更新前递增构建号，Sparkle 用它判断新旧。
5. 用 `brew install --cask answer42answer/shot42/shot42`（或带 `HOMEBREW_SHOT42_MIRROR=oss` 兜底）验证安装。运行 `./script/check_update.sh 路径/Shot42.app current` 核对最新版识别。将末尾参数改成 `upgrade` 可在临时旧构建中自动确认并验证下载、替换、重启。测试驱动只编译到临时目录，不会随产品分发。不要移除隔离属性或修改系统安全设置。
