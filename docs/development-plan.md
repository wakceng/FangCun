# 方寸开发方案与阶段边界

需求基线：`需求分析/方寸-需求分析.md` v0.5（2026-11-03）。本轮用户已要求开始代码，需求文件中的旧阶段声明只作为历史记录。

## 技术结构

- **Swift + AppKit + SwiftUI**：AppKit 管理菜单栏、事件与窗口生命周期，SwiftUI 构建可见的状态面板和四页设置；不引入浏览器运行时或常驻网络服务。
- **FangCunCore**：布局几何、19 项动作键位、监测数据/解码及统一风扇 RPM 范围校验；不包含硬件写入。
- **SMCBridge**：小型 C / IOKit 只读桥，封闭 AppleSMC 包结构和命令；只导出打开、读取元数据、读取值、关闭。
- **FangCun**：AppModel 协调模块，单个串行工具队列共用采样，Carbon 注册确切快捷键，Accessibility 操作当前窗口，系统通知更新显示器。
- **构建分发**：SwiftPM → arm64 应用包 → DMG；默认本地开发签名，显式 `developer-id` 发布路径可使用本人证书及已有公证凭证，详见 [distribution.md](distribution.md)。脚本源码已补齐，实际签名、公证与跨机验收仍需完成。

模块关闭即释放其工作：监测关闭取消唯一计时器并关闭 SMC 连接；窗口功能关闭注销快捷键；屏幕列表只按事件更新。菜单和设置复用同一快照；过期读数不会显示为新数据。退出清理观察者、采样及快捷键。

AppleSMC 为非公开硬件接口。当前候选传感器是探测起点，并非机型兼容白名单或已确认的芯片温度定义。当前版本按可读数据运行，诊断保留来源，任何机型支持声明都必须附逐项实测。

## 阶段一：可运行开发起点（本轮）

- [x] 原生菜单栏、设置、独立监测/窗口开关。
- [x] 完整 19 项窗口动作、Magnet 基准快捷键、冲突反馈。
- [x] 可用区域和横竖屏布局、多屏坐标、恢复历史的第一版语义。
- [x] CPU/GPU 候选温度与单/双风扇只读数据模型、未知/失败/权限状态。
- [x] 事件驱动显示器清单及鼠标所在屏幕选择。
- [x] 核心校验、应用打包与开发 DMG 脚本。
- [ ] 实际窗口按键与 Magnet 对照、多屏/休眠交互验收。

## 阶段二：亮度控制

实施细节见 [brightness-design.md](brightness-design.md)。先通用硬件适配，再记录个别连接链路例外，不等待用户收齐型号。

- 原生亮度媒体事件与实际系统功能键绑定分别识别；普通功能键不无条件接管。
- 每次按下选择鼠标所在屏，内置屏走原生背光能力，外屏走 DDC/CI 等硬件链路。
- 事件回调仅选择目标并排队，慢速 I/O 不阻塞输入线程；连续按键合并请求。
- 有限探测与失败退避，热插拔/唤醒重置；后端未实现、设备不支持、暂时失败分开报告。
- 硬件不支持时原文提示，不调其他屏、不使用软件遮罩或 gamma 调暗。
- 在 USB-C、HDMI、双外屏与 MacBook 内外屏上逐项验证目标及变化。

## 阶段三：风扇控制服务

当前本地调试版已加入按需的管理员授权会话、窄风扇写入接口、写后读回及独立恢复进程。控制组件随应用打包，不注册永久服务；正式发行仍需迁移至匹配签名的 SMAppService 服务。实际风扇写入和下列故障恢复仍需授权后逐项验收，不能以模拟测试代替。

1. 随应用打包的独立特权辅助服务，按需使用系统服务管理注册、批准。应用与服务使用匹配签名；按连接的 audit token 和签名身份验证调用者，拒绝任意 SMC 写入接口。
2. 只接受恢复自动、读取控制状态、统一固定 RPM 这类窄请求。服务端再次验证有限非负目标、风扇数量、动态支持范围和所有风扇范围交集，不静默逐风扇截断目标。
3. 所有风扇写入后读回模式与目标，分别反馈实际 RPM。部分写入失败时请求全部恢复；只有确认成功才显示自动，无法核实显示未知。
4. 默认自动；目标只存在当前会话内存，不持久化或在重启/唤醒后重放。收起界面不结束手动模式，也不设自动结束倒计时。
5. 用户退出、休眠前和唤醒后请求并验证自动；用户退出若无法确认恢复，要显示可操作结果，不能静默宣称成功。
6. 连接失效、前台崩溃由服务执行恢复；心跳只判断客户端存活，不作为正常手动模式的固定时长限制。服务自身崩溃必须另有独立恢复设计与故障注入验证，不能只依靠同一进程的退出钩子。
7. 覆盖正常退出、强制退出、服务失联/崩溃、休眠唤醒、重启、部分风扇写入失败；逐项记录恢复读回。应用或服务不能确认状态时保持未知状态。

## 阶段四：资源与分发验收

- Release 构建，合计所有方寸进程，自动/手动分别测 10 分钟，记录 CPU 平均/峰值和统一 footprint 口径的内存。
- 单独测界面、连续按键、重连、唤醒；观察至少 1 小时及反复开关后的回落与增长趋势。
- 需求中的 ≤0.5% CPU / ≤60 MiB 是候选预算，当前没有达标结论。
- 在另一台目标 Apple Silicon Mac 拖入 Applications、推出 DMG 后独立运行，验证按需授权与硬件功能。
- 正式公开发行使用 Developer ID、Apple 公证和默认 Gatekeeper 安装流程；不通过脚本清除隔离属性或修改系统安全设置。

## 一手接口资料

- [Apple：AXUIElementSetAttributeValue](https://developer.apple.com/documentation/applicationservices/1462091-axuielementsetattributevalue)
- [Apple：IOConnectCallStructMethod](https://developer.apple.com/documentation/iokit/1514240-ioconnectcallstructmethod)
- [Apple：CGEvent event tap](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:))
- [Apple：SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- [OSHI：AppleSMC 协议资料](https://github.com/oshi/oshi/blob/master/oshi-core/src/main/java/oshi/util/platform/mac/SmcUtil.java)

当前源代码为独立实现，无第三方源代码或二进制依赖；资料链接不代表 Apple 对非公开 AppleSMC 接口的兼容承诺。
