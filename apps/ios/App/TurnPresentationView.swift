import SwiftUI
import UIKit
import MuralCore

extension ConversationLanguage {
    var draftClipboardActions: (paste: String, copy: String, hint: String) {
        switch self {
        case .zh: ("粘贴剪贴板文字", "复制原文", "仅复制到本机，10 分钟内可粘贴")
        case .en: ("Paste text", "Copy entered text", "Copies to this device only. Paste within 10 minutes.")
        case .ja: ("テキストをペースト", "入力したテキストをコピー", "この端末のみにコピーします。10分以内にペーストしてください。")
        case .ko: ("텍스트 붙여넣기", "입력한 텍스트 복사", "이 기기에만 복사합니다. 10분 안에 붙여넣으세요.")
        case .fr: ("Coller du texte", "Copier le texte saisi", "Copie sur cet appareil uniquement. Collez le texte dans les 10 minutes.")
        case .de: ("Text einsetzen", "Eingegebenen Text kopieren", "Nur auf dieses Gerät kopieren. Innerhalb von 10 Minuten einsetzen.")
        case .es: ("Pegar texto", "Copiar el texto escrito", "Se copia solo en este dispositivo. Pégalo en 10 minutos.")
        case .ru: ("Вставить текст", "Скопировать введённый текст", "Копируется только на это устройство. Вставьте в течение 10 минут.")
        case .pt: ("Colar texto", "Copiar o texto digitado", "Copia apenas para este aparelho. Cole em até 10 minutos.")
        case .it: ("Incolla testo", "Copia il testo inserito", "Copia solo su questo dispositivo. Incolla entro 10 minuti.")
        case .ar: ("لصق النص", "نسخ النص المُدخل", "يُنسخ النص إلى هذا الجهاز فقط. ألصقه خلال عشر دقائق.")
        case .hi: ("टेक्स्ट पेस्ट करें", "लिखा हुआ टेक्स्ट कॉपी करें", "सिर्फ़ इस डिवाइस पर कॉपी होगा। 10 मिनट के अंदर पेस्ट करें।")
        case .th: ("วางข้อความ", "คัดลอกข้อความที่พิมพ์", "คัดลอกไว้ในอุปกรณ์นี้เท่านั้น ให้วางภายใน 10 นาที")
        case .vi: ("Dán văn bản", "Sao chép văn bản đã nhập", "Chỉ sao chép trên thiết bị này. Hãy dán trong vòng 10 phút.")
        }
    }

    var clearDraftActions: (clear: String, question: String, keep: String) {
        switch self {
        case .zh: ("清空输入", "清空当前输入的文字？", "继续编辑")
        case .en: ("Clear text", "Clear the text you entered?", "Keep editing")
        case .ja: ("入力を消去", "入力したテキストを消去しますか？", "編集を続ける")
        case .ko: ("입력 지우기", "입력한 내용을 지울까요?", "계속 편집")
        case .fr: ("Effacer le texte", "Effacer le texte saisi ?", "Continuer la saisie")
        case .de: ("Text löschen", "Den eingegebenen Text löschen?", "Weiter bearbeiten")
        case .es: ("Borrar texto", "¿Borrar el texto que escribiste?", "Seguir editando")
        case .ru: ("Очистить текст", "Удалить введённый текст?", "Продолжить ввод")
        case .pt: ("Apagar texto", "Apagar o texto digitado?", "Continuar editando")
        case .it: ("Cancella testo", "Cancellare il testo inserito?", "Continua a scrivere")
        case .ar: ("مسح النص", "هل تريد مسح النص الذي أدخلته؟", "متابعة التحرير")
        case .hi: ("टेक्स्ट मिटाएँ", "लिखा हुआ टेक्स्ट मिटाएँ?", "लिखना जारी रखें")
        case .th: ("ล้างข้อความ", "ล้างข้อความที่พิมพ์ไว้หรือไม่", "แก้ไขต่อ")
        case .vi: ("Xóa văn bản", "Xóa văn bản vừa nhập?", "Tiếp tục chỉnh sửa")
        }
    }

    var keyboardReplyActions: (type: String, submit: String, hide: String, cancel: String) {
        switch self {
        case .zh: ("打字回复", "翻译", "收起键盘", "取消翻译")
        case .en: ("Type a reply", "Translate", "Hide keyboard", "Cancel translation")
        case .ja: ("文字で返信", "翻訳", "キーボードを閉じる", "翻訳をキャンセル")
        case .ko: ("글로 답하기", "번역", "키보드 닫기", "번역 취소")
        case .fr: ("Écrire une réponse", "Traduire", "Masquer le clavier", "Annuler la traduction")
        case .de: ("Antwort tippen", "Übersetzen", "Tastatur ausblenden", "Übersetzung abbrechen")
        case .es: ("Escribir una respuesta", "Traducir", "Ocultar teclado", "Cancelar traducción")
        case .ru: ("Написать ответ", "Перевести", "Скрыть клавиатуру", "Отменить перевод")
        case .pt: ("Escrever uma resposta", "Traduzir", "Ocultar teclado", "Cancelar tradução")
        case .it: ("Scrivi una risposta", "Traduci", "Nascondi tastiera", "Annulla traduzione")
        case .ar: ("كتابة رد", "ترجمة", "إخفاء لوحة المفاتيح", "إلغاء الترجمة")
        case .hi: ("जवाब लिखें", "अनुवाद करें", "कीबोर्ड छिपाएँ", "अनुवाद रद्द करें")
        case .th: ("พิมพ์ตอบ", "แปล", "ซ่อนแป้นพิมพ์", "ยกเลิกการแปล")
        case .vi: ("Nhập câu trả lời", "Dịch", "Ẩn bàn phím", "Hủy dịch")
        }
    }
}

enum PresentedReply {
    case spoken(ReplyDirection), typed(ReplyDirection)
}

extension TurnPlaybackIssue {
    func message(for reader: ConversationLanguage?) -> String {
        guard let reader else { return message }
        let copy: (route: String, interrupted: String, voice: String, unavailable: String)
        switch reader {
        case .zh: return message
        case .en: copy = ("Audio output changed. Check Control Center before playing: others may hear the translation.", "Playback stopped. Tap Listen to start again.", "No voice is available for this language. You can still read the translation.", "Audio is unavailable. Check the headphones or speaker.")
        case .ja: copy = ("音声の出力先が変わりました。周囲に聞こえる場合があります。再生前にコントロールセンターで確認してください。", "再生が止まりました。もう一度聞くには読み上げボタンを押してください。", "この言語の読み上げ音声がありません。訳文はそのまま読めます。", "音声を出力できません。ヘッドフォンまたはスピーカーを確認してください。")
        case .ko: copy = ("소리 출력 장치가 바뀌었습니다. 다른 사람에게 들릴 수 있으니 재생 전에 제어 센터에서 확인하세요.", "재생이 중단되었습니다. 다시 들으려면 번역 듣기를 누르세요.", "이 언어의 음성을 사용할 수 없습니다. 번역문은 읽을 수 있습니다.", "소리를 재생할 수 없습니다. 헤드폰이나 스피커를 확인하세요.")
        case .fr: copy = ("La sortie audio a changé. Vérifiez le centre de contrôle avant la lecture : d’autres personnes pourraient entendre la traduction.", "La lecture s’est arrêtée. Touchez Écouter pour reprendre depuis le début.", "Aucune voix disponible pour cette langue. La traduction reste lisible.", "Son indisponible. Vérifiez le casque ou le haut-parleur.")
        case .de: copy = ("Die Audioausgabe hat sich geändert. Prüfe vor dem Abspielen das Kontrollzentrum: Andere könnten die Übersetzung hören.", "Die Wiedergabe wurde gestoppt. Tippe auf Vorlesen, um neu zu starten.", "Für diese Sprache ist keine Stimme verfügbar. Du kannst die Übersetzung weiterhin lesen.", "Keine Audioausgabe möglich. Prüfe Kopfhörer oder Lautsprecher.")
        case .es: copy = ("La salida de audio ha cambiado. Revisa el centro de control antes de reproducir: otras personas podrían oír la traducción.", "La reproducción se detuvo. Toca Escuchar para empezar de nuevo.", "No hay una voz disponible para este idioma. Puedes leer la traducción.", "El audio no está disponible. Comprueba los auriculares o el altavoz.")
        case .ru: copy = ("Аудиовыход изменился. Перед воспроизведением проверьте Пункт управления: перевод могут услышать окружающие.", "Воспроизведение остановлено. Нажмите «Прослушать», чтобы начать сначала.", "Для этого языка нет доступного голоса. Перевод по-прежнему можно прочитать.", "Звук недоступен. Проверьте наушники или динамик.")
        case .pt: copy = ("A saída de áudio mudou. Verifique a Central de Controle antes de reproduzir: outras pessoas podem ouvir a tradução.", "A reprodução parou. Toque em Ouvir para recomeçar.", "Não há voz disponível para este idioma. A tradução continua disponível para leitura.", "Áudio indisponível. Verifique os fones de ouvido ou o alto-falante.")
        case .it: copy = ("L’uscita audio è cambiata. Controlla il Centro di Controllo prima di riprodurre: altre persone potrebbero sentire la traduzione.", "La riproduzione si è interrotta. Tocca Ascolta per ricominciare.", "Nessuna voce disponibile per questa lingua. Puoi comunque leggere la traduzione.", "Audio non disponibile. Controlla le cuffie o l’altoparlante.")
        case .ar: copy = ("تغيّر مخرج الصوت. تحقّق من مركز التحكم قبل التشغيل، فقد يسمع الآخرون الترجمة.", "توقف التشغيل. اضغط على الاستماع للبدء من جديد.", "لا يتوفر صوت لهذه اللغة. لا يزال بإمكانك قراءة الترجمة.", "الصوت غير متاح. تحقّق من سماعات الرأس أو مكبر الصوت.")
        case .hi: copy = ("ऑडियो आउटपुट बदल गया है। चलाने से पहले कंट्रोल सेंटर में जाँच लें: आसपास के लोग अनुवाद सुन सकते हैं।", "आवाज़ रुक गई है। शुरू से सुनने के लिए ‘अनुवाद सुनें’ दबाएँ।", "इस भाषा के लिए आवाज़ उपलब्ध नहीं है। आप अनुवाद पढ़ सकते हैं।", "आवाज़ नहीं चल पा रही है। हेडफ़ोन या स्पीकर जाँचें।")
        case .th: copy = ("อุปกรณ์ส่งเสียงเปลี่ยนไป ตรวจสอบศูนย์ควบคุมก่อนเล่น เพราะคนอื่นอาจได้ยินคำแปล", "การเล่นเสียงหยุดแล้ว แตะฟังคำแปลเพื่อเริ่มใหม่", "ไม่มีเสียงอ่านสำหรับภาษานี้ แต่ยังอ่านคำแปลได้", "เล่นเสียงไม่ได้ โปรดตรวจสอบหูฟังหรือลำโพง")
        case .vi: copy = ("Đầu ra âm thanh đã thay đổi. Hãy kiểm tra Trung tâm điều khiển trước khi phát: người khác có thể nghe thấy bản dịch.", "Âm thanh đã dừng. Chạm vào Nghe bản dịch để nghe lại từ đầu.", "Không có giọng đọc cho ngôn ngữ này. Bạn vẫn có thể đọc bản dịch.", "Không phát được âm thanh. Hãy kiểm tra tai nghe hoặc loa.")
        }
        switch reason {
        case .checkOutput: return copy.route
        case .interrupted: return copy.interrupted
        case .missingVoice: return copy.voice
        case .unavailable: return copy.unavailable
        }
    }
}

private extension ConversationLanguage {
    var presentationTools: (slow: String, close: String, flip: String, smaller: String, larger: String, resetSize: String) {
        switch self {
        case .zh: ("慢速朗读本段", "关闭", "上下翻转", "缩小字号", "放大字号", "恢复默认字号")
        case .en: ("Listen slowly", "Close", "Flip upside down", "Smaller text", "Larger text", "Reset text size")
        case .ja: ("ゆっくり聞く", "閉じる", "上下を反転", "文字を小さく", "文字を大きく", "文字サイズをリセット")
        case .ko: ("천천히 듣기", "닫기", "화면 뒤집기", "글자 작게", "글자 크게", "기본 글자 크기")
        case .fr: ("Écouter lentement", "Fermer", "Retourner l’écran", "Réduire le texte", "Agrandir le texte", "Taille par défaut")
        case .de: ("Langsam vorlesen", "Schließen", "Ansicht drehen", "Text kleiner", "Text größer", "Standardgröße")
        case .es: ("Escuchar despacio", "Cerrar", "Girar pantalla", "Reducir texto", "Aumentar texto", "Tamaño predeterminado")
        case .ru: ("Слушать медленно", "Закрыть", "Перевернуть экран", "Уменьшить шрифт", "Увеличить шрифт", "Размер по умолчанию")
        case .pt: ("Ouvir devagar", "Fechar", "Virar tela", "Diminuir texto", "Aumentar texto", "Tamanho padrão")
        case .it: ("Ascolta lentamente", "Chiudi", "Capovolgi schermo", "Riduci testo", "Ingrandisci testo", "Dimensione predefinita")
        case .ar: ("استمع ببطء", "إغلاق", "قلب الشاشة", "تصغير النص", "تكبير النص", "الحجم الافتراضي")
        case .hi: ("धीरे सुनें", "बंद करें", "स्क्रीन पलटें", "फ़ॉन्ट छोटा करें", "फ़ॉन्ट बड़ा करें", "डिफ़ॉल्ट आकार")
        case .th: ("ฟังช้า ๆ", "ปิด", "กลับด้านหน้าจอ", "ลดขนาดอักษร", "เพิ่มขนาดอักษร", "ขนาดเริ่มต้น")
        case .vi: ("Nghe chậm", "Đóng", "Lật ngược màn hình", "Giảm cỡ chữ", "Tăng cỡ chữ", "Cỡ chữ mặc định")
        }
    }

    var presentationActions: (listen: String, stop: String, reply: String, chooseTarget: String) {
        switch self {
        case .zh: ("朗读本段译文", "停止朗读", "用中文回复", "回复要译成哪种语言？")
        case .en: ("Listen", "Stop reading", "Reply in English", "Translate your reply into…")
        case .ja: ("読み上げる", "読み上げを停止", "日本語で返答", "返答の翻訳先を選択")
        case .ko: ("번역 듣기", "읽기 중지", "한국어로 답하기", "답변을 번역할 언어 선택")
        case .fr: ("Écouter", "Arrêter la lecture", "Répondre en français", "Traduire la réponse en…")
        case .de: ("Vorlesen", "Vorlesen stoppen", "Auf Deutsch antworten", "Antwort übersetzen in …")
        case .es: ("Escuchar", "Detener la lectura", "Responder en español", "Traducir la respuesta al…")
        case .ru: ("Прослушать", "Остановить чтение", "Ответить по-русски", "На какой язык перевести ответ?")
        case .pt: ("Ouvir", "Parar a leitura", "Responder em português", "Traduzir a resposta para…")
        case .it: ("Ascolta", "Interrompi la lettura", "Rispondi in italiano", "Traduci la risposta in…")
        case .ar: ("استمع إلى الترجمة", "إيقاف القراءة", "الرد بالعربية", "إلى أي لغة تريد ترجمة ردك؟")
        case .hi: ("अनुवाद सुनें", "पढ़ना बंद करें", "हिन्दी में जवाब दें", "जवाब का अनुवाद किस भाषा में करें?")
        case .th: ("ฟังคำแปล", "หยุดอ่าน", "ตอบเป็นภาษาไทย", "แปลคำตอบเป็นภาษาใด")
        case .vi: ("Nghe bản dịch", "Dừng đọc", "Trả lời bằng tiếng Việt", "Dịch câu trả lời sang ngôn ngữ nào?")
        }
    }
}

struct ReplyLanguageChoices: View {
    let turn: TranslationRecord
    var displayLocale: Locale? = nil
    let action: (ReplyDirection) -> Void

    var body: some View {
        ForEach(ConversationLanguage.allCases, id: \.self) { language in
            if let direction = ReplyDirection(to: turn, choosing: language) {
                Button { action(direction) } label: {
                    Text(verbatim: displayLocale?.localizedString(forLanguageCode: language.rawValue) ?? language.title)
                }
            }
        }
    }
}

struct TurnPresentationButton: View {
    let turn: TranslationRecord
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MuralColor.secondary)
                .muralIconTarget()
                .background(MuralColor.ink.opacity(0.05), in: Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("给对方看本段译文")
        .accessibilityValue(Text(verbatim: "\(turn.targetLanguage)，\(turn.playbackExcerpt)"))
        .accessibilityHint("全屏只展示这一条译文，不会自动朗读")
    }
}

struct TurnPresentationView: View {
    let turn: TranslationRecord
    @ObservedObject var model: TranslationViewModel
    var reply: ((PresentedReply) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .largeTitle) private var translationSize: CGFloat = 44
    @AppStorage("mural.presentationTextScale") private var textScale: Double = 1.0
    @State private var flipped = false

    private static let minimumScale: Double = 0.70
    private static let maximumScale: Double = 1.45
    private static let scaleStep: Double = 0.15

    private var clampedScale: Double { min(Self.maximumScale, max(Self.minimumScale, textScale)) }
    private var language: ConversationLanguage? { ConversationLanguage.allCases.first { $0.title == turn.targetLanguage } }
    private var locale: Locale { Locale(identifier: (language ?? .zh).translationLocaleIdentifier) }
    private var scrollActions: Bool { dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact }

    private var textSizeControls: some View {
        let tools = (language ?? .zh).presentationTools
        let canShrink = clampedScale > Self.minimumScale + 0.01
        let canGrow = clampedScale < Self.maximumScale - 0.01
        let isDefault = abs(clampedScale - 1.0) < 0.01
        return HStack(spacing: 2) {
            Button {
                textScale = max(Self.minimumScale, clampedScale - Self.scaleStep)
            } label: {
                Image(systemName: "textformat.size.smaller")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(canShrink ? MuralColor.ink : MuralColor.secondary.opacity(0.45))
                    .muralIconTarget()
            }
            .buttonStyle(.plain)
            .disabled(!canShrink)
            .accessibilityLabel(tools.smaller)
            .accessibilityIdentifier("presented-text-smaller")

            Button { textScale = 1.0 } label: {
                Text("\(Int((clampedScale * 100).rounded()))%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isDefault ? MuralColor.secondary : MuralColor.orange)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(isDefault)
            .accessibilityLabel(tools.resetSize)
            .accessibilityIdentifier("presented-text-reset")

            Button {
                textScale = min(Self.maximumScale, clampedScale + Self.scaleStep)
            } label: {
                Image(systemName: "textformat.size.larger")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(canGrow ? MuralColor.ink : MuralColor.secondary.opacity(0.45))
                    .muralIconTarget()
            }
            .buttonStyle(.plain)
            .disabled(!canGrow)
            .accessibilityLabel(tools.larger)
            .accessibilityIdentifier("presented-text-larger")
        }
        .padding(.horizontal, 4)
        .background(MuralColor.cream, in: Capsule())
        .overlay(Capsule().strokeBorder(MuralColor.hairline, lineWidth: 1))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Spacer(minLength: 0)
                            textSizeControls
                        }
                        PresentedTranslationText(text: turn.translatedText, language: language, fontSize: translationSize * CGFloat(clampedScale))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                    .background(MuralColor.paper, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(MuralColor.hairline, lineWidth: 1))
                    .shadow(color: MuralColor.cardShadow, radius: 14, x: 0, y: 4)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 20)
                    if scrollActions { actions }
                }
                if !scrollActions {
                    actions
                        .padding(.top, 12)
                        .padding(.bottom, 10)
                        .background(MuralColor.paper)
                        .overlay(alignment: .top) { Rectangle().fill(MuralColor.hairline).frame(height: 1) }
                        .shadow(color: MuralColor.dockShadow, radius: 14, x: 0, y: -4)
                }
            }
            .rotationEffect(.degrees(flipped ? 180 : 0))
            .background(MuralColor.cream.ignoresSafeArea())
            .navigationTitle(language.flatMap { locale.localizedString(forLanguageCode: $0.rawValue) } ?? turn.targetLanguage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        model.stopSpeaking()
                        dismiss()
                    } label: { Label((language ?? .zh).presentationTools.close, systemImage: "xmark").labelStyle(.iconOnly) }
                        .accessibilityIdentifier("presented-close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if reduceMotion { flipped.toggle() }
                        else { withAnimation(.easeInOut(duration: 0.25)) { flipped.toggle() } }
                    } label: {
                        Label((language ?? .zh).presentationTools.flip, systemImage: flipped ? "arrow.up.and.down.circle.fill" : "arrow.up.and.down.circle")
                            .labelStyle(.iconOnly)
                    }
                    .tint(flipped ? MuralColor.orange : MuralColor.ink)
                    .accessibilityAddTraits(flipped ? .isSelected : [])
                    .accessibilityIdentifier("presented-flip")
                }
            }
        }
        .environment(\.locale, locale)
        .environment(\.layoutDirection, language == .ar ? .rightToLeft : .leftToRight)
        .foregroundStyle(MuralColor.ink)
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if let issue = model.playbackIssue, issue.turnID == turn.id { TurnPlaybackNotice(issue: issue, reader: language) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { playbackButtons }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 10) { playbackButtons }
            }

            if let language, reply != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { replyButtons(language) }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 10) { replyButtons(language) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    @ViewBuilder private var playbackButtons: some View {
        let playing = model.speakingTurnID == turn.id
        let reader = language ?? .zh
        Button { model.toggleSpeech(turn) } label: {
            Label(playing ? reader.presentationActions.stop : reader.presentationActions.listen, systemImage: playing ? "stop.fill" : "speaker.wave.2.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(playing ? MuralColor.actionText : MuralColor.ink)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(playing ? MuralColor.alert : MuralColor.butter, in: Capsule())
        }
        .buttonStyle(.plain)
        .modifier(SlowReplayMenu(title: reader.presentationTools.slow) { model.replaySlowly(turn) })
        .accessibilityIdentifier("presented-playback")
        Button { model.replaySlowly(turn) } label: {
            Label(reader.presentationTools.slow, systemImage: "tortoise")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MuralColor.ink)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(MuralColor.cream, in: Capsule())
                .overlay(Capsule().strokeBorder(MuralColor.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("presented-slow-playback")
    }

    @ViewBuilder private func replyButtons(_ language: ConversationLanguage) -> some View {
        let speechUnavailable = model.needsProviderSetup || model.speechPhase != .idle || model.isTranslating
        let textUnavailable = model.speechPhase != .idle || model.isTranslating
        replyButton(language.presentationActions.reply, symbol: "mic.fill", prominent: true, isDisabled: speechUnavailable, make: PresentedReply.spoken)
            .disabled(model.needsProviderSetup)
            .accessibilityIdentifier("presented-reply")
        replyButton(language.keyboardReplyActions.type, symbol: "keyboard", prominent: false, isDisabled: textUnavailable, make: PresentedReply.typed)
            .accessibilityIdentifier("presented-typed-reply")
    }

    @ViewBuilder private func replyButton(_ title: String, symbol: String, prominent: Bool, isDisabled: Bool, make: @escaping (ReplyDirection) -> PresentedReply) -> some View {
        let label = Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? MuralColor.actionText : MuralColor.ink)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(prominent ? MuralColor.orange : MuralColor.butter, in: Capsule())
            .shadow(color: prominent && !isDisabled ? MuralColor.orange.opacity(0.22) : Color.clear, radius: 8, x: 0, y: 3)
            .opacity(isDisabled ? 0.45 : 1)
        Group {
            if let direction = ReplyDirection(to: turn) {
                Button { reply?(make(direction)) } label: { label }
                    .buttonStyle(.plain)
            } else if let language, turn.sourceLanguage == "自动识别" {
                Menu {
                    Section(language.presentationActions.chooseTarget) {
                        ReplyLanguageChoices(turn: turn, displayLocale: locale) { reply?(make($0)) }
                    }
                } label: { label }
                .menuStyle(.button)
                .buttonStyle(.plain)
            }
        }
        .disabled(model.speechPhase != .idle || model.isTranslating)
    }
}

struct PresentedTranslationText: UIViewRepresentable {
    let text: String
    let language: ConversationLanguage?
    let fontSize: CGFloat

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.isAccessibilityElement = true
        label.accessibilityIdentifier = "presented-translation"
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = text
        label.accessibilityLabel = text
        label.accessibilityLanguage = language?.speechLocaleIdentifier
        label.textAlignment = language == .ar ? .right : (language == nil ? .natural : .left)
        label.textColor = UIColor(MuralColor.ink)
        label.font = .systemFont(ofSize: fontSize, weight: .semibold)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}
