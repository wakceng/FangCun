# 第三方参考资料与许可声明

核查日期：2026-11-03。

方寸的开发参考过下列公开项目、硬件研究和接口资料。本文件记录已核查的来源，并保守保留相关 MIT 声明；它不证明所有实现都具有法律上的独立性，也不替代对实际复制、改写或衍生关系的判断。

方寸采用 MIT，授予的权利仅限项目有权授权的部分，不覆盖第三方作品。任何实际复用的第三方内容仍受其原许可约束。添加致谢或 MIT 文本不能将实际源于 GPL 的衍生代码改为 MIT 许可。

## FanBar：界面与硬件实现参考

- 项目：[helson-lin/FanBar](https://github.com/helson-lin/FanBar)
- 本次比较的提交：`be82752369cdcb553f49dbab0c5f71081a7de1fd`
- 上游许可：[GNU GPL version 3](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/LICENSE)
- 上游第三方声明：[THIRD_PARTY_NOTICES.md](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/THIRD_PARTY_NOTICES.md)
- 核查的硬件实现：[AppleSMC.c](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/Sources/AppleSMC/AppleSMC.c)、[SMCFanDriver.swift](https://github.com/helson-lin/FanBar/blob/be82752369cdcb553f49dbab0c5f71081a7de1fd/Sources/FanBarHelper/SMCFanDriver.swift)。

开发中参考过 FanBar 的界面组织方式，并阅读其硬件控制源码，核对 AppleSMC 写入报文的类型/长度字段以及手动模式交接行为。这不是未接触上游源码的洁净室开发流程。

当前文件、连续代码片段和关键控制流程比对未发现完整移植 FanBar 模块或大段直接复制的证据；相同部分主要是系统 API 调用形式、硬件键名、数据格式和通用界面写法。此结果不能排除改写，也不能保证没有 GPL 义务。方寸没有把 FanBar 列为包依赖，但没有链接依赖同样不能证明不存在衍生关系。若后续发现实际复用了受 GPL 保护的表达，应按相关 GPL 条款重新评估和处理，不能以本文件的致谢代替履约。

## macos-smc-fan：Apple Silicon 风扇控制研究

- 项目：[agoodkind/macos-smc-fan](https://github.com/agoodkind/macos-smc-fan)
- 官方许可及完整法律说明：[LICENSE.md](https://github.com/agoodkind/macos-smc-fan/blob/main/LICENSE.md)
- 官方研究记录：[docs/research.md](https://github.com/agoodkind/macos-smc-fan/blob/main/docs/research.md)

开发中参考了其公开研究涉及的风扇模式、Float32 RPM、`Ftst` 交接与等待行为；FanBar 也在第三方声明中标明此研究来源。为保守保留出处，附其 MIT 声明。此授权不授予 Apple 硬件、协议、固件或商标的权利，完整范围见上游说明。

### MIT License

Copyright (c) 2026 Alexander Goodkind <alex@goodkind.io>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Stats：传感器目录与 AppleSMC 资料

- 项目：[exelban/stats](https://github.com/exelban/stats)
- 官方许可：[LICENSE](https://github.com/exelban/stats/blob/master/LICENSE)
- 核查的 AppleSMC 资料：[SMC/smc.swift](https://github.com/exelban/stats/blob/master/SMC/smc.swift)

方寸的传感器候选地址及 AppleSMC 调研参考过 Stats 相关资料；FanBar 亦声明其跨代传感器目录来自 Stats。候选目录和协议格式存在重叠，不能仅因键名是技术事实就笼统声称整个目录与第三方无关。为保守保留来源，附项目许可，并保留所核查 SMC 源文件的版权年份。

### MIT License

Copyright (c) 2019 Serhiy Mytrovtsiy

SMC/smc.swift: Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## OSHI：AppleSMC 资料与 GPU 候选地址

- 项目：[oshi/oshi](https://github.com/oshi/oshi)
- 官方许可：[LICENSE](https://github.com/oshi/oshi/blob/master/LICENSE)
- 核查的实现：[SmcUtil.java](https://github.com/oshi/oshi/blob/master/oshi-core/src/main/java/oshi/util/platform/mac/SmcUtil.java)

方寸的 AppleSMC 调研记录引用了 OSHI。本次核查还发现，`Sources/FangCun/Monitoring/SMCMonitor.swift` 中 GPU 候选地址的前 15 项与上游 `SMC_KEYS_GPU_TEMP_AS` 的 15 项顺序一致，方寸另增加 `Tg0U`。因此将此目录明确记录为参考来源，并保留 MIT 声明；不能用没有相同完整函数来排除目录的来源关系。

### MIT License

Copyright (c) 2010-2023 The OSHI Project Contributors: https://github.com/oshi/oshi/graphs/contributors

SmcUtil.java: Copyright 2016-2026 The OSHI Project Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## 核查边界

本轮使用现有 FanBar 固定提交进行完整文件散列、去注释 token 连续片段和关键函数人工比较，并读取上述上游官方许可与相关源码。没有把第三方代码加入方寸的包依赖，也没有运行第三方应用或安装脚本。比较不覆盖所有历史版本、所有可能的来源、改写表达的法律判断或界面外观的权利问题。后续若直接复用第三方代码、资源或目录，应更新对应来源和许可记录。
