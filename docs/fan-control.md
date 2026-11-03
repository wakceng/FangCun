# 手动风扇控制实现

此版本提供 Apple Silicon 上统一的固定目标 RPM。目标必须同时满足所有风扇实时报告的最小/最大范围；不逐个截断，实际 RPM 与目标分别展示。仅在用户主动授权并应用后写入，不保存手动目标，不在启动或唤醒时重新应用。

## 当前本机调试路径

当前开发环境只有 ad-hoc 签名，应用固定在本机 `Debug.noindex/FangCun.app`。Apple 的 `SMAppService` 头文件对包含 LaunchDaemon 的应用要求公证，因此本轮没有注册一个假定可用的常驻 root 服务，也不要求把调试应用复制到“应用程序”。

本机调试版使用已经废弃的 `AuthorizationExecuteWithPrivileges`，仅由“启用手动控制”按钮触发系统管理员授权。它启动随应用签名的 `FangCunFanHelper`，通过私有的继承双向管道通信，不建立公开 socket 或 Mach 服务，不安装后台守护进程。授权与探测本身不写入硬件，用户随后点击“应用”才设置目标。

**这是一条实验性的本机开发路径，不是正式分发方案。** 调用前后会核验完整应用签名、固定的嵌套组件路径及封存在 Info.plist 中的 helper CDHash。由于初次授权仍通过用户可写目录中的路径执行，检查与执行之间的替换竞态无法由这些检查完全消除；不能宣称已经实现了正式发行所需的权限边界。正式分发应迁移为经过签名、公证的 SMAppService helper，并验证通信双方的代码身份。当前代码没有运行 sudo/AppleScript，也没有修改系统安全策略。

## 写入与恢复

- SMC 桥不导出任意键写入。仅导出有 root 身份检查的风扇统一设置与恢复；重新探测风扇数量、模式、目标数据类型及实际范围。
- 首次写入之前先验证全部风扇；所有目标写入及模式切换读回后才显示手动成功。任何部分失败都尝试恢复自动。
- 恢复不依赖 Ac、Mn、Mx、Tg 全部可读：使用新读取的有界 FNum 或该进程此前验证的数量，仍尝试清除各模式。仅当模式及 Ftst 已读回自动，才清理残留目标；被系统忽略的模式命令不能导致手动目标 0。
- 用户退出、休眠和会话断开时恢复；唤醒不重新应用目标。失败或无法确认时保留未确认状态，不把发出命令等同于完成。
- 不接管其他工具已经开启的手动模式。若方寸拥有的模式或目标被外部改变，停止维持该目标并尝试恢复自动，不与其他工具反复争夺。

## 独立保护进程

显式授权后的控制组件创建一个独立保护进程；它必须先探测并确认可用，主控制组件才能进行写入。手动期间通过心跳确认应用、控制组件和保护进程仍有响应。

控制组件在任何 Security、CoreFoundation、IOKit、XPC 初始化之前，先通过 Mach 实际查询确认只有一个线程，再由已加载的授权镜像派生独立保护进程。子进程建立自己的只读 SMC 连接，父进程恢复并验证授权会话后，只有明确的设置请求才允许进入手动写入。若运行时已存在其他线程则拒绝启动，避免在初始化过的多线程框架进程中派生。不会复制或重新执行一个新程序，也不修改 AMFI/Gatekeeper 策略。

初版曾尝试运行临时复制的 ad-hoc 保护组件，实际系统日志记录 AppleMobileFileIntegrity 错误 -423 和 AppleSystemPolicy 拒绝，这就是当时 UI 仅显示连接错误 32 的原因。现已移除该路径；启动按阶段返回具体错误。组件先发送 PID，应用使用一个 64 KiB 的脱离线程对该确切子进程执行一次内核等待，不轮询、不等待其他进程，也不阻塞主线程，覆盖启动失败后的回收。

收到失联或超时后，保护进程先核对控制进程的 PID 与出生时间，再停止该确切进程，防止其在恢复自动后继续发出旧的手动写入，然后尝试恢复。授权会话经核验后把实际/有效身份统一为 root，普通用户进程不能同时向这两个保护进程发信号。保护进程自身故障、系统强制终止及硬件 IPC 永久卡住仍不能由会话式保护保证恢复；正式发布需要 launchd 恢复机制及相应实机故障测试。

## 验证范围

`bash scripts/check-fans.sh` 可重现 **203 项**模拟检查（94 项桥、78 项保护进程、31 项会话协议），编译采用 `-Wall -Wextra -Werror`。所有 SMC 事务和测试信号均替换为假实现，不执行管理员授权或真实风扇写入。覆盖范围、权限、双风扇部分失败、独立恢复、被忽略的自动/手动模式、延迟目标读回、完整写入元数据、EOF 后先停止旧进程再恢复、出生时间不匹配、恢复失败、启动阶段错误、总 RPC 时限及精确子进程回收等。

本机 M2 的只读探测已报告一个风扇、1700–4500 RPM、自动模式。实际非 root 的只读启动诊断已通过单线程查询、派生及独立 SMC 连接。build 7 的用户授权会话已就绪，但一次 1800 RPM 设置未通过模式/目标确认并触发回滚；随后只读探测为 mode 0、target 1700，确认恢复自动。不能将这次失败算作手动控扇通过。

build 8 在用户完成管理员授权并明确允许测试后，1800 RPM 设置成功。实际菜单面板显示“手动风扇模式”，SMC 实际转速为 **1800 RPM**。随后通过正常 ⌘Q 退出测试恢复流程；独立只读探测确认 **mode 0、target 1700 RPM、actual 1690.29 RPM**，恢复系统自动成功。实际 RPM 略低于最小目标是原始测量值，不强行截断。休眠、强制退出、保护进程崩溃仍只经过模拟检查，不能由本次正常退出测试推定通过。

build 8 已补正写入数据包同时携带查询到的类型与长度，并基于读回状态触发控制交接：写命令成功但模式/目标不生效也会进入 Ftst 路径；交接后按 0.1 秒间隔有限确认，保留目标自身的异步稳定时间，整个设置序列最多 8 秒，短于独立保护进程租约。任何模式切换前必须确认已有目标为正且在范围内，避免预写失败后进入手动零目标。失败诊断保留回滚前的阶段、风扇、模式、目标及 Ftst 读数。真实手动设置、1800 RPM 实际反馈和正常退出恢复已按上段验证；真实休眠、强制退出、保护进程崩溃及其他机型仍需受控验收。

## 技术来源

- Apple 本地 SDK：`Security/Authorization.h` 对已废弃接口及私有管道的定义；`ServiceManagement/SMAppService.h` 的签名、公证和注册边界。
- [Apple SMAppService daemon 文档](https://developer.apple.com/documentation/servicemanagement/smappservice/daemon%28plistname%3A%29)。
- [Stats 的 AppleSMC 实现](https://github.com/exelban/stats/blob/master/SMC/smc.swift)：用于核对非公开键名、类型、Ftst 控制交接及读写协议事实。本项目实现了窄 C 接口、会话协议、范围验证、回滚和保护进程；本轮比对未发现大段直接移植的证据，但不以此作法律上的独立性保证。

本轮按用户要求复核 [FanBar](https://github.com/helson-lin/FanBar) 的确切提交 `be82752369cdcb553f49dbab0c5f71081a7de1fd`：

- [AppleSMC.c](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/Sources/AppleSMC/AppleSMC.c) 的写入包同时填入元数据类型和长度。
- [SMCFanDriver.swift](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/Sources/FanBarHelper/SMCFanDriver.swift) 的模式探测、Ftst 交接及部分失败回滚；[共享时序](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/Sources/FanBarShared/FanBarHelperProtocol.swift) 当前为 0.5 秒初始稳定、10 秒解锁期限。
- FanBar 主体为 GPLv3，其 [第三方说明](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/THIRD_PARTY_NOTICES.md) 说明 Apple Silicon 控制研究来自 MIT 的 [macos-smc-fan](https://github.com/agoodkind/macos-smc-fan)。另已阅读上游当前 `FanController.swift` 与研究记录。

这些来源用于核对互操作行为，开发中也接触过其源码。当前比对未发现完整移植 FanBar 模块或大段直接复制的证据；这不能排除改写或代替对 GPL 衍生关系的判断。方寸的 C 控制流程、总期限、读回条件、诊断及保护进程与所核查实现存在差异；FanBar 的 10 秒逐风扇解锁期限没有原样采用，本版本的独立保护租约要求设置总期限更短。传感器候选目录另与 Stats、OSHI 资料存在重叠，其中 GPU 候选前 15 项与 OSHI 当前列表顺序一致。完整来源、保守保留的 MIT 声明及审计边界见 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)；致谢不能替代对任何实际复用代码的许可义务。
