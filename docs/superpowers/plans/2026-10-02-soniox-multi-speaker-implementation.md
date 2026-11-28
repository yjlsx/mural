# Soniox 多人连续翻译 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在现有中文 iOS 应用内实现两人或三人自然交谈时的连续收音、自动语言和说话人标注、各接收语言字幕及选定声音的译文播报。

**Architecture:** iPhone 直接连接独立配置的 Soniox 兼容 WebSocket，设备端解析实际 token 协议并生成稳定的确认片段。多人协调器复用现有 `TranslationAPIProviding` 翻译客户端，以有限并发生成译文，再用有限 FIFO 队列按原发言顺序播报。持久化和凭据沿用 UserDefaults / Keychain，不引入后端。

**Tech Stack:** Swift 6.0 package、SwiftUI、AVFoundation、URLSessionWebSocketTask、Security Keychain、XCTest；iOS application 最低 26.1，现有 app Swift language mode 5.0 / targeted concurrency 不在本计划内升级。

**Spec:** `docs/superpowers/specs/2026-10-02-soniox-multi-speaker-design.md`。

**Status:** 2026-10-02 用户在计划审阅与当前会话执行确认后回复“继续”，开始由主代理逐项实现。当前 Windows 缺少 Swift/Xcode，原生验证门槛仍待执行，不能把源码进展标为任务验证完成。不创建新聊天代替子代理。

## Global Constraints

- 保持 iOS-only，不增加 Android、backend、account、payment 或 hosted-service 代码。
- 保留单人/文字翻译、翻译 Base URL / 模型 / Key、系统声音和既有历史格式；不执行旧通用协议计划。
- 实时接口默认 `wss://stt-rt.soniox.com/transcribe-websocket` / `stt-rt-v5`，只允许 `wss`，拒绝 URL 用户名、密码、query 和 fragment。
- 翻译 Key 与实时 Key 使用不同 Keychain account；不读出用户已有 Key 做调试，不记录、导出或提交 Key、录音、签名配置。
- 首条 WebSocket 消息是文档规定的 JSON 配置，随后为 16 kHz、mono、`s16le` 二进制 PCM；不使用 `session.configure`、`transcript.final` 或假定服务有 `event_id`。
- 只使用服务的 `speaker` / `language` 标签。语言代码转换是确定性映射，不按文字推断身份，不需要 TypeSafe/Jev 语义判断。
- 接收语言为 2 至 3 种，默认中文/英语；语言数不是人数，同语言多人合法，标签只在当前会话有效。
- WebSocket 消息最多 256 KiB、每消息最多 2048 tokens、未提交确认片段最多 16 KiB；不得截断后假装完整。
- 最多积压 2 秒 PCM；最多 2 个翻译请求并发、30 个等待翻译的片段；声音队列最多 10 项 / 2000 字符，计入正在播放项。
- 正常停止等待 `finished: true` 最长 5 秒；不自动重连、重放音频或重试付费请求。开始连接超时取 15 秒，权限弹窗等待不计入连接超时。
- 仅完整译文可保存为成功或朗读；临时字幕、部分译文和音频不持久化。确认片段最多保留 200 条，加载和保存均执行上限。
- 播放时不能停麦克风或丢弃输入；系统音频设置不等于已证明回声消除。
- 未获得提交/推送授权，不 stage、commit、push，不创建 worktree 搬走当前未提交进度。
- Windows 的 Python/结构检查不是 Swift red-green、Xcode 构建、模拟器或真机证据。不能把未运行测试标成通过；原生执行条件不满足时记录缺口，不继续增加虚假通过标记。

## Review Focus

1. 第二次开始前，第一次的权限/连接/译文/TTS 回调仍可能到达：不得动用新会话麦克风、写新历史或触发新播报。测试归属 Task 4/5/6。
2. 两个不同的人使用同一语言或一人切换语言：保持不同说话人标签，按 token 标签路由，不把语言当身份。测试归属 Task 2/6。
3. 某目标语言失败、源语言未知或用户手动重试：其他成功译文不丢失，不产生重复调用或错误方向。测试归属 Task 6。
4. 网络/翻译/TTS 长期变慢：内存有界，原文保留，积压有明确状态，停止可立即取消。测试归属 Task 4/5/6。
5. 三人外放、蓝牙路由改变及后台切换：不得偷偷关麦克风避免回声，也不得后台继续上传音频；实际漏识别/回声需真机记录。测试归属 Task 4/7。

## 文件与边界

| 文件 | 职责 |
| --- | --- |
| `Core/ConversationConfiguration.swift` | 接口地址、语言映射和接收/声音偏好 |
| `Core/ConversationModels.swift` | 片段 ID、原文、目标译文和播报状态 |
| `Core/SonioxTranscriptDecoder.swift` | token 解码、确认片段和临时字幕 |
| `Core/ConversationSpeechQueue.swift` | 有界 FIFO 播报计划，不接触音频硬件 |
| `App/RealtimeAudioCapture.swift` | 系统音频输入、AVAudioConverter 和有界 PCM 缓冲 |
| `App/RealtimeSpeechTransport.swift` | WebSocket、音频写入、权限和连接生命周期 |
| `App/ConversationSpeechPlayer.swift` | 系统 TTS、完成回调和共享音频会话 |
| `App/ConversationTranslationScheduler.swift` | 翻译并发、等待容量和单目标重试 |
| `App/ConversationViewModel.swift` | 会话状态、解析、保存、翻译和朗读协调 |
| `App/ConversationView.swift` | 多人实时字幕、译文和开始/停止 |
| `App/ConversationSettingsView.swift` | 独立语音接口、接收语言和声音设置 |
| `App/ConversationHistoryView.swift` | 多人本地历史、删除和结束后单条操作 |

所有路径相对于 `apps/ios/`。修改 `TranslationStore.swift`、`TranslationKeychain.swift`、`MuralApp.swift`、`RootView.swift`、`LibraryViews.swift` 完成集成。Core tests 放 `Tests/`，原生 tests 和测试替身放 `AppTests/`。不改写现有单人 recognizer 为多人 recognizer。

## 验证命令

Core 每项先用 `swift test --package-path apps/ios --filter <TestClass>` 验证失败，再实现，再跑该项和完整 `swift test --package-path apps/ios`。不能用 Python 重写 Swift 算法来冒充其测试。

App 每项先新增测试、运行工程生成器，再在 macOS 使用具体模拟器运行目标测试。新文件后始终重新生成工程：

```sh
python3 scripts/generate_project.py
DEVICE_ID=$(python3 scripts/select_simulator.py --minimum-ios 26.1)
xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural \
  -destination "platform=iOS Simulator,id=$DEVICE_ID" \
  -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO \
  -only-testing:MuralTests/<TestClass> test
```

目标测试通过后去掉 `-only-testing` 跑完整原生 suite。权限、网络和系统 TTS 用边界替身隔离；解析器、store、scheduler 和 queue 保持真实。测试替身仅在测试 target 中存在，清理 continuation/task 必须在测试工具内完成。

### Task 1: 配置、语言映射与历史模型

**Files:** Create `Core/ConversationConfiguration.swift`、`Core/ConversationModels.swift`、`Tests/ConversationConfigurationTests.swift`、`Tests/ConversationModelsTests.swift`。

**Interfaces:**
- `ConversationLanguage: String, CaseIterable, Codable, Sendable`，raw values `zh/en/ja/ko/fr/de/es/ru`，`title: String` 对应现有中文名称，`init?(serviceCode: String)` 只接受这些精确服务代码。
- `RealtimeSpeechConfiguration: Codable, Equatable, Sendable`，`webSocketURL: String`、`model: String`、`validatedURL: URL?`、`isValid: Bool`，默认值见全局约束。
- `ConversationVoiceSettings: Codable, Equatable, Sendable`，`voiceIdentifier: String?`、`rate: SpeechRate`。
- `ConversationPreferences: Codable, Equatable, Sendable`，`receiverLanguages: [ConversationLanguage]`、`playbackLanguage: ConversationLanguage?`、`voices: [String: ConversationVoiceSettings]`、`isValid: Bool`、`targets(for serviceCode: String?) -> [ConversationLanguage]`；默认接收 `[.zh, .en]`、朗读 `.zh`，`nil` 关闭自动朗读。
- `ConversationSegmentID: Codable, Hashable, Sendable`，`sessionID: UUID`、`sequence: Int`。
- `TranscriptSegment: Codable, Equatable, Sendable`，`id: ConversationSegmentID`、`speakerID: String?`、`languageCode: String?`、`text: String`、`startMS/endMS: Int?`。
- `ConversationTranslationStatus`：`pending/translating/completed/failed/cancelled/manualRequired`；`ConversationTranslation` 有 `targetLanguage/status/text/errorMessage`，`text` 仅保存完整译文。
- `ConversationTranslationUpdate: Sendable` 有 `targetLanguage: ConversationLanguage`、`status: ConversationTranslationStatus`、`text: String?`、`partialText: String?`、`errorMessage: String?`；成功只能包含完整 text，partialText 只用于 translating 状态的当前界面。
- `ConversationPlaybackStatus`：`notSpoken/queued/speaking/spoken/cancelled`；`ConversationRecord: Codable, Identifiable, Equatable, Sendable` 有 `segment/translations/speakerName/createdAt/playbackStatus`，`id` 来自 `segment.id`。

- [ ] **Step 1: 新增配置/模型测试。** `testWSSConfigurationRejectsCredentialsAndQuery` 用合法自配路径成功、`ws/http`、空模型、用户名、query、fragment 失败；`testReceiverLanguagesAreNotSpeakerIdentities` 用两种/三种有效目标成功、少于两种/多于三种失败，接收 `[.zh, .en, .ja]` / 源 `en` 得到字面预期 `[.zh, .ja]`，重复目标仅产生一次请求目标；`testUnknownSourceProducesNoTargets` 用未知代码和 nil 得到 `[]`；`testPlaybackMustBeOneOfReceiverLanguages` 覆盖 nil 和非法目标。
- [ ] **Step 2: 跑两个测试类确认失败。** 预期缺少新类型/接口，不得因为 fixture 错误而失败。
- [ ] **Step 3: 实现上述配置及模型。** 不加入 Key 字段；选项重复时有效目标去重，至少两个不同接收语言才可开始；不静默把未知代码映射为中文。
- [ ] **Step 4: 验证模型回环。** `testRecordRoundTripPreservesIndependentTargetStatuses` 保留同片段成功中文、失败日语及 session/sequence/speaker；配置编码没有凭据。运行目标测试和完整 Core suite，记录输出。

### Task 2: Soniox 实际 token 协议解析

**Files:** Create `Core/SonioxTranscriptDecoder.swift`、`Tests/SonioxTranscriptDecoderTests.swift`。

**Interfaces:** 消费 Task 1。`ProvisionalTranscriptSpan: Equatable, Sendable` 有 `speakerID/languageCode/text`。`SonioxTranscriptUpdate: Sendable` 有 `segments: [TranscriptSegment]`、`currentSpans: [ProvisionalTranscriptSpan]`、`finished: Bool`。`SonioxTranscriptDecoder.init(sessionID: UUID)`；`mutating consume(message: Data) throws -> SonioxTranscriptUpdate`；失败类型为 malformed/provider/tooLarge/terminated，不向外暴露原始配置或凭据。currentSpans 包含尚未成片的 final 前缀及本次替换后的 non-final 后缀，已提交文字不能同时显示在 currentSpans 中。

- [ ] **Step 1: 写真实形状 fixture 测试。** `testNonFinalReplacesPreviousProvisional` 连续 `Hel` / `Hello` 不变成 `HelHello`、没有确认片段；`testFinalTokensAcrossMessagesCommitAtEndMarker` 用 `Hello`、` world`、`<end>` 得到一个 `Hello world` 片段、序号 0；`testSpeakerAndLanguageChangesSplitSegments` 覆盖同语言两个 speaker 和一个 speaker 切换语言，ID 唯一，标签不互相覆盖。
- [ ] **Step 2: 运行测试确认失败。** `swift test --package-path apps/ios --filter SonioxTranscriptDecoderTests`。
- [ ] **Step 3: 实现解析器。** JSONDecoder / 明确结构解析；未知字段忽略；`is_final` 与文本字段缺失/类型异常视为 malformed；speaker/language 缺失保持 nil。final 只按服务顺序追加，non-final 每消息替换；`<end>` 不计入文字；finished 提交剩余 final 并丢弃 non-final。消息处理原子化，超限/错误不让半条坏消息污染后续状态。provider 错误发布本机通用错误与代码，不持久化服务原始 error_message，避免回显凭据进入历史。
- [ ] **Step 4: 写边界和终止测试。** `testFinishedFlushesOnlyConfirmedText`；`testCurrentSpansKeepConfirmedPrefixUntilCommit` final `Hello` + non-final ` wor` 再修订为 ` world` 时临时显示 `Hello world`，端点后仅出现在 segments；`testMissingSpeakerStillTranslatesKnownLanguage` 保留 nil speaker；`testProviderErrorAndMalformedMessageFail`；`testLimitsRejectWithoutTruncation` 256 KiB+1 / 2049 tokens / 16 KiB+1 未提交文本均失败，已有片段保持；`testMessagesAfterFinishedCannotCreateSegments`；未知字段不会改变确认结果。运行目标和完整 Core suite。

### Task 3: 独立凭据与本地多人历史

**Files:** Modify `App/TranslationKeychain.swift`、`App/TranslationStore.swift`；Create `AppTests/ConversationPersistenceTests.swift`、`AppTests/ConversationKeychainTests.swift`。

**Interfaces:** `TranslationKeychain.Credential` 增加 `.translation` / `.realtimeSpeech`。`read(credential: Credential = .translation) -> String?`、`save(_:credential:) throws`、`remove(credential:) throws` 默认保留现有调用及 `api-key` account；实时 account 为 `realtime-speech-key`。Store 增加 `realtimeConfiguration`、`conversationPreferences`、`conversationRecords`；`saveConversationRecord(_:)`、`updateConversationRecord(_:)`、`renameConversationSpeaker(sessionID:speakerID:name:)`、`deleteConversationRecord(id:)`、`deleteAllConversationRecords()`。

- [ ] **Step 1: 写持久化测试。** `testConversationSettingsAndRecordsSurviveReload` 使用隔离 defaults 保存后新建 store 验证；`testHistoryLoadAndSaveBoundAt200` 预置 201 条仅保留最新 200，保存新项后仍 200；`testUpdatingEvictedOrDeletedRecordCannotResurrectIt` update 不 upsert；`testSpeakerRenameIsScopedToSession` 同 speaker label 不跨 session 改名；`testExistingSingleSpeakerDataRemainsReadable` 保留原记录和偏好。
- [ ] **Step 2: 在具体 iPhone 模拟器运行失败测试。** 生成工程，不把 `AppTests` 文件编进 App。
- [ ] **Step 3: 实现 store 与凭据槽位。** 新 keys 使用 `translation.realtime-configuration.v1`、`translation.conversation-preferences.v1`、`translation.conversation-records.v1`。完整结果独立更新；初始化把未完成的 pending/translating 恢复为 cancelled，queued/speaking 恢复为 cancelled；不自动恢复付费任务。
- [ ] **Step 4: 验证 Keychain 契约和删除。** 测试使用测试专用 service，不能覆盖设备已有 `com.mural.translation`；Keychain helper 可内部注入 service，默认生产值不变。`testCredentialSlotsAreIndependent` 保存两个不同测试字符串、删除实时后翻译仍在；`testSecretsAreAbsentFromDefaultsAndHistory` 检查真实保存数据无测试 Key；全部 test 结束删除专用 service。运行完整 Core/App suite。

### Task 4: 全双工收音、PCM 与有界 WebSocket transport

**Files:** Create `App/RealtimeAudioCapture.swift`、`App/RealtimeSpeechTransport.swift`、`AppTests/RealtimeAudioCaptureTests.swift`、`AppTests/RealtimeSpeechTransportTests.swift`。

**Interfaces:** `@MainActor RealtimeSpeechTransporting` 有 `onEvent: ((UUID, RealtimeSpeechEvent) -> Void)?`、`start(sessionID:configuration:apiKey:languageHints:) async throws`、`finishInput(sessionID:) async throws`、`cancel(sessionID:)`。`RealtimeSpeechEvent`：`requestingPermission/connecting/capturing/message(Data)/interrupted(String)/closed`。生产 `RealtimeSpeechTransport` 注入 WebSocket 边界和音频输入边界，默认使用 URLSession 与 AVAudioEngine；替身在 AppTests。

边界固定为 `@MainActor RealtimeSocketConnection`：`open(url:maximumMessageBytes:) async throws`、`send(_ message: URLSessionWebSocketTask.Message) async throws`、`receive() async throws -> URLSessionWebSocketTask.Message`、`cancel()`；`@MainActor RealtimeAudioCapturing`：`requestPermission() async -> Bool`、`start(onPCM: @escaping @Sendable (Data) -> Void, onInterruption: @escaping @Sendable (String) -> Void) throws`、`stop()`。音频回调在音频线程，PCM 直接进入同步有界缓冲，transport 只在主 actor 发布事件。超时注入 `sleep: (Duration) async throws -> Void`，默认 Task.sleep，测试可推进时钟。

- [ ] **Step 1: 写协议和生命周期失败测试。** `testFirstMessageUsesDocumentedConfiguration` 验证实际发送 JSON 中 key/model/s16le/16000/1 和三个 enable 字段均为 true，没有虚构 type；`testCancelledPermissionCannotOpenSocketOrStartCapture`；`testConnectionTimeoutCancelsResources` 15 秒期限可注入测试时钟；`testOldSessionMessageCannotReachNewSession`；`testUnexpectedSocketClosureInterruptsCapture` 没有 finished 时的关闭或 receive/send 错误必须停止捕获并发布 interrupted；`testFinishSendsEmptyFrameAfterBufferedPCM`，空帧不能先于已接收输入发送。
- [ ] **Step 2: 在模拟器运行失败测试。** 边界替身不触碰麦克风或真实服务。
- [ ] **Step 3: 实现收音和转换。** `.playAndRecord` / `.voiceChat`、AVAudioEngine voice processing、蓝牙 HFP 路由；AVAudioConverter 处理实际硬件 rate/channel，连续转换到 signed Int16 little-endian mono 16 kHz。录音 tap 不发网络请求、不每帧创建 Task；同步有界缓冲加单个异步 writer，唤醒信号可合并但 PCM 不可静默丢弃。2 秒为 32000 个样本 / 64000 字节，计入正在发送帧；超限上报中断并释放资源。
- [ ] **Step 4: 实现连接、发送和取消。** 连接真正打开后才发送 config，再启动捕获；receive 最大消息 262144 bytes；单 writer 串行发送，finishInput 停止 tap 后排空再发空帧，cancel 立即取消 writer/receive/socket 并释放自己拥有的 audio session。首版不重连。send/receive 错误与非主动 socket 关闭先发布 interrupted，再清理并发布 closed；主动 cancel 只清理，旧资源不能清理新会话。后台、音频 interruption、旧设备路由失效发送带 session ID 的中断。回调切主 actor，权限/连接等待均可取消。
- [ ] **Step 5: 验证音频与容量。** `testPCMConversionUsesMono16BitLittleEndian` 用已知采样缓冲检查格式、样本范围和输出通道；`testNetworkCongestionStopsAtTwoSeconds` 满 64000 字节可接受，再增加样本中断而非掉帧；`testPlaybackDoesNotRemoveCaptureTap` 保持收音；`testRouteAndBackgroundInterruptionsReleaseCapture`；真实 route 是否消回声留给 Task 7。运行完整 Core/App suite。

### Task 5: 有界、有序的系统语音播放

**Files:** Create `Core/ConversationSpeechQueue.swift`、`Tests/ConversationSpeechQueueTests.swift`、`App/ConversationSpeechPlayer.swift`、`AppTests/ConversationSpeechPlayerTests.swift`；reuse `App/SpeechVoiceCatalog.swift`。

**Interfaces:** `ConversationSpeechItem: Equatable, Sendable` 有 `segmentID: ConversationSegmentID`、`targetLanguage: ConversationLanguage`、`text: String`、`voiceIdentifier: String?`、`rate: SpeechRate`。`ConversationSpeechQueue` 的 mutating 方法为 `enqueue(_ item: ConversationSpeechItem) -> Bool`、`next() -> ConversationSpeechItem?`、`complete(id: ConversationSegmentID)`、`cancelAll()`；next 标记当前项目，容量含当前项，已有当前项时返回 nil。`@MainActor ConversationSpeechPlaying` 有 `onCompletion: ((ConversationSegmentID, Bool) -> Void)?`、`play(_ item: ConversationSpeechItem, audioMode: ConversationAudioMode) throws`、`stop()`。`ConversationAudioMode` 为 `sharedCapture/standalonePlayback`；完成 Bool 表示成功播放，取消不是成功。

- [ ] **Step 1: 写队列失败测试。** `testFIFOIsStable` 字面预期序列 0/1/2；`testQueueLimitsIncludeCurrentItem` 第 11 项 / 第 2001 字符拒绝，中文按 String.count 而非 UTF-8 字节；`testDuplicateActiveItemIsNotQueuedTwice` 当前/等待项中同 segment/target 拒绝，不留无限已完成 ID 集合；`testCancelReleasesAllCapacity` 清除当前与等待项。
- [ ] **Step 2: 运行 Core 失败测试，实现最小队列，再跑完整 Core suite。** 队列不保存 partial，不创建 timer，不持久化内存积压。
- [ ] **Step 3: 写原生播放器测试并运行失败。** `testSharedCapturePlaybackNeverSwitchesToPlaybackOnlyCategory` 保持共享音频会话；`testMissingVoiceFallsBackToTargetLanguage`；`testStopAndLateDelegateCallbackCannotCompleteNewItem`；`testStandaloneCompletionReleasesOnlyOwnedSession`。
- [ ] **Step 4: 实现播放器并验证。** 复用 SpeechVoiceCatalog 和 SpeechRate，AVSpeechSynthesizer 顺序输出；为 utterance 建立 item/代号映射，不仅依靠当前 item 字段识别 delegate。共享捕获时不 set `.playback`、不停输入、不关闭 capture audio session；停止后单条手动朗读才允许 standalonePlayback。运行完整 Core/App suite。

### Task 6: 多人会话、有限并发翻译和顺序播报协调

**Files:** Create `App/ConversationTranslationScheduler.swift`、`App/ConversationViewModel.swift`、`AppTests/ConversationTranslationSchedulerTests.swift`、`AppTests/ConversationLifecycleTests.swift`。

**Interfaces:** 消费 Tasks 1-5 与现有 `TranslationAPIProviding.translate(text:configuration:apiKey:onPartial:) async throws -> String`。`@MainActor ConversationTranslationScheduler` 有 `enqueue(segment: TranscriptSegment, targets: [ConversationLanguage], configuration: TranslationConfiguration, apiKey: String) -> Bool`、`retry(segment: TranscriptSegment, target: ConversationLanguage, configuration: TranslationConfiguration, apiKey: String) -> Bool`、`cancelAll()`、`onUpdate: ((ConversationSegmentID, ConversationTranslationUpdate) -> Void)?`，update 使用 Task 1 类型，partial 不传给 store。scheduler 仅保留 active/waiting 任务；已完成状态及重试资格由 coordinator 的本地记录判断，不留无限 completed-ID 集合。

`@MainActor ConversationViewModel` 注入 store/api/transport/player 与 credential reader `(TranslationKeychain.Credential) -> String?`。公开 `state`、`currentSpans`、`records`、`errorMessage`、`partialTranslations`、`start() async`、`stop() async`、`interrupt(reason: String)`、`retry(id: ConversationSegmentID, target: ConversationLanguage)`、`speak(id: ConversationSegmentID, target: ConversationLanguage)`、`renameSpeaker(id: ConversationSegmentID, name: String)`。设置通过 `updateRealtimeConfiguration(_ change: (inout RealtimeSpeechConfiguration) -> Void)`、`updateConversationPreferences(_ change: (inout ConversationPreferences) -> Void)`、`saveRealtimeKey(_ value: String) throws`、`removeRealtimeKey() throws` 更新，先 interrupt 再持久化。状态枚举为 `idle/requestingPermission/connecting/listening/finishing/ended/failed`；回调全部校验 session ID 和当前 generation。

- [ ] **Step 1: 写 scheduler 失败测试。** `testAtMostTwoRequestsRunConcurrently` 阻塞替身同时不超过 2；`testThirtyWaitingSegmentsRemainBounded` 31 个等待片段的新增项返回 false，不能丢掉原文；`testLanguageFanOutDeduplicatesTargetsAndSkipsSource` en -> zh/ja 恰好两个方向；`testOneFailureDoesNotOverwriteAnotherSuccess`；`testManualRetryDoesNotDuplicateActiveRequest`；没有自动重试。
- [ ] **Step 2: 运行失败后实现 scheduler。** 并发限制按请求，不按人数；30 个等待片段含其所有目标任务，正在执行的片段不占等待槽但仍保留去重状态。复制翻译配置，只改变 source/target，不改变用户 Base URL/模型。完成、失败和取消各自发布；只显式 retry 失败/取消/manualRequired 的一个目标。
- [ ] **Step 3: 写协调器失败测试。** `testInvalidSettingsDoNotRequestPermissionOrNetwork` 缺翻译/语音 Key 不启动；`testConfirmedSourceIsSavedBeforeTranslationCompletes`；`testUnknownLanguagePreservesOriginalWithoutRequest`；`testSameLanguageDifferentSpeakersStayDistinct`；`testManualRetryDoesNotRepeatSuccessOrActiveRequest` 成功/活跃目标不再发请求，失败目标可单独重试；`testOutOfOrderCompletionsSpeakInSourceOrder` 第 1 片段晚于第 2 完成仍按 1/2 播放；第一失败跳过不永久堵塞。
- [ ] **Step 4: 实现协调器。** 每次开始创建 UUID/decoder；确认片段先保存再申请翻译，超容量标 manualRequired；当前字幕只展示 decoder.currentSpans。自动播放只选 playbackLanguage，用该语言 voice/rate；按所有确认片段顺序维护播放游标，前项仍 translating 时不插播后项，超队列容量保留字幕为 notSpoken。records 最多 200 条；partials 和播放排序只跟踪尚未结束且仍保留的任务，完成后释放，历史被裁剪/删除时清掉关联缓存，晚到 update 不复活记录。重试和手动朗读只在 ended/failed 可用，不重启录音；成功或 active 目标由 coordinator 拒绝重试。
- [ ] **Step 5: 测试正常停止与强制取消。** `testGracefulStopKeepsDrainTranslationsButNeverRestartsSpeech` 停音频/停止队列，finished 前的 final 仍翻译/保存，不播放；`testDrainTimeoutPreservesCommittedHistory` 5 秒期限取消 transport 但保留已提交原文；`testBackgroundCancelsLateTranslationAndSpeechCallbacks` 不再保存/播报；`testRestartRejectsOldSessionResults`；`testDeletedHistoryIsNotResurrectedByCompletion`；`testPartialTranslationIsNeverPersistedOrSpoken`；`testLongSessionReleasesCompletedTrackingAndEvictedPartials` 连续完成 500 段后 records 为最新 200，active/partial/排序跟踪归零且旧完成不写历史。停止超时从调用 stop 时计时，包含 PCM 排空；不提交 decoder 内未成片的内容。finished/超时后既有完整片段的翻译仍可完成，但新 start 和 interrupt 使旧 generation 无效。
- [ ] **Step 6: 运行完整 Core/App suite。** 所有 continuation 有收尾，测试对生产状态/持久化/播放结果断言，不只断言替身存在或函数被调用。

### Task 7: 中文页面、互斥麦克风和最终验收

**Files:** Create `App/ConversationView.swift`、`App/ConversationSettingsView.swift`、`App/ConversationHistoryView.swift`、`AppTests/ConversationIntegrationTests.swift`；Modify `App/MuralApp.swift`、`App/RootView.swift`、`App/LibraryViews.swift`、`docs/build-and-test.md`、`docs/run-on-iphone.md`、`README.md`；Regenerate `Mural.xcodeproj`。

**Interfaces:** `ConversationView(model:)`、`ConversationSettingsView(model:)`、`ConversationHistoryView(model:)`。MuralApp 持有与单人共享 store 的 `@StateObject ConversationViewModel`；RootView 显式接收两个模型，切到多人页先 suspend 单人，切出多人页先 interrupt 多人，scenePhase 非 active 时两者取消。多人入口是独立 tab，不暴露旧 `.twoPerson` 按钮模型。

- [ ] **Step 1: 写集成失败测试。** `testConversationPipelineProducesAllTargetTranslationsAndSelectedSpeech` 用真实 decoder/store/scheduler/queue 和 transport/API/TTS 边界替身，喂入 en/zh/ja 三个 speaker，断言全部相应目标结果和仅所选语言播报；`testSwitchingModesReleasesPreviousMicrophoneOwner`；`testSettingsChangeCancelsActiveSessionBeforePersistingNewSettings`，旧 key/address callback 不进入新会话。
- [ ] **Step 2: 运行集成失败测试，再接入页面和生命周期。** 多人设置提供完整 WSS URL/实时模型/独立 Key、2-3 接收语言、自动朗读语言可关闭、每语言声音/速度。使用 SF Symbols、Form/Picker/Toggle，遵循现有 SwiftUI 页风格；不新增整套设计系统。
- [ ] **Step 3: 完成可操作状态。** 开始/停止及权限/连接中取消、临时字幕、说话人改名、原文和所有译文、逐目标错误/手动重试、排队/未朗读、结束后朗读、复制与多人历史删除。多语言部分成功不得显示整个片段失败；首次启用显示重叠语音/外放限制并要求确认，确认前不访问麦克风或服务。不放功能宣传段落；必要的数据发送告知必须真实。
- [ ] **Step 4: 运行完整检查。** `python3 -m unittest discover -s scripts/tests -v`、`swift test --package-path apps/ios`、重新生成工程后 `git diff --exit-code -- apps/ios/Mural.xcodeproj`（在已纳入当前生成结果的基线执行；未提交工作区使用生成前后文件 hash 比较）、完整模拟器 test、generic iOS simulator build、`git diff --check`。没有原生结果时入口集成不记为验证完成。
- [ ] **Step 5: 模拟器界面检查。** 最小和大尺寸 iPhone、Dynamic Type、长字幕/错误、键盘与设置弹层、历史切换，检查中文无截断/重叠、操作状态正确、密钥字段遮挡；真实 endpoint 是用户另行配置，不把合成 pipeline 当真实 API 成功。
- [ ] **Step 6: 真机验收。** 两人/三人、同语言不同人、一人切换语言、偶尔/完全重叠发言、扬声器/耳机/蓝牙、播报期间讲话、权限期间停止、后台切换、断网、队列积压。记录漏识别、说话人误归属、确认至译文/播报的延迟、自声回传；没有实测不得声称回声消除成功或“完全实时可用”。
- [ ] **Step 7: 更新交付说明。** 按源码实现、Core/App tests、构建、模拟器、真实 API、iPhone 分别记录日期与结果；未执行写“未验证”。检查密钥/签名/录音无进入版本控制，保留 MIT 归属，不复制未确认许可的参考 demo。所有必需项有证据后才可完成整个目标。

## 自检与执行交接

已对照 spec 核对：配置/秘密隔离 -> Tasks 1/3；真实协议/限额 -> Task 2；PCM/全双工/停止/中断 -> Task 4；队列/声音 -> Task 5；多目标/并发/取消/历史 -> Tasks 3/6；中文 UI/互斥输入/设备验收 -> Task 7。Review Focus 五类场景均分配到具体测试。2026-10-02 自检补齐 update 类型与边界接口、当前字幕的 final 前缀、三个 enable 字段、非正常断线、设置前取消和长期缓存释放。2026-10-04 状态复核：Tasks 1-7 的源码及测试文件已写入，具体进展见 `.superpowers/sdd/2026-10-02-soniox-multi-speaker-implementation/progress.md`；原生测试、构建与真机门槛仍未执行，不能勾选已验证完成。

审阅时重点确认：独立实时 Key 和 WSS 地址、2-3 接收语言、一种自动播报语言、系统声音、单麦克风重叠限制，以及不把 Windows 检查算作原生成功。建议 Native：主代理在当前会话直接实现每项，保持当前未提交修改；当前没有子代理或独立审查工具，不承诺已做独立审查。

用户已确认当前会话执行方式。计划撰写不是功能实现，勾选步骤必须由实际执行证据支持；源码和测试文件写入不代表未运行的原生验证通过。
