import SwiftUI
import Combine
import MuralCore

struct HistoryQuery {
    private let terms: [String]
    var isEmpty: Bool { terms.isEmpty }

    init(_ query: String) {
        var seen = Set<String>()
        terms = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { seen.insert($0).inserted }
    }

    func matches(_ record: TranslationRecord) -> Bool {
        terms.allSatisfy { term in
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
            return record.sourceText.range(of: term, options: options, locale: .current) != nil ||
                record.translatedText.range(of: term, options: options, locale: .current) != nil
        }
    }
}

struct HistoryDaySection: Identifiable {
    let id: String
    let title: String
    let records: [TranslationRecord]

    static func sections(for records: [TranslationRecord], now: Date, calendar: Calendar = .current, locale: Locale = .current) -> [HistoryDaySection] {
        var runs: [(day: Date, records: [TranslationRecord])] = []
        for record in records {
            let day = calendar.startOfDay(for: record.createdAt)
            if let last = runs.indices.last, runs[last].day == day {
                runs[last].records.append(record)
            } else {
                runs.append((day, [record]))
            }
        }
        let today = calendar.startOfDay(for: now)
        var occurrences: [Date: Int] = [:]
        return runs.map { run in
            let occurrence = occurrences[run.day, default: 0]
            occurrences[run.day] = occurrence + 1
            return HistoryDaySection(id: "\(run.day.timeIntervalSinceReferenceDate)-\(occurrence)",
                                     title: title(for: run.day, today: today, calendar: calendar, locale: locale), records: run.records)
        }
    }

    private static func title(for day: Date, today: Date, calendar: Calendar, locale: Locale) -> String {
        if day == today { return "今天" }
        if let previous = calendar.date(byAdding: .day, value: -1, to: today), day == calendar.startOfDay(for: previous) { return "昨天" }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: today)
        return day.formatted(sameYear ? style.month().day().weekday() : style.year().month().day())
    }
}

private struct HistoryFavoriteButton: View {
    let record: TranslationRecord
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: record.isFavorite ? "star.fill" : "star")
                .foregroundStyle(record.isFavorite ? MuralColor.orange : MuralColor.secondary)
                .muralSymbolSwap(record.isFavorite)
                .muralIconTarget()
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(.selection, trigger: record.isFavorite)
        .accessibilityLabel(record.isFavorite ? "取消收藏" : "收藏")
        .accessibilityValue(Text(verbatim: "\(record.targetLanguage)，\(record.playbackExcerpt)"))
        .accessibilityIdentifier("favorite-\(record.id)")
    }
}

private struct HistoryPassage: View {
    let content: Text
    let collapsedLines: Int
    let expanded: Bool
    let identifier: String
    @Binding var overflows: Bool
    @State private var visibleHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        content.lineLimit(expanded ? nil : collapsedLines)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !expanded { visibleHeight = $0 } }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(identifier)
            .background(alignment: .topLeading) {
                content.fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    .hidden().accessibilityHidden(true).allowsHitTesting(false)
            }
            .onChange(of: visibleHeight > 0 && fullHeight > visibleHeight + 1, initial: true) { _, clipped in overflows = clipped }
    }
}

private struct HistoryRecordText: View {
    let record: TranslationRecord
    @Binding var expanded: Bool
    @State private var translationOverflows = false
    @State private var originalOverflows = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HistoryPassage(content: Text(verbatim: record.translatedText).font(.headline), collapsedLines: 6,
                           expanded: expanded, identifier: "history-translation", overflows: $translationOverflows)
            HistoryPassage(content: Text(verbatim: record.sourceText).font(.body).foregroundStyle(MuralColor.secondary), collapsedLines: 3,
                           expanded: expanded, identifier: "history-original", overflows: $originalOverflows)
            if expanded || translationOverflows || originalOverflows {
                Button { expanded.toggle() } label: {
                    Label(expanded ? "收起全文" : "展开全文", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MuralColor.orange)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityHint(expanded ? "只显示这条记录的开头" : "显示这条记录完整的译文和原文")
                .accessibilityIdentifier("toggle-history-text")
            }
        }
    }
}

struct TurnHistoryFavorite: View {
    @ObservedObject var store: TranslationStore
    let id: UUID

    var body: some View {
        if case .saved(let saved) = store.historyStatus(for: id) {
            HistoryFavoriteButton(record: saved) { store.toggleFavorite(saved) }
        }
    }
}

private struct HistoryEditRecovery: View {
    let store: TranslationStore
    let id: UUID
    let edit: HistoryRowEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(edit.failureMessage, systemImage: "exclamationmark.triangle").font(.footnote)
            Button(edit.retryTitle) { store.retryHistoryEdit(edit, for: id) }
                .buttonStyle(.bordered)
            Button(edit == .setFavorite(true) ? "放弃这次收藏" : "忽略提示") { store.dismissHistoryEdit(for: id) }
                .buttonStyle(.borderless).font(.footnote)
        }
    }
}

struct TurnHistoryRecovery: View {
    @ObservedObject var store: TranslationStore
    let turn: TranslationRecord

    var body: some View {
        switch store.historyStatus(for: turn.id) {
        case .notSaved(let issue):
            VStack(alignment: .leading) {
                Text(issue.message).font(.footnote)
                Button("重试保存本段") { store.retrySaving(turn) }
                    .buttonStyle(.bordered)
                    .accessibilityHint("仅保存现有译文到本机，不重新翻译")
            }
        case .sessionOnly:
            Text(store.needsHistoryPreferenceReview ? "历史设置待确认，本段未存入翻译历史。可到「历史」选择之后是否保存。" : "仅在本次会话中，未存入翻译历史。")
                .font(.footnote).foregroundStyle(MuralColor.secondary)
                .accessibilityIdentifier("session-only-\(turn.id)")
        case .unconfirmed:
            Text("暂时无法确认本段是否在历史中。可到历史页重新读取。")
                .font(.footnote).foregroundStyle(MuralColor.secondary)
        case .saved: EmptyView()
        }
        if let edit = store.failedHistoryEdits[turn.id], case .setFavorite = edit {
            HistoryEditRecovery(store: store, id: turn.id, edit: edit)
        }
    }
}

struct HistoryView: View {
    private enum Deletion: Identifiable {
        case record(TranslationRecord), all(HistoryEraseScope)
        var id: String {
            switch self { case .record(let record): record.id.uuidString; case .all: "all" }
        }
    }
    @ObservedObject var store: TranslationStore
    let speakingTurnID: UUID?
    let playbackIssue: TurnPlaybackIssue?
    let toggleSpeech: (TranslationRecord) -> Void
    let replaySlowly: (TranslationRecord) -> Void
    let visibleRecordsChanged: ([UUID]) -> Void
    let presentTranslation: (TranslationRecord) -> Void
    let copyTranslation: (TranslationRecord) -> Bool
    let startTranslating: () -> Void
    var onUseAgain: (TranslationRecord) -> Void
    @State private var favoritesOnly = false
    @State private var selectedDirection: String?
    @State private var search = ""
    @State private var deletion: Deletion?
    @State private var needsEraseReview = false
    @State private var expandedRecords = Set<UUID>()
    @State private var copiedRecordID: UUID?
    @State private var dayReference = Date()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    private func directionLabel(for record: TranslationRecord) -> String {
        "\(record.effectiveSourceLanguage) → \(record.targetLanguage)"
    }

    private var availableDirections: [String] {
        var seen = Set<String>()
        return store.records.map(directionLabel(for:)).filter { seen.insert($0).inserted }
    }

    var body: some View {
        let query = HistoryQuery(search)
        let activeDirection = selectedDirection.flatMap { availableDirections.contains($0) ? $0 : nil }
        let showsAllHistory = !favoritesOnly && search.isEmpty && activeDirection == nil
        let favoriteCount = store.records.filter(\.isFavorite).count
        let matches = query.isEmpty ? store.records : store.records.filter(query.matches)
        let scopedMatches = activeDirection.map { pair in matches.filter { directionLabel(for: $0) == pair } } ?? matches
        let visibleRecords = favoritesOnly ? scopedMatches.filter(\.isFavorite) : scopedMatches
        let sections = HistoryDaySection.sections(for: visibleRecords, now: dayReference)
        let footerLayout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
        List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.records) { record in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text("\(record.effectiveSourceLanguage) → \(record.targetLanguage)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(MuralColor.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(MuralColor.butter, in: Capsule())
                                Spacer()
                                Button { onUseAgain(record) } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.subheadline)
                                        .foregroundStyle(MuralColor.secondary)
                                        .muralIconTarget()
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("放回翻译框")
                                HistoryFavoriteButton(record: record) { store.toggleFavorite(record) }
                            }
                            HistoryRecordText(record: record, expanded: Binding(get: { expandedRecords.contains(record.id) }, set: { showsAll in
                                if showsAll { expandedRecords.insert(record.id) } else { expandedRecords.remove(record.id) }
                            }))
                            if let edit = store.failedHistoryEdits[record.id] {
                                HistoryEditRecovery(store: store, id: record.id, edit: edit)
                            }
                            if let issue = playbackIssue, issue.turnID == record.id { TurnPlaybackNotice(issue: issue) }
                            if copiedRecordID == record.id {
                                SettingsStatus(notice: copiedNotice)
                                    .accessibilityElement(children: .combine).accessibilityIdentifier("history-copied")
                            }
                            Rectangle()
                                .fill(MuralColor.hairline)
                                .frame(height: 1)
                            footerLayout {
                                Text(record.createdAt.formatted(date: .omitted, time: .shortened))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(MuralColor.secondary)
                                HStack(spacing: 4) {
                                    Menu {
                                        Button {
                                            let copied = copyTranslation(record)
                                            copiedRecordID = copied ? record.id : nil
                                            if copied { copiedNotice.deliver() }
                                        } label: { Label("复制本段译文", systemImage: "doc.on.doc") }
                                            .accessibilityHint("仅复制到本机，10 分钟内可粘贴")
                                        ShareLink(item: record.translatedText) { Label("分享本段译文", systemImage: "square.and.arrow.up") }
                                        Button(role: .destructive) { deletion = .record(record) } label: { Label("删除本条", systemImage: "trash") }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                            .font(.body)
                                            .foregroundStyle(MuralColor.secondary)
                                            .muralIconTarget()
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("更多本条操作")
                                    .accessibilityValue(Text(verbatim: "\(record.targetLanguage)，\(record.playbackExcerpt)"))
                                    .accessibilityIdentifier("history-more-\(record.id)")
                                    TurnPresentationButton(turn: record) { presentTranslation(record) }
                                    TurnPlaybackButton(turn: record, playing: speakingTurnID == record.id, replaySlowly: { replaySlowly(record) }) { toggleSpeech(record) }
                                }
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .muralCard(MuralColor.paper, cornerRadius: 18, verticalPadding: 10)
                        .contextMenu {
                            Button { toggleSpeech(record) } label: {
                                Label(speakingTurnID == record.id ? "停止朗读" : "朗读本段译文",
                                      systemImage: speakingTurnID == record.id ? "stop.fill" : "speaker.wave.2")
                            }
                            SlowReplayAction { replaySlowly(record) }
                            Button {
                                let copied = copyTranslation(record)
                                copiedRecordID = copied ? record.id : nil
                                if copied { copiedNotice.deliver() }
                            } label: { Label("复制本段译文", systemImage: "doc.on.doc") }
                            Button { presentTranslation(record) } label: { Label("给对方看本段译文", systemImage: "arrow.up.left.and.arrow.down.right") }
                            Button { store.toggleFavorite(record) } label: {
                                Label(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.slash" : "star")
                            }
                            Button { onUseAgain(record) } label: { Label("放回翻译框", systemImage: "arrow.uturn.backward") }
                            ShareLink(item: record.translatedText) { Label("分享本段译文", systemImage: "square.and.arrow.up") }
                            Divider()
                            Button { deletion = .record(record) } label: { Label("删除本条", systemImage: "trash") }
                                .muralDestructiveAction()
                        }
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button { store.toggleFavorite(record) } label: {
                                Label(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.slash.fill" : "star.fill")
                            }
                            .tint(MuralColor.orange)
                        }
                        .swipeActions(allowsFullSwipe: false) { Button("删除") { deletion = .record(record) }.tint(.red) }
                    }
                    .muralListRows(MuralColor.cream)
                } header: {
                    Text(verbatim: section.title).font(.subheadline.weight(.semibold)).foregroundStyle(MuralColor.secondary).textCase(nil)
                        .accessibilityIdentifier("history-day")
                }
            }
        }
        .listStyle(.plain)
        .muralListSurface()
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
            if !store.records.isEmpty && store.historyIssue == nil {
                historyFilterStrip(totalCount: store.records.count, favoriteCount: favoriteCount, activeDirection: activeDirection)
            }
            if store.needsHistoryPreferenceReview {
                VStack(alignment: .leading, spacing: 8) {
                    Label(TranslationStore.historyPreferenceReviewMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(MuralColor.ink)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("history-preference-review")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { historyPreferenceChoices }
                        VStack(alignment: .leading, spacing: 6) { historyPreferenceChoices }
                    }
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading).background(MuralColor.butter)
                .overlay(alignment: .bottom) { Rectangle().fill(MuralColor.hairline).frame(height: 1) }
            }
            if needsEraseReview {
                VStack(alignment: .leading, spacing: 8) {
                    Text("历史已变化，没有删除任何记录。请核对后再决定是否清空。")
                        .font(.footnote).foregroundStyle(MuralColor.ink)
                    Button("知道了") { needsEraseReview = false }
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading).background(MuralColor.butter)
                .overlay(alignment: .bottom) { Rectangle().fill(MuralColor.hairline).frame(height: 1) }
            }
            if let issue = store.historyIssue {
                VStack(alignment: .leading, spacing: 8) {
                    Text(issue.message).font(.footnote).foregroundStyle(MuralColor.ink)
                    if issue.offersRecovery {
                        NavigationLink("前往隐私与数据，尝试导出记录") { PrivacyView(store: store) }
                    }
                    if issue == .notDeleted && showsAllHistory {
                        Button("重试清空全部", action: requestErase).muralDestructiveAction()
                    }
                    Button("重新读取历史") { store.reloadHistory() }
                        .accessibilityHint("只刷新列表，不会重新执行收藏或删除")
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading).background(MuralColor.butter)
                .overlay(alignment: .bottom) { Rectangle().fill(MuralColor.hairline).frame(height: 1) }
            }
            }
        }
        .overlay {
            if visibleRecords.isEmpty && store.historyIssue == nil {
                if !query.isEmpty && favoritesOnly && !scopedMatches.isEmpty {
                    ContentUnavailableView {
                        Label("收藏中没有匹配的记录", systemImage: "star")
                    } description: {
                        Text("未收藏的历史里有匹配项。")
                    } actions: {
                        Button("在全部历史中搜索") { favoritesOnly = false }
                            .buttonStyle(.bordered)
                    }
                } else if activeDirection != nil {
                    ContentUnavailableView {
                        Label("该语言方向下没有匹配记录", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("当前筛选为「\(activeDirection ?? "")」。")
                    } actions: {
                        Button("清除方向筛选") { selectedDirection = nil }
                            .buttonStyle(.bordered)
                    }
                } else if !query.isEmpty { ContentUnavailableView.search(text: search) }
                else {
                    ContentUnavailableView {
                        Label(favoritesOnly ? "还没有收藏" : "还没有翻译记录", systemImage: favoritesOnly ? "star" : "clock")
                    } description: {
                        Text(favoritesOnly ? "点按历史记录旁的星标即可收藏。" : (store.keepsHistory ? "完成的翻译会保存在本机。" : (store.needsHistoryPreferenceReview ? "已暂停保存新译文，请在上方选择是否保存。" : "已关闭保存历史，新译文只留在当前会话。")))
                    } actions: {
                        emptyHistoryAction.buttonStyle(.bordered)
                    }
                }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索原文或译文")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onChange(of: visibleRecords.map(\.id)) { _, ids in visibleRecordsChanged(ids) }
        .onAppear { dayReference = Date() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { dayReference = Date() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in dayReference = Date() }
        .onDisappear { copiedRecordID = nil }
        .navigationTitle(favoritesOnly ? "收藏的翻译" : "翻译历史")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { favoritesOnly.toggle() } label: {
                    Image(systemName: favoritesOnly ? "star.fill" : "star")
                        .foregroundStyle(favoritesOnly ? MuralColor.orange : MuralColor.secondary)
                        .muralSymbolSwap(favoritesOnly)
                }
                .accessibilityLabel(favoritesOnly ? "显示全部记录" : "只看收藏")
            }
            ToolbarItem(placement: .topBarTrailing) {
                if showsAllHistory && (!store.records.isEmpty || store.historyIssue != nil) {
                    Button("清空全部", action: requestErase).muralDestructiveAction()
                        .accessibilityIdentifier("erase-all-history")
                }
            }
        }
        .alert(item: $deletion) { target in
            switch target {
            case .record(let record):
                return Alert(title: Text("从历史删除这条记录？"),
                             message: Text(verbatim: "\(record.effectiveSourceLanguage) → \(record.targetLanguage)\n\(record.playbackExcerpt)\n\n只删除这条历史，不会清除会话画面或已导出的副本。"),
                             primaryButton: .destructive(Text("删除本条")) { store.delete(record) }, secondaryButton: .cancel(Text("取消")))
            case .all(let scope):
                return Alert(title: Text("清空全部翻译历史？"),
                             message: Text(verbatim: scope.warning),
                             primaryButton: .destructive(Text("清空全部")) { needsEraseReview = store.deleteAll(ifUnchangedFrom: scope) == .needsReview }, secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private func historyFilterStrip(totalCount: Int, favoriteCount: Int, activeDirection: String?) -> some View {
        let directions = availableDirections
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "全部 · \(totalCount)", selected: !favoritesOnly && activeDirection == nil) {
                    favoritesOnly = false
                    selectedDirection = nil
                }
                filterChip(title: "收藏 · \(favoriteCount)", symbol: "star.fill", selected: favoritesOnly) {
                    favoritesOnly.toggle()
                }
                if directions.count > 1 {
                    ForEach(directions, id: \.self) { pair in
                        filterChip(title: pair, selected: activeDirection == pair) {
                            selectedDirection = (activeDirection == pair) ? nil : pair
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(MuralColor.cream)
        .overlay(alignment: .bottom) { Rectangle().fill(MuralColor.hairline).frame(height: 1) }
    }

    private func filterChip(title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
            }
            .font(.caption.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? MuralColor.actionText : MuralColor.secondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(selected ? MuralColor.orange : MuralColor.paper, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : MuralColor.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func requestErase() {
        needsEraseReview = false
        deletion = .all(store.historyEraseScope)
    }

    private var copiedNotice: SettingsStatusNotice { .success(TranslationViewModel.copiedNotice) }

    @ViewBuilder private var emptyHistoryAction: some View {
        if favoritesOnly {
            if !store.records.isEmpty {
                Button("查看全部历史") { favoritesOnly = false }
                    .accessibilityIdentifier("history-empty-show-all")
            }
        } else if !store.needsHistoryPreferenceReview {
            VStack(spacing: 8) {
                Button("去翻译一句", action: startTranslating)
                    .buttonStyle(.borderedProminent).tint(MuralColor.orange).foregroundStyle(MuralColor.actionText)
                    .accessibilityHint(store.keepsHistory ? "回到翻译页，不会打开麦克风" : "回到翻译页；当前关闭历史保存，不会打开麦克风")
                    .accessibilityIdentifier("history-empty-start")
                if !store.keepsHistory {
                    NavigationLink("前往隐私与数据") { PrivacyView(store: store) }
                        .buttonStyle(.bordered)
                        .accessibilityHint("可在那里重新开启保存翻译历史")
                        .accessibilityIdentifier("history-empty-privacy")
                }
            }
        }
    }

    @ViewBuilder private var historyPreferenceChoices: some View {
        Button("重新开启保存") { store.keepsHistory = true }
            .accessibilityHint("只保存之后的译文，不补存此前的会话")
        Button("保持关闭") { store.keepsHistory = false }
            .accessibilityHint("新译文继续只留在当前会话")
    }
}
