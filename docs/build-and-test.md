# 构建与测试

仓库根目录执行。生成器分别扫描 `apps/ios/App`、`apps/ios/AppTests` 和 `apps/ios/UITests`；`Legacy` 不在编译目标内。工程与本地包没有 WebRTC 或其他远程 SDK 依赖。

```sh
python3 -m unittest discover -s scripts/tests -v
python3 scripts/generate_project.py
```

Windows 用 `python` 替代 `python3`。生成结果应与提交的 Xcode 工程一致。Python 测试不编译 Swift，也不验证权限或语音质量。

Python 测试会核对界面测试里按文字或标识查找的每个控件：改动按钮文字、提示语或 `accessibilityIdentifier` 后，若界面测试仍在查找旧文字，`test_ui_test_references` 会列出文件和行号。它只比对源码中的字符串，不能证明控件在屏幕上可见或可点。界面测试里需要滚动才能看到的控件，用 `app.reveal(_:)`（要点按）或 `app.locate(_:)`（只需出现），不要假设滑动一次就够。

同一组测试也核对四份指南（`README.md`、`HOW_TO_USE.md`、`docs/run-on-iphone.md`、`docs/app-store-release.md`）：「点「…」」后面的名称必须是应用里存在的控件，「提示／显示／出现／看到／读出／听到「…」」后面的文字必须出现在应用源码的某条文案中。改了文案而指南仍引用旧说法时会列出文件和行号。引用带变量的提示时，请只引用其中固定不变的一段。

在 macOS 安装 Xcode 26.1+、匹配的 iPhone 模拟器，然后执行：

```sh
swift test --package-path apps/ios
DEVICE_ID=$(python3 scripts/select_simulator.py --minimum-ios 26.1)
xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural \
  -destination "platform=iOS Simulator,id=$DEVICE_ID" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= test
xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -configuration Release \
  -destination 'generic/platform=iOS' -archivePath .build/Mural-check.xcarchive \
  CODE_SIGNING_ALLOWED=NO archive
```

**iOS 17 兼容性单独验收。** 在装有 Xcode 26.1+ 且能启动 iOS 17.x iPhone 模拟器的 Mac 上运行 `python3 scripts/run_ios17_checks.py`。脚本选本机可用的最旧 17.x iPhone 运行时；缺少时直接失败，不安装运行时，也不改用较新的系统。请换用具备条件的 Mac 并记录实际小版本：17.5 通过不等于已测 17.0。

脚本在 `.build/ios17-*/Mural.xcresult` 保留本次独立结果包。两套验收都核对结果包中的唯一设备编号、模拟器平台、iPhone 机型及系统版本；设备显示名称不作依据。兼容性验收只接受 17.x，常规验收要求 26.1 或更新，通过日志打印结果包记录的具体版本。

iOS 17 必测项涵盖未授权时编辑草稿、授权后手动发送、重开历史，以及凭据和目标地址限制、JSON 和流式成功与失败响应。缺失或跳过必测项都不通过。常规 GitHub `Checks` 不能代替此项；模拟器替身也不能代替真机和受控接口。

共享方案配置了两组模拟器测试：`MuralTests` 注入临时识别、最终识别和模拟接口响应，验证识别启动失败清理、超时、取消及历史写入；`MuralUITests` 启动应用，从界面打字、清空、进入隐私设置和切换历史筛选。接口设置场景使用临时生成的测试 Key；不使用真实凭据、麦克风或外部翻译服务。只跑界面时在 `xcodebuild test` 参数中加入 `-only-testing:MuralUITests`。

自选接口的回归用例另检查流式文字和文本数组混传时不会漏掉否定词，普通 JSON 与流式定稿一致；遇到无法读取的内容或只有 `[DONE]` 而没有成功结束标记时，不能把先前显示的半句当成定稿。`StreamCompletionTests` 检查解析规则。`TranslationAPIClientTests` 还用保持连接的 HTTP 200 响应模拟「先出半句、再发 `event: error`」：应用必须主动结束请求、保留原文供重试，不显示服务端错误正文、不存历史也不朗读。`TranslationLifecycleTests` 另检查录音期间的临时翻译失败不会自动补发。

另有一项会改变句意的接口回归：先显示「可以进入。」，接口再以带 `stop` 的完整 `message` 修正为「不可以进入。」。模拟器测试要求只产生一次请求，重开历史和模拟朗读都只有修正后的句子。流式末帧如果是空消息、拒答或无法区分主候选，不得退回临时字幕定稿。

自选接口也要能区分网页和 API：模拟服务在 HTTP 200 下明确返回 HTML 登录页并保持连接时，翻译与拉取模型应停止，不展示网页内容、不自动重发，提示核对 Base URL。HTTP 401 的网页仍按认证失败处理。对没有声明类型、以 UTF-8 BOM 开头的普通 JSON 或字幕流，两者都应只请求一次并保留首条译文。这些用例同时纳入 iOS 17 与当前模拟器结果核验。

要检查「边说边看译文 → 定稿后点本段喇叭」等发布必测场景，使用上面的 `DEVICE_ID` 和一个未使用过的结果包路径运行完整方案：

```sh
xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -configuration Debug \
  -destination "platform=iOS Simulator,id=$DEVICE_ID" \
  -parallel-testing-enabled NO -resultBundlePath Mural-Conversation.xcresult \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= test
```

本机翻译会话场景需要 iOS 18+ Debug 模拟器；仅适用于 iOS 17 的首启用例在较新系统上会跳过。测试启动参数用固定的英中双向语句代替麦克风、翻译服务和音频播放，不读写正常会话的历史。它们通过实际界面检查字幕位置、定稿后逐段点播、语音或打字反向回复、重启后的本机历史，以及中途离开不保存临时译文。长会话用例先翻回旧段点播，再检查主动开麦和打字提交能回到最新位置，而停止录音不会覆盖手动暂停。用 Xcode 打开结果包，在双向会话用例的 Attachments 中可查看运行到相应步骤时留下的两张合成场景截图。这些截图不能作为真机出声、语言包可用或上架验收的证据。

长原文定稿用例还检查译文和喇叭可见、展开与收起不会打断朗读。要核对这些场景确实运行，而非仅看到 `xcodebuild test` 返回成功，在 Mac 上执行：

```sh
set -o pipefail
xcrun xcresulttool get test-results tests --path Mural-Conversation.xcresult | python3 scripts/check_conversation_results.py --device-id "$DEVICE_ID"
```

`Checks` 在完整模拟器结果包上执行同一核验。`MuralUITests` 的会话界面场景与 `MuralTests` 的关键生命周期场景（字幕改口、静音超时、长句拆段和音频服务重启）必须分别在对应测试目标通过。缺失、跳过或某次重试失败均不通过，即使计划的汇总结果显示成功。核验失败后，CI 仍会尝试保留原始结果包以便定位。此门槛只证明模拟器替身场景的执行结果，不代替 iPhone 实测。

`Checks` 在 macOS 上运行核心测试、模拟器构建、App/UI 测试及无签名 Release 归档预检。手动运行 `Build unsigned IPA` 会调用同一提交的 `Checks`：必测会话或生命周期场景缺失、跳过或失败，或归档预检不通过，都不产出 IPA。通过时直接从刚验过的设备归档取 `Mural.app`，不再单独编译一次。普通 push/PR 检查不打包 IPA。构建或测试失败时，`scripts/report_failures.py` 会把报错的文件位置和最后几十行输出写成注解，显示在该次运行的摘要页；完整输出仍在对应步骤的日志里。

打包前，`scripts/sign_for_sideload.py` 给归档里的 `Mural.app` 加一份不含证书的临时签名（ad hoc），只写入 `application-identifier` 和 `keychain-access-groups` 两项权限声明，取值都是构建出的 Bundle ID；随后对同一归档再跑一次预检。这一步不使用任何证书、描述文件或仓库密钥。原因见[用巨魔安装测试包](#用巨魔安装测试包)。

上传前，CI 还会用 `python3 scripts/check_ipa.py Mural-unsigned.ipa .build/Mural-check.xcarchive` 直接读取最终 IPA，与已验归档逐项核对目录、文件字节和 Unix 权限。漏掉资源、混入其他文件、重复条目或主程序丢失执行权限都会中止打包。该比对专用于未经重签的测试包，不能用于判断重新签名或 App Store 处理后的 IPA。

在该次运行的 Artifacts 下载 `Mural-unsigned-IPA-<SHA>-<attempt>`，解压后可运行 `shasum -a 256 -c Mural-unsigned.ipa.sha256` 核对文件；模拟器结果包具有相同的提交 SHA 和运行次数。校验值只用于核对文件，不是代码签名。文件名里的 unsigned 指没有 Apple 证书签名：它不能用普通方式安装到 iPhone，也不能上传商店，只适用于巨魔这类不验证证书的安装方式。是否通过以对应提交的运行记录为准；仍须完成[真机验收](run-on-iphone.md)与[签名发布](app-store-release.md)。

私有仓库手动打包 IPA 时，同次运行会单独保留 `mural-symbols-<SHA>-<attempt>` 7 天。需要给测试者安装的只是 IPA；维护者应在过期前私下保存符号。公开仓库不上传符号，普通 `Checks` 也不上传。若需要长期诊断公开仓库的测试版，请从自己保留的同一份本地归档分发，不要事后重编译凑符号。详见[崩溃定位](app-store-release.md#崩溃定位)。

`Checks` 的模拟器测试无论通过或失败，只要 Xcode 生成了结果包，工作流就会将其作为 `mural-simulator-<SHA>-<attempt>` 保留 7 天。到该次运行的 Artifacts 下载并解压，在 Mac 上用 Xcode 打开 `Mural-Simulator.xcresult`，核对实际执行、失败或跳过的用例及 UI 附件。如果在产生结果包前就失败，查看该次 `xcodebuild` 日志。此工件只来自 CI 模拟器和合成测试数据，不包含真机验收，也不证明其他未提交的工作树已通过。

## 用巨魔安装测试包

适用于已经装好巨魔（TrollStore）的 iPhone，例如 iOS 17.0。巨魔安装时不验证证书，但只保留安装包里已有的权限声明。完全没有签名的包不带任何声明，系统通常会拒绝钥匙串读写（`errSecMissingEntitlement`，-34018），API Key 保存不了。iOS 17.0–17.3 没有系统本机翻译，只能用自选接口，Key 存不进去应用就无法翻译，所以测试包带有上文那份临时签名。

1. 在该次运行的 Artifacts 下载并解压，得到 `Mural-unsigned.ipa`。
2. 用隔空投送、文件 App 或网盘传到 iPhone，选择用巨魔打开并安装。
3. 首次启动后到设置里填写接口地址和 Key 并保存，再翻译一句合成短语。保存失败时界面会显示系统错误码，请连同 iOS 版本和巨魔版本一起记录。

注意事项：

- 巨魔按 Bundle ID 区分应用。签入工程的默认值是占位的 `com.example.mural`：与手机上旧安装的 Bundle ID 不同时，两者会并存为两个应用，历史和 Key 互不相通；以后再改 Bundle ID 也等同于换了一个应用。想固定成自己的 ID，先改 `apps/ios/Config/Signing.xcconfig` 里的 `MURAL_BUNDLE_ID` 再打包。
- 钥匙串分组取自 Bundle ID。以后改用开发者账号签名安装时分组会变，需要重新输入 Key；历史文件在应用容器里，不受影响。
- CI 只在 iOS 26.1 以上的模拟器上跑测试，不覆盖 iOS 17.0，也不覆盖巨魔的安装过程。麦克风、语音识别、钥匙串和接口请求在这台手机上是否正常，以[真机验收](run-on-iphone.md)的实际结果为准。

## 当前验证状态 · 2026-11-28

以下仅为 Windows 本机能做的检查，下一节是更早一轮的历史记录，其中的数量已过时。

- Python 辅助测试 144 项：140 通过，4 项因需要 Xcode、`codesign` 或 macOS 打包工具而跳过。给测试包写入钥匙串权限声明的那一步只用替身验证过参数和结果比对，真实的 `codesign` 调用要到 macOS 上才会执行。
- 用 tree-sitter 解析 `apps/ios` 下除 `Legacy` 外的 106 个 Swift 文件，没有语法错误。这只说明能被解析，不等于类型检查或编译通过。
- 重新生成前后 `project.pbxproj` 与共享 scheme 的哈希一致，`git diff --check` 通过。
- 未运行：Swift Package 测试、`MuralTests`、`MuralUITests`、模拟器构建、Release 归档和真机验收。本工作树里尚未提交的原生测试改动都只写了源码，没有任何一次执行结果；界面改动也没有目视确认。
- 发布前仍须在 macOS/Xcode 26.1+ 对同一提交跑完上方命令并修复失败，再按[真机验收](run-on-iphone.md)逐项检查。

## 历史验证记录 · 2026-11-21

- Windows 本机：Python 辅助测试 42/42 通过；重新生成工程以清除仍指向已归档到 `Legacy` 的 Swift 文件引用，并验证生成工程引用的 25 个 Swift 文件全部存在且覆盖当前 App、原生测试与 UI 测试目录。共享 scheme、应用 Info.plist 和隐私清单均可解析；应用图标为 1024×1024、无 alpha。
- 本轮复核：`python -m unittest discover -s scripts/tests -v` 为 44/44 通过；重新生成前后工程文件哈希一致（`project.pbxproj`：`8F8CDB53FC035968766A23072FD8D3AA92E30091C868DD36B1F7D14C86A6D2EF`；共享 scheme：`BC02DF5C0AC24D201FAEFECF1DA4B747BE8879FC3DFD4BA4D30F9434500CF14F`）；当前 25 个 Swift 源引用完整；Info.plist、隐私清单、共享 scheme 和图标目录可解析；`git diff --check` 通过。工程与 scheme 在本工作树中有既存未提交改动，哈希比对证明本轮生成稳定，不代表它们与 `HEAD` 相同。发布归档预检额外强制 ATS 配置精确为 `NSAllowsLocalNetworking = true`，拒绝任意其他明文例外配置。生成工程仍须由 macOS 上的 Xcode 实际打开和构建验证。
- 工作流门禁追加复核：Actions pin 测试原先只接受 `uses:`、遗漏标准 `- uses:` 写法，导致 45/46 项失败；已修正识别并验证两个工作流的 Action SHA 均固定为完整提交哈希，两个生成工程漂移检查均位于后续构建前。当前 Python 辅助测试 46/46 通过；两个 workflow YAML 均可解析；重新生成前后 `project.pbxproj` 与共享 scheme 的 SHA-256 均未改变；`git diff --check` 通过。上述仅为本地代码/配置验证，不代表 GitHub Actions 实际运行或 iOS 原生构建通过。
- 隐私授权复核：切换翻译方式或修改接口会撤销已批准的外发地址，回到自选接口必须重新输入 Key 并授权，防止本机翻译切换后保留的旧同意被静默复用。新增生命周期回归测试；当前 Windows 无 Swift/Xcode，尚未运行 XCTest，须由 macOS CI 执行确认。
- 凭据控制：已保存的外部接口 Key 删除入口现在在本机与自选接口模式都显示；补充测试确认在本机模式删除 Key 不会切换翻译方式或启动网络请求。该原生测试未能在 Windows 执行。
- 历史行为：原生回归用例覆盖连续两次相同输入翻译分别写入历史、收藏归属不串、重开后导出仍包含两条译文，以及关闭历史保存不新增记录。用例源码已加入测试目标，但本机不能运行 Swift/XCTest。
- 语音生命周期：应用 scene 离开 active 状态时立即 suspend；新增回归用例验证录音取消后迟到的最终识别不会启动翻译。该语音行为变更尚未通过原生测试或真实 iPhone 验证，须按[真机验收](run-on-iphone.md)检查系统覆盖界面、后台和锁屏行为。
- API 重定向：URLProtocol 回归夹具发出带 `Location` 的真实重定向事件；测试检查显示安全提示、原请求只发送一次、目标主机请求数为零（因此不转交 Key 或原文）。另有策略回调单元测试。用例源码尚未由 XCTest 执行，仍须纳入 macOS CI 结果确认。
- SSE 解码：Core 增加单独 CR 行结束符和流首 UTF-8 BOM 回归用例；解码器现统一识别 LF、CRLF、CR，并只在首行剥除 BOM。用例源码尚未由 Swift Package 测试运行。
- ATS 发布边界：源 Info.plist 与归档预检都要求 ATS 仅包含 `NSAllowsLocalNetworking = true`；Python 归档夹具覆盖缺失、错误及额外明文例外配置。此检查验证归档配置，不替代设备网络授权弹窗或实际 HTTP 连通性测试。
- Swift / Apple 平台：此环境没有 `swift`、`xcodebuild` 或 `xcrun`，因此 Swift Package、原生生命周期/UI 测试、模拟器构建和 Release 归档均未运行。不能据此声称 iOS 构建通过。
- 发布阻断项：须在 macOS/Xcode 26.1+ 对同一提交跑完上方命令并修复失败；须在真实 iPhone 按 [真机验收](run-on-iphone.md) 验证麦克风、语音识别、语言包及获授权 API。语音行为变更后，模拟器替身测试不能替代真机验收。
- 商店发布：仍需发行者配置正式 Team、Bundle ID、构建号及公开隐私/支持网址，完成签名归档、Organizer Validate、TestFlight 升级与商店资料审核；在这些步骤通过前，不应标记为可上架。

### 追加复核 · 2026-11-21

- 当前工作树重新运行 Python 辅助测试：46/46 通过；`checks.yml` 与 `build-ipa.yml` 均由 PyYAML 成功解析；应用 Info.plist、隐私清单和共享 scheme 均为有效 XML，图标目录元数据为有效 JSON。
- 再次运行 `python scripts/generate_project.py` 后，工程与 scheme 分别保持 SHA-256 `8F8CDB53FC035968766A23072FD8D3AA92E30091C868DD36B1F7D14C86A6D2EF` 和 `BC02DF5C0AC24D201FAEFECF1DA4B747BE8879FC3DFD4BA4D30F9434500CF14F`；Xcode 工程引用的 Swift 源文件无缺失。`git diff --check` 通过。
- 当前 Windows 环境未安装 `swift`、`xcodebuild` 或 `xcrun`；Swift Package/XCTest、模拟器编译与 UI 测试、iOS Release 归档均未运行。不得将本次辅助验证表述为 iOS 构建通过。
- 未完成的发布门槛不变：须在 macOS/Xcode 26.1+ 对同一工作树运行文档所列原生测试、模拟器构建和 Release 归档检查；随后须在真实 iPhone 验证麦克风、语音识别、离线语言包、授权接口及中断恢复；最后由发行者完成正式签名、Organizer Validate、TestFlight 和商店资料审核。完成前本应用仍不是可发布构建。
