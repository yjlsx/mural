# App Store 发布门槛 · 1.2.0

这是候选版操作清单，不是成功上传或审核通过的证明。

1. **身份和版本**：发行者确认名称、图标和素材权利，注册自己的显式 Bundle ID，在 App Store Connect 新建或选择对应的 App。使用已有商店记录时必须沿用其 Bundle ID。只在忽略的 `apps/ios/Config/Local.xcconfig` 中填写 `DEVELOPMENT_TEAM`、`MURAL_BUNDLE_ID`、`MURAL_BUILD_NUMBER`（高于已上传的构建）；勿提交证书或凭据。应用内「设置 → 开源许可」展示仓库根目录 `LICENSE` 的全文；发行者如调整许可或版权行，须同时修改 `LICENSE` 和 `apps/ios/App/LicenseView.swift`，两者不一致时 Python 检查会失败。签入工程使用 `com.example.mural` 阻止误发，生成工程不会从旧工程复制签名团队。
2. **工程门槛**：对同一提交运行 [全部测试](build-and-test.md) 与 [真机清单](run-on-iphone.md)。签名归档前，除常规 `Checks` 外，在具备 iOS 17.x iPhone 运行时的 Mac 上运行 `python3 scripts/run_ios17_checks.py`，保留本次结果包并记录实际系统小版本。缺少运行时不能记为已验收。模拟器不证明本机翻译模型、真实麦克风或供应商端点工作。
3. **签名归档**：Xcode 选择 Mural scheme、Any iOS Device、Product → Archive。Organizer 中确认版本、构建号、Team 及 Bundle ID；执行 Validate App，以 App Store Connect 方式分发。未签名 IPA 不可上传。
4. **TestFlight**：等待处理、核对签名和隐私报告，请内部测试者干净安装及覆盖升级。至少一台 iOS 18+ 真机在无 Key 下完成首句；另在 iOS 17 真机先输入无敏感信息的草稿，用受控接口核对授权时未发送草稿、点翻译后收到原文且可以重开查看结果。审核用的测试 Key 如有需要只通过 App Review 私有备注提供，并限额、可撤销。
5. **商店资料**：使用真实构建截图（翻译、录音字幕、历史；不含凭据）。填写分级、分类、加密合规、版权、审核联系人和 App Privacy 答卷。按 Apple 的定义区分实时处理与“收集”：只有数据传输后被开发者或第三方合作方访问的时长超过服务该请求所需时间，才属于标签中的收集。当前隐私清单把发送给翻译接口的自由文本列为功能数据，不把 Apple 自身处理的语音音频标作 Mural 收集。发行者仍需确认默认及推荐服务商的实际日志、保留和账号关联行为；若改用自营端点、新增 SDK 或更改处理方式，应重新核对类别。用户自选接口的数据去向须在应用内明确告知。发布运营者自己的公开 HTTPS 隐私政策和支持页面，验证匿名访问可用；不能把草稿、本地路径或占位 URL 填入 Connect。
6. **人工发布**：提交审核时选择手动发布。审核通过并完成最终冒烟测试后，再由发行者确认上线。若故障出现在升级路径，暂停发布并以更高构建号修复；不要建议用户卸载以免丢失本机历史。

## 归档预检

归档前在 `Local.xcconfig` 中填写 `MURAL_PRIVACY_URL` 与 `MURAL_SUPPORT_URL`。在 xcconfig 中用 `https:/$()/` 代替 `https://`，避免 `//` 被解析为注释；取值应为发行者实际可访问的站点。两条链接会显示在「设置 → 隐私与数据」。对准备分发的归档运行：

```sh
python3 scripts/check_archive.py /path/to/Mural.xcarchive --submission \
  --expected-team-id "$DEVELOPMENT_TEAM" --expected-bundle-id "$MURAL_BUNDLE_ID" \
  --expected-version "$APP_STORE_VERSION" \
  --last-uploaded-build "$LAST_UPLOADED_BUILD"
```

先从 Apple Developer 会员信息和目标 App Store Connect 应用记录确认 Team ID 与 Bundle ID，将它们设为当前终端的 `DEVELOPMENT_TEAM`、`MURAL_BUNDLE_ID`（或直接传入两个值）。不要从这份待检归档反推期望值；Xcode 的 xcconfig 不会自动设置终端变量。

将 App Store Connect 中准备发布的营销版本（如 `1.2.0`）设为 `APP_STORE_VERSION`，不要从待检归档复制。脚本先核对归档中的 `CFBundleShortVersionString`；版本不一致时，先确认选对归档，不要改用其他版本的上传记录。

在 Connect 核对该应用、该营销版本已上传的最高构建号，包括 TestFlight 构建，设为 `LAST_UPLOADED_BUILD`。只有确认该版本一次也没上传过，才把命令最后一项替换为 `--first-upload`。脚本离线读取归档中实际的 `CFBundleVersion`，按数字段比较：`2.10` 高于 `2.9`，`2` 与 `2.0.0` 相同。若不高于已上传值，增大 `MURAL_BUILD_NUMBER` 后重新归档。脚本不登录 Connect；如果有其他人同时上传，分发前要重新核对。

普通 CI 归档与提交归档都检查最终 `.app`：应用元数据和可执行文件必须符合 iPhone 真机与 iOS 17.0 最低版本要求，图标和隐私清单也须齐备。归档中麦克风、语音识别、局域网的用途说明必须是含可见文字且没有残留构建变量的字符串；ATS 只允许 `NSAllowsLocalNetworking`，值须为 plist 布尔值 `true`，不是数字 `1` 或字符串 `YES`。这不代替真机上对系统弹窗文案的核对。

CI 允许无签名；`--submission` 另查公开链接格式、签名完整性、签名证书的 Apple 信任锚和团队，以及归档声明、签名标识与签名权限中的应用身份。临时签名（ad hoc）、其他团队或同团队的另一款应用不能通过。历史 App ID 前缀不必等于 Team ID。该检查不验证网站可访问性、描述文件分发资格或真机启动；仍需在 Organizer 执行 Validate App 并做设备验收。

如果提示归档缺少 `ApplicationProperties`，或归档与 `.app` 的标识、版本号、构建号不一致，不要手改 plist。检查 Mural scheme 的 Archive 动作、应用目标及其安装设置，再用 Xcode 重新归档。两种预检都要求 Organizer 的归档清单指向本次接受检查的 `Applications/Mural.app`；普通 CI 不要求提供上传记录。

如果提示架构不对，不要仅检查当前 Mac 对应的切片。脚本用 `otool -arch all -hv` 枚举整个主程序，要求含通用 arm64 且每个切片都是 ARM64 可执行程序；再分别用 `dyld_info` 核对每个切片的平台、最低版本、SDK 和 Translation 框架弱链接。混入模拟器切片、把动态库当作主程序，或只有部分切片能支持 iOS 17，都不能打包；请从 `generic/platform=iOS` 的 Release 归档重新生成。

两种模式都核对归档中主应用的隐私清单：当前仅声明翻译文本与用户关联、仅用于应用功能，不用于跟踪；所需理由 API 仅声明 UserDefaults（`CA92.1`）。如果新增音频收集、分析用途或其他所需理由 API，应先复核实际行为、隐私政策与商店答卷，再同步更新清单和检查规则，而不是删除真实声明来通过检查。预检不验证运行时流量或服务商的数据保留行为。

## 崩溃定位

每个分发构建都要私下保留原始 `.xcarchive`，包括其中的 `dSYMs/Mural.app.dSYM`。即使提交和版本号相同，重新编译也不能代替原符号。归档预检逐架构核对主程序与 dSYM 的 UUID，并检查符号切片中存在非空的 DWARF 调试信息；不匹配时不要分发。这不是实际崩溃已被成功定位的证明。

收到测试者授权分享的 `.ips` 报告后，先核对报告中 **Mural 主程序**的 UUID（不是系统库），再用 `xcrun dwarfdump --uuid /path/to/Mural.app.dSYM` 找到同一架构的符号，将对应归档保存在本机供 Xcode 符号化。不要在公开 issue 附上未脱敏的崩溃报告、完整归档或符号包。

## 商店文案草稿

- 名称建议：Mural 即时翻译（需确认可用及权利）；副标题：说一句或打字，读懂另一种语言。
- 描述：同一会话支持打字和语音输入。说话时可预览原文和临时译文，结束后逐段定稿；点每段右下角的喇叭即可朗读该段译文。单次最多 5,000 字，长内容可分段翻译。支持本机历史和收藏；自动朗读需由用户主动开启。提供中文、英语、日语、韩语、法语、德语、西班牙语、俄语、葡萄牙语、意大利语、阿拉伯语、印地语、泰语和越南语选择。iOS 18 起可用 Apple 本机翻译，首次可能需要下载语言包；实际语言对取决于系统支持。iOS 17 需要用户自己的兼容翻译接口；录音中外发临时字幕需单独选择。具体语音能力取决于设备。不承诺多人同传、无限免费或所有场景离线。
- 审核说明：无需注册。iOS 18+ 选择本机翻译、英语 → 中文，按提示准备语言包。点「说话」，允许麦克风和语音识别，说 `Where is the station?`；说话时看原文上方的临时译文，点「结束说话」后，点该段右下角的喇叭听中文。若不授权语音，点键盘图标，在同一会话输入这句话再点「翻译」。外部服务是可选功能，启用前显示接收地址与数据说明。
- 隐私政策底稿：[数据用途与删除方式](privacy.md)。上架前补充真实运营主体、联系渠道和生效日期，核对服务条款及商店隐私标签。
