import SwiftUI
import MuralCore

struct HelpTopic: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let points: [String]

    static let all: [HelpTopic] = [
        HelpTopic(id: "start", title: "开始第一段", symbol: "mic", points: [
            "点底部的「说话」，看到「现在可以说话了」再开口；说完点「结束说话」，译文显示在这一段原文的上方。",
            "也可以在「设置」里打开「停顿自动结束本段」，说完后停顿约 1.2 秒自动结束收音并翻译。",
            "不方便开口时，点左下角的笔形图标输入文字，再点「翻译」。打字不需要麦克风权限。",
            "在「设置」里可以随时查看和切换翻译方式；使用自选接口时，也可以在「说话」按钮下方直接切换「边说边译」或「仅翻译定稿」。",
        ]),
        HelpTopic(id: "languages", title: "选择语言和方向", symbol: "globe", points: [
            "翻译页顶部的「原文语言」和「目标语言」轻点可搜索并切换语种，长按可原地速切常用语种；两种语言都明确时，点中间的「交换语言」可以一键互换。",
            "语言栏下方提供「中 ↔ 英」等常用组合胶囊并自动记住最近用过的语言对，点一下即可切换；选「自动识别」时，点「快捷设置收音语言」可原地展开菜单切换，或在「麦克风语言」中搜索。",
            "两种语言都明确时，底部会同时显示两种语言的语音按钮，面对面轮流开口无需手动切换方向；右上角的「自动朗读译文」轻点开关播报，长按可速切朗读方式与语速。",
            "系统字号调到极大时，语言操作会自动收进左上角的「翻译方向」菜单里。",
        ]),
        HelpTopic(id: "service", title: "本机翻译和自选接口", symbol: "slider.horizontal.3", points: [
            "iOS 18 或更新版本可以把「设置」里的「翻译方式」选为「本机翻译」：无需账号或 Key，首次使用按系统提示下载语言包。",
            "选「自选接口」时，填好地址和 Key 后点「获取模型列表」会自动弹出搜索与分组列表供直接点选，常用服务商也提供推荐模型快捷胶囊，无需手打模型名。文字翻译与语音对话共用同一个接口，Key 只保存在这台 iPhone 的钥匙串里。",
            "使用自选接口时，可以在「设置」里选好「语音字幕模式」和「附带近期对话上下文」，选好后会为当前接口记住，不用每次重选。",
            "出门前可以在「设置」的「会话语言包」里检查说话和回复两个方向的语言包；下载需要联网。",
        ]),
        HelpTopic(id: "playback", title: "听译文", symbol: "speaker.wave.2", points: [
            "点一段右下角的喇叭朗读这一段，再点一次停止。",
            "想慢慢再听一遍，长按喇叭，或点「更多本段操作」，选「慢速朗读本段」。只影响这一次。",
            "在「设置」的「朗读」里可以开关「自动朗读完整译文」、调整语速，也可以点「按语言选择声音」在「本机声音」（支持按语种选声线与音调调节）和「AI 拟真声音」（内置 11 种预设音色并支持自定义音色）之间切换，并「试听当前声音」。",
            "喇叭没出声时先看这一段旁边的提示。缺少朗读声音时，到 iPhone 的「设置 → 辅助功能」下载对应语言的声音，回来再点同一段的喇叭，不用重新翻译。",
        ]),
        HelpTopic(id: "present", title: "给对方看和接话", symbol: "arrow.up.left.and.arrow.down.right", points: [
            "点喇叭旁的放大图标，对方只看到这一段的大字译文，看不到原文和前后的对话。",
            "隔桌面对面把手机放平给对方看时，点大字页右上角的「上下翻转」即可 180 度翻转画面，也可以随时「放大字号」或「缩小字号」。",
            "对方可以在大字页直接听、慢听，也可以用自己的语言说话或打字回复。",
            "卡片左下角的回复按钮可以直接听对方说下一句，回复会单独成为一段。",
        ]),
        HelpTopic(id: "history", title: "历史和收藏", symbol: "clock.arrow.circlepath", points: [
            "译好的句子默认保存在本机的「历史」里，最多 \(TranslationHistoryFile.limit) 条。点星标收藏的句子不会被新译文挤掉，空会话首页也会展示「常用收藏短语」供一键出示。",
            "在历史里可以搜索原文或译文、按收藏或语言方向筛选、重听、放大给对方看，也可以长按卡片快捷操作或点「放回翻译框」接着修改；会话页顶部还支持一键「复制本次会话」。",
            "不想保存时，到「设置 → 隐私与数据」关闭「保存翻译历史」，新译文只留在当前会话。",
            "收藏的常用句可以在「隐私与数据」里导出成文本带走。",
        ]),
        HelpTopic(id: "privacy", title: "数据去了哪里", symbol: "lock", points: [
            "Mural 没有账号，也没有自己的服务器。历史只存在这台 iPhone 上，Key 存在钥匙串里。",
            "使用自选接口时，原文会发往你授权的地址；系统语音识别可能把音频发送给 Apple。Mural 不保存录音。",
            "复制的原文和译文只写入本机剪贴板，10 分钟后过期。",
        ]),
        HelpTopic(id: "trouble", title: "遇到问题时", symbol: "wrench.and.screwdriver", points: [
            "点「说话」后提示没有权限：到 iPhone 的「设置」里允许 Mural 使用麦克风和语音识别，或者先改用键盘。",
            "翻译失败时，原文会留在会话里。按提示核对网络或接口后点「重试本段」，不用重新输入。",
            "原文超过 \(TranslationConfiguration.maximumInputCharacters.formatted()) 字时，点「拆成两段」，核对后分别翻译。",
            "历史打不开时先不要清空：解锁 iPhone 后点「重新读取历史」；仍然失败，就到「隐私与数据」预览并导出还能读取的记录。",
        ]),
    ]
}

struct HelpView: View {
    @State private var expanded: Set<String> = [HelpTopic.all[0].id]

    var body: some View {
        List {
            ForEach(HelpTopic.all) { topic in
                let open = expanded.contains(topic.id)
                Section {
                    Button {
                        if open { expanded.remove(topic.id) } else { expanded.insert(topic.id) }
                    } label: {
                        HStack {
                            Label {
                                Text(topic.title)
                                    .font(.headline)
                                    .foregroundStyle(MuralColor.ink)
                            } icon: {
                                Image(systemName: topic.symbol)
                                    .foregroundStyle(MuralColor.orange)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: open ? "chevron.up" : "chevron.down")
                                .muralSymbolSwap(open)
                                .font(.footnote.weight(.semibold)).foregroundStyle(MuralColor.secondary).accessibilityHidden(true)
                        }
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(MuralColor.ink)
                    .accessibilityValue(open ? "已展开" : "已收起")
                    .accessibilityHint(open ? "收起这一节" : "展开这一节")
                    .accessibilityIdentifier("help-topic-\(topic.id)")
                    if open {
                        ForEach(topic.points, id: \.self) { point in
                            Text(verbatim: point)
                                .font(.subheadline)
                                .foregroundStyle(MuralColor.ink)
                                .lineSpacing(3)
                                .padding(.vertical, 1)
                                .accessibilityIdentifier("help-point")
                        }
                    }
                }
            }
            .muralListRows()
            Section {
                Text("这些说明保存在应用里，不联网也能查看。")
                    .font(.footnote).foregroundStyle(MuralColor.secondary)
            }
            .listRowBackground(Color.clear)
        }
        .muralListSurface()
        .navigationTitle("使用帮助").navigationBarTitleDisplayMode(.inline)
    }
}
