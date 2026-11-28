# 原版词汇恢复方案（用户已确定范围）

## 已确认方向

用户明确选择：仅恢复原版，不加自评背词。此前提出的手动收词、翻牌和“记住了/忘记了”方案不实施。保留现有中文翻译、多人与 API 配置，不恢复账户、支付或后端。

## 原版机制

基线 2c414b9：ConversationCoordinator 从真实学习会话建立 SessionRecord，调用 TeachingPolicy.assessment 和 APIClient 的结构化评估；结果经 LearningEngine.validate 校验后保存，WordsView 展示 LearningEngine.project 推导的词汇。结束时 FinalAssessmentQueue 补齐评估。不是独立的自评卡片系统。

原版掌握程度依赖独立使用、跨日期和语境的有效证据。收藏、翻译成功、查看答案不得算作独立使用。

## 已落地但未通过原生验收

- 恢复原版词汇核心及其依赖和 27 个回归测试。
- 恢复本地学习档案存储，去除旧密钥代码；导入保存失败回滚。
- 接入中文单词列表、搜索、详情、移除确认、学习语言切换。
- 恢复档案导入，并增加文件导出入口；切入单词页释放音频。
- 从基线逐字节恢复 FinalAssessmentQueue.swift 与 FinalAssessmentTests.swift；尚未连接实际评估提供者。

## 恢复链路的接口证据

原版 APIClient 使用 Responses 接口及 JSON Schema，硬编码 API 地址和模型；LiveTransport 依赖 WebRTC。不能直接复用当前 Chat Completions 翻译请求或 Soniox 识别连接来冒充原版学习对话。后续应保留原版学习协议，适配用户可配置的端点与模型，并在设置中明确区分所需能力。

## 尚需恢复

1. 原版学习对话产生真实片段及辅助状态的链路；不能直接把多人翻译记录冒充用户与 AI 的学习对话。
2. 原版评估请求、上下文和结构化输出校验，接入可配置的 API；不得把只支持翻译的接口宣传成支持原版实时学习协议。
3. 会话结束补评估、取消、重试、修订失效与保存闭环。
4. 端到端验证新用户对话产生词汇，旧档案能读取，原翻译无回归。

## 验收边界

Windows 辅助测试只覆盖工程生成与部分静态约束。必须另行运行 Swift Core 测试、Xcode 模拟器构建和原生测试，并验证 iOS 17.0 TrollStore 设备上的录音、API、词汇积累与朗读。当前未生成或验证新 IPA。
