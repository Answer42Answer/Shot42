# Shot42 for iPhone

iOS 17+ · 简体中文 / English · 本机图片编辑

## 选图与拼接

在「最近项目」或「屏幕快照」里选图，顶部会显示已选张数。选一张时，点底部「编辑图片」。选两张及以上时，直接点「自动长截图」「纵向拼接」或「横向拼接」，即可进入对应的编辑界面。

同一个相册里，轻点可选中或取消一张，横划可连续选择，接着往下拖可跨行选图。回划缩小范围，从已选照片起手可批量取消。直接上下滑动仍然滚动相册。

首次打开相册时，iOS 会询问照片访问权限。允许部分或全部照片后，就能在授权范围内点选和滑选。拒绝访问时会自动使用系统选图器，仍可逐张点选多张图片。

轻点下方缩略图可以移除单张，长按拖动可以改顺序。点右上角的「清空」可以重新选择。也可以在系统「照片」中分享图片给 Shot42。

- **自动长截图**会比较图片内容，尝试按上下文重新排序，再消除重复区域。相邻截图最好保留几行相同的文字。连续性不足时，应用会保留两个边缘，用橙色标记。点「排序」可改回选图顺序或重新排列。
- **纵向拼接**与**横向拼接**按选择顺序排列。点击任意接缝，分别拖动两侧图片。上图往下推、下图往上推可以去掉多余部分，反向推可以恢复。横图沿左右方向操作。可以隐藏参考线、保留原边、重置或切换到上一处与下一处。
- 确认后可撤销或重做。接缝标识不会出现在导出图片里。完成拼接后可直接保存，或点「标注」打码、写字、画箭头、裁剪和加水印。添加标注或裁剪后需要先撤销相应改动再调整接缝，以免遮挡错位。
- 长截图从顶部开始预览。底栏左侧放编辑工具，右侧可以复制、分享或保存。分享扩展支持保存和复制。右上角可以撤销或重做，左上角关闭时可在按钮下方确认是否放弃未保存的修改。
- **保存后清理**会在自动长截图成功另存到相册后询问是否保留原图。默认保留。确认删除时只处理本次选中的原图，新长图会保留。复制、分享、单图编辑、普通纵向或横向拼接不会触发清理。若没有访问或删除原图的权限，或照片已经发生变化，应用会保留原图。

## 在图片上编辑

- **安全打码**支持单指涂抹、点按和粗细调节。每一笔可单独撤销。导出前放大检查，确保笔迹完整覆盖需要遮挡的内容。
- **矩形和箭头**画好后即可移动。拖动框内或箭身调整位置，拖动圆点改变大小或方向。双指可缩放画布。
- **文字**点图输入，点「完成」或键盘确认键落字。轻点已有文字可以重新输入，拖动文字移动位置。
- **水印**支持单个、平铺、斜铺和竖铺。铺满时可以调整角度和间距，文字与 Logo 共用相同布局。裁剪后水印以保留的区域为准。

## Build and verify

Open [Shot42.xcodeproj](Shot42.xcodeproj), select the **Shot42** scheme, then run on an iPhone or simulator. For a physical device, choose a development team for the app and Share extension. The target uses the existing C pixel routines and shares Swift files with the Mac app. No additional packages are needed.

The app accepts up to 40 photos. Large imports and very long composites are scaled to stay within the image budget. The share extension uses a smaller budget. Tap and swipe selection share a single PhotoKit grid with limited or full library access. If access is denied, the system picker opens automatically for individual taps. Saving requires permission to add photos. It has no microphone or screen recording component.

The editor opens at the top of a long screenshot. After Save to Photos succeeds in Auto stitch, you can keep the originals or confirm deletion of just the source photos. Copy and Share never trigger deletion.

The default interface language is Simplified Chinese. Open Settings → 语言 / Language to choose English. System picker controls follow iOS language preferences. The share extension has its own preferences.

- Run `swift test --filter PhotoJoinTests` at the repository root on a Mac for ordering, pixel, seam, privacy and localization checks.
- Run the Shot42 scheme’s UI tests on an iPhone simulator with the default sample photos. The album tests exercise swipe selection with simulator-only authorization, select photos in the system picker, clear and reselect, and open the editor through Edit image, Auto stitch, Vertical and Horizontal. Other tests cover drag gestures, uncertainty handling, undo, annotation, cropping, settings and English watermark controls. Debug builds accept `--shot42-check` for an explicit synthetic fixture. Release builds exclude the fixture and the launch switch.
- The cleanup UI test requires a separate simulator named with the prefix `Shot42-Cleanup-QA-`. It creates its own images, tests keeping the originals, canceling the system request and confirming deletion, then checks that all outputs and unrelated photos remain.
- On device, also check a real album import, a Photos share, saving a new copy and checking the result in Photos. These steps require the device owner’s selected images and consent.
