# 方寸图标 · 双折光环

两段圆润的折面错位围合，中心保留一块方形留白。轻微倾斜让静态图形呈现流动感，也与窗口、屏幕的空间关系形成联系。

- **应用图标**：紫蓝渐变底，两片白色与冰青色折面，细微投影提供层次。1024 px 主图；16–1024 px 各尺寸从路径独立绘制。
- **菜单栏图标**：保留两段折面的轮廓，18 pt、2.1 pt 线宽的透明矢量模板，静态显示。由系统模板着色适配浅色、深色与选中状态。
- **可编辑源文件**：`AppIcon.svg`、`MenuBarIcon.svg`；`GenerateIcons.swift` 负责原生绘制与资源导出。全部路径由项目自身定义，不依赖字体、第三方图标或位图生成服务。

重新导出：在项目根目录执行 `bash scripts/generate-icons.sh`，再执行 `bash scripts/build-app.sh` 接入本机应用。

运行资源为 `Resources/FangCun.icns` 与 `Resources/MenuBarIcon.pdf`。`AppIcon.png` 保留独立主图，`IconPreview.png` 用于检查深浅背景和小尺寸。预览图不打包到应用，也不会参与常驻刷新。
