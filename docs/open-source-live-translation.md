# 实时会话：开源对照与 Mural 的取舍

核对的是下列固定提交的实现，不是演示视频或项目宣传的延迟数字。仅借鉴交互和算法思路，未引入其代码、模型、服务或依赖。

| GitHub 源码 | 上游怎么做 | Mural 怎么用 |
| --- | --- | --- |
| [RTranslator · WalkieTalkieFragment](https://github.com/niedev/RTranslator/blob/ae96b008e31323ba8b75f94e8b5d4c29b8c1307e/app/src/main/java/nie/translator/rtranslator/voice_translation/_walkie_talkie_mode/_walkie_talkie/WalkieTalkieFragment.java)（Apache-2.0） | 左右麦克风可分别启动第一或第二种语言的识别，手动模式不必先猜说话语言。 | 不再加一个模式页。每段可用目标语言回复，识别出有效语音后才切换方向。原文为自动识别时，优先用本机翻译返回的原文语言；没有可用信息则手选，不从译文猜测。 |
| [Whisper-Streaming · HypothesisBuffer.flush](https://github.com/ufal/whisper_streaming/blob/6da90b44b7e50d79695e68166d2a2c7609c75abb/whisper_online.py)（MIT） | 比较连续两轮解码的词，提交相同前缀，把尚会变化的尾部留在缓冲区。 | Apple 提供可修订的整段文字。Mural 按完整字符比较相邻结果，只把重复前缀加重显示，不把它当作定稿。整句改写时，撤下不再匹配的旧译文；迟到的旧响应也不能把它显示回来。 |
| [WhisperLiveKit · 字幕界面](https://github.com/QuentinFuxa/WhisperLiveKit/blob/edcbaef02f386d4774f978e4a87e59029337d045/whisperlivekit/web/live_transcription.js)（Apache-2.0） | 临时转写和临时翻译分开传给界面；更新后可滚到最新内容。 | 保留独立的临时原文、临时译文和定稿卡片；默认跟随最新，向前翻阅或点暂停时不抢滚动位置，点「回到最新」恢复。 |

**边界：** 回复仍需用户点按，不后台续录，不做声纹或多人身份识别。外部临时字幕仍经接收地址确认，支持只发送定稿。只有系统给出最终原文，才会复用完整匹配的预览或请求最终翻译；预览不单独朗读、入库。没有用上游的基准代替 Mural 的真机延迟测量。

**复核：** Swift 包的 `LiveConversationTests` 覆盖连续假设的增长、缩短、改写、组合字符和回复方向；应用的 `TranslationLifecycleTests` 覆盖静音回复、识别语言、实际请求配置，以及改口后迟到的流式响应。显示、回看操作、真实麦克风和朗读按 [iPhone 验收步骤](run-on-iphone.md) 检查。
