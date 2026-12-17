# Safe Shot 0.2 交互取舍

## 截取

[Shottr 的像素放大与缩放操作](https://shottr.cc/)适合精确对齐。Safe Shot 在首次框选和拉动控制点时显示以目标像素为中心的放大镜。键盘方向键一次移动 1 个源像素，按住 Shift 移动 10 个。独立编辑器中，⌘0 对应原始像素，⌘1 适合宽度。

[iShot 的滚动截图与多张贴图](https://www.better365.cn/ishot.html)让查阅资料和标注可以连续进行。这里把拼接结果交回同一个编辑器，贴图仅接收扁平化后的图像。多屏分别计算原点与像素密度，每次在一块屏幕上选区。

## 标注与分享

参考 [CleanShot X 的快捷预览](https://cleanshot.com/features)，最常用的复制、编辑、贴图和另存为放在预览卡片底部。拖出图片只提供处理后的 PNG。没有上传按钮，预览消失后不写截图历史。

参考 [Apple 工具栏设计指南](https://developer.apple.com/design/human-interface-guidelines/toolbars) 和 [Liquid Glass 自定义视图](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)，主栏按绘制、撤销和输出分组，属性栏随工具变化。macOS 26 起将相邻的玻璃控件放进 GlassEffectContainer，旧系统使用原生材质。降低透明度时改用实色，减少动态效果时停用面板过渡、缩放和弹簧动画。

## 隐私取舍

矩形遮挡独立于标注的绘制顺序。V 工具可以移动普通标注，已确认的遮挡只能显式撤销。每处打码保存自己的公开参数，缩小默认边距不会修改已有安全范围。样式取自固定配色或独立生成的纹理。选区尺寸、字段长度、条码和未遮挡的上下文仍可能暴露信息。
