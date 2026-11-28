# 多人连续翻译：真实接口调研

调研日期：2026-10-02。以下根据当日公开文档和 GitHub 元数据核实，未调用付费接口，未上传音频，也不是已完成的应用功能。

## 用户目标

两人或三人用不同语言自然交谈，应用持续收音，自动标注说话人和语言，显示译文，并用选定的声音读出译文。不要求按 A/B 按钮或为系统轮流停下来。现有中文界面、可配置的翻译 Base URL / 模型 / API Key、本机历史和 iOS-only 范围保持不变。

## 可参考的项目

- [Soniox 官方语音到语音翻译示例](https://github.com/soniox/soniox_examples/tree/master/apps/soniox-speech-to-speech-translation-demo)：已经展示麦克风输入、自动语言识别、流式译文和合成语音，也可启用说话人标注。它是 FastAPI + HTML/JS 参考实现，不是可直接复刻的 Swift iOS 应用。官方 GitHub 元数据未提供 license，仓库根目录也没有 LICENSE；在许可核实前，只参考公开 API 协议，不复制其源代码或引入其后端。
- [Argmax OSS Swift（原 WhisperKit）](https://github.com/argmaxinc/argmax-oss-swift)：GitHub 当前元数据标为 MIT，定位为 Apple Silicon 设备端语音 AI。可作为离线语音能力候选，但仓库存在不等于已证明多人实时识别、重叠语音分离和全双工翻译能在目标 iPhone 上运行。需要另外核实模型许可、设备要求、实时延迟、内存和说话人能力。

结论：有成熟的协议和参考流水线可用，但当前未找到并验证一个可原样迁移、许可明确、满足三人全双工需求的 Swift 应用。

## Soniox 的已核实接口

来源：

- [实时 STT WebSocket](https://soniox.com/docs/api-reference/stt/websocket-api)
- [说话人标注及限制](https://soniox.com/docs/stt/concepts/speaker-diarization)
- [端点检测](https://soniox.com/docs/stt/rt/endpoint-detection)
- [语音到语音参考实现说明](https://soniox.com/docs/demo-apps/soniox-speech-to-speech-translation)

实际默认连接地址是 `wss://stt-rt.soniox.com/transcribe-websocket`。设备应允许单独配置完整 WebSocket URL、实时模型和专用 Key，不能从 Chat Completions 的 Base URL 猜测路径，也不能认为所有 OpenAI-compatible 服务支持这个协议。

首条消息是 JSON 配置，不带虚构的 `session.configure` 类型。以下展示配置字段形状；Key 从设备 Keychain 读取，示例不会实际发出请求：

```json
{
  "api_key": "<device-owner-key>",
  "model": "stt-rt-v5",
  "audio_format": "s16le",
  "sample_rate": 16000,
  "num_channels": 1,
  "language_hints": ["en", "zh", "ja"],
  "enable_speaker_diarization": true,
  "enable_language_identification": true,
  "enable_endpoint_detection": true
}
```

配置后发送二进制音频帧。结束输入发送空 WebSocket 帧，继续接收直到 `finished: true`。错误响应有 `error_code` / `error_type` / `error_message`。

返回的是 `tokens` 数组，不是 `event_id` / `speaker_id` / `transcript.final`：

```json
{
  "tokens": [
    {
      "text": "Hello",
      "start_ms": 600,
      "end_ms": 760,
      "confidence": 0.97,
      "is_final": true,
      "speaker": "1",
      "language": "en"
    }
  ],
  "final_audio_proc_ms": 760,
  "total_audio_proc_ms": 880
}
```

非 final token 是可修订的显示内容，不能每次收到就追加到历史。final token 需要按时间、说话人和语言拼接；`<end>` 是完整片段的端点标记，不是需要翻译的文本。每个最终片段的本地 ID 应由会话和序号产生，而不是要求服务提供不存在的 `event_id`。

原生翻译支持 one_way / two_way。三种接收语言不是原生 two_way 配置能表达的：可让实时服务只做转写和标注，最终片段再发给用户配置的 Chat Completions 接口，按不同目标语言分发译文。翻译请求要有限并发，停止后丢弃旧会话结果，同一接收语言避免重复请求和朗读。

## 必须修正的假设

- 说话人标签回答“谁在何时说话”，不是姓名识别，也不保证预设参与者与 `speaker: "1"` 的对应关系。默认可以显示“说话人 1/2/3”，允许改名；不同人可以使用相同语言，不应因此拒绝会话。
- 语言来自实时服务的 token 标签；中文语言名与 ISO 代码的转换属于确定性映射。不能根据一段文本猜测姓名或把语言当成唯一身份。
- Soniox 文档称实时标注比异步标注更容易出错，临时归属可能修订。开启端点检测会提早 final，进一步影响准确率。因此必须提供清楚的限制说明，并用真实对话评估延迟与准确率。
- 说话人标注不等于分离两个完全同时说话的人。现有文档不能证明单麦克风下重叠发言零漏识别，应用不能承诺这一点。
- 播放期间停麦克风或丢弃所有音频会漏掉用户说话，违背连续对话目标。设备需要真实的全双工音频路径与回声消除，并验证合成语音不被再次转写。服务文档没有证明能替客户端消除外放回声。
- 一台手机的扬声器只能顺序播放。三人高频交谈时，全部语言都朗读会产生积压；应保留所有字幕译文，同时设置选定的朗读目标语言和有上限的播放队列，明确显示排队或未朗读状态，不能静默丢失已显示的翻译。

## 后续验证门槛

1. 用服务文档的真实 token fixtures 测试非 final 修订、跨帧端点、说话人变化、语言变化、流结束、错误、超大事件和会话取消。模拟数据通过不等于真实识别效果通过。
2. 模拟器验证配置持久化、专用 Keychain、WebSocket 生命周期、并发翻译与播放排队，再做 Swift/Xcode 构建。
3. 真机分别验证两人和三人自然交谈、重叠发言、外放/耳机/蓝牙、录音过程中朗读、权限取消、后台切换、连接中断和播放积压。记录漏识别与错误归属，而不是仅确认 UI 有文字。

当前没有实时服务凭据、Mac 构建结果或 iPhone 音频结果。这份调研消除了旧方案的协议假设，但不代表多人功能已经实现或可用。
