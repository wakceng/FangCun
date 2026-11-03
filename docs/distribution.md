# 跨 Mac 分发与开发者验证

当前默认构建使用本机 ad-hoc 签名，没有 Apple 公证。另一台 Mac 从浏览器下载后，Gatekeeper 可能提示无法验证开发者，需要用户在系统设置中明确允许。这不是亮度或风扇功能错误，也不能通过修改 Info.plist、去除 quarantine 属性或关闭系统安全检查来作为发布修复。

要按 Apple 的标准流程分发，需要本人加入 Apple Developer Program，取得带私钥的 **Developer ID Application** 证书，并完成公证。MIT 开源许可不替代 Apple 的代码签名或公证。本轮只读查询当前开发环境的可用签名身份，返回 0 个有效 identity；没有创建或导出证书、读取私钥、保存账号密码，也没有构建、签名或上传应用。

Apple 仍可能显示正常的首次打开确认；签名与公证旨在解决“无法验证开发者”一类拦截，不承诺完全没有系统提示，也不代替应用功能测试。

## 本机开发

已有的本机开发命令不变：

```bash
bash scripts/dev.sh
bash scripts/package-dmg.sh
```

这两条命令会在你以后主动执行时构建应用；本轮没有执行。默认 DMG 仍命名为 `FangCun-0.1.0-dev-arm64.dmg`，明确属于未公证的开发预览，不能把它当成已完成开发者验证的正式安装包。

## 准备发行证书与公证凭证

1. 通过自己的开发者账号创建或安装 Developer ID Application 证书和对应私钥；不要把 `.p12`、私钥、账号密码放进仓库。
2. 用 `security find-identity -v -p codesigning` 查看证书的完整名称或 SHA-1 identity。脚本不会替你选择第一个证书，也不会在找不到证书时退回 ad-hoc。
3. 按 Apple 的说明，亲自在钥匙串中配置 `notarytool` 的凭证 profile。可使用 Apple ID 的 app-specific password 或团队允许的 App Store Connect API key；项目脚本只引用已经存在的 profile 名称，不创建凭证。
4. 安装可用的 Xcode 工具，确认 `xcrun notarytool` 与 `xcrun stapler` 可用。完整 Xcode 的许可由本人接受。

示例中的证书名和 profile 名称都是占位值。**下一条是以后准备好凭证后手动执行的发行命令，会构建并向 Apple 上传 App ZIP 与 DMG；本轮没有运行：**

```bash
FANGCUN_DISTRIBUTION=developer-id \
FANGCUN_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID1234)' \
FANGCUN_NOTARY_PROFILE='fangcun-notary' \
CONFIGURATION=release \
bash scripts/package-dmg.sh
```

脚本顺序如下：

1. 在构建前检查发布模式、Release 配置、有效的 Developer ID Application identity 和公证 profile 参数。
2. 先签嵌套风扇组件，再封存 helper CDHash，最后签 App。App 和 helper 都启用 Hardened Runtime 与 secure timestamp。
3. 验证 Apple 信任锚、Developer ID 类型、Team ID、runtime、时间戳及无 `get-task-allow`；App 与 helper 的 Team ID 必须一致，并验证完整嵌套签名。
4. 将 App ZIP 提交 Apple，只接受明确的 `Accepted` 结果；为 App 装订并验证票据，通过 Gatekeeper 执行评估。
5. 将带票据的 App 放入 DMG，对 DMG 以相同 Developer ID 和安全时间戳签名，再提交公证、装订、验证并做 Gatekeeper 打开评估。
6. 只有以上步骤全部成功，才把 DMG 与 SHA-256 文件放入 `dist/`。SHA-256 只包含文件名，可在下载目录直接校验，不依赖开发机绝对路径。

正式路径的产物名为 `FangCun-0.1.0-arm64.dmg`。版本号来自 Info.plist。公证失败或响应不明确时不会把新 DMG 发布到 `dist/`；诊断响应与可取得的 Apple 日志保存在被 Git 忽略的 `build/notarization/`。之前已有的发行文件不会因新一次失败自动删除。

也可对已经签好的指定 App 或 DMG 单独运行公证脚本：

```bash
FANGCUN_NOTARY_PROFILE='fangcun-notary' \
bash scripts/notarize.sh '/absolute/path/FangCun.app'
```

该脚本不接受 ad-hoc 或不满足发布签名要求的内容。直接公证 DMG 不会给其中的 App 文件写入票据，因此完整发行应使用上面的打包流程。重复提交前先检查已有 submission 的状态与日志，避免因为等待而创建大量重复任务。

公证通过后仍需在另一台 Mac 上，从实际下载的 DMG 复制 App，再检查首次打开、权限授权、亮度、窗口操作和风扇恢复。当前手动风扇的会话式本地特权路径仍是开发试用方案；签名、公证不会自动解决其正式分发边界，见 [风扇控制设计](fan-control.md)。

## 本轮验证范围

`bash -n` 通过，`bash scripts/check-distribution.sh` 的 **24 个纯命令替身场景**通过，覆盖证书缺失/类型、runtime/时间戳/Team ID/调试权限、Accepted 与 Invalid 响应、不可解析响应、上传/装订/评估失败。替身不会调用真实 Security、codesign、编译器或网络服务。没有执行真实构建、签名、钥匙串写入、上传、公证或安装，也没有声称新发行流程已用真实证书、公证服务和第二台 Mac 端到端通过。

## Apple 官方资料

- [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)
- [Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates)
- [Signing Mac software with Developer ID](https://developer.apple.com/developer-id/)
