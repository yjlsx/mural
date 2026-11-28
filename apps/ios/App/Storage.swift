import Foundation
import SwiftData
import Observation
import MuralCore

@Model final class StoredArchive {
    static let documentKey = "mural-v1"
    @Attribute(.unique) var key: String
    var payload: Data
    init(payload: Data) { key = Self.documentKey; self.payload = payload }
}

struct LegacyLearningArchive {
    let storeURL: URL
    let backupURL: URL

    static var local: Self {
        Self(storeURL: ModelConfiguration(isStoredInMemoryOnly: false, cloudKitDatabase: .none).url,
             backupURL: URL.applicationSupportDirectory.appendingPathComponent("Mural", isDirectory: true)
                .appendingPathComponent("before-language-modules.json"))
    }

    private var documents: FetchDescriptor<StoredArchive> {
        let key = StoredArchive.documentKey
        return FetchDescriptor(predicate: #Predicate<StoredArchive> { $0.key == key })
    }

    private func existingContext(allowsSave: Bool) throws -> ModelContext? {
        do { _ = try FileManager.default.attributesOfItem(atPath: storeURL.path) }
        catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { return nil }
        let configuration = ModelConfiguration(url: storeURL, allowsSave: allowsSave, cloudKitDatabase: .none)
        let container = try ModelContainer(for: StoredArchive.self, configurations: configuration)
        return ModelContext(container)
    }

    func exportData() throws -> Data? {
        guard let context = try existingContext(allowsSave: false), let document = try context.fetch(documents).first else { return nil }
        return try Archive.decode(document.payload).encoded()
    }

    func erase() throws {
        if let context = try existingContext(allowsSave: true) {
            for document in try context.fetch(documents) { context.delete(document) }
            if context.hasChanges { try context.save() }
        }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: backupURL.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.removeItem(at: backupURL)
        } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { return }
    }
}

@MainActor @Observable final class LearningStore {
    static let legacySettingsKey = "learning.api-configuration.v1"
    private(set) var archive = Archive()
    var error: String?
    @ObservationIgnored var onSessionInvalidation: ((UUID) -> Void)?
    @ObservationIgnored private var finalAssessments: [UUID: FinalAssessmentQueue] = [:]

    func submitFinalAssessment(_ session: SessionRecord, onSaved: @escaping (SessionRecord) -> Void = { _ in }, assess: @escaping (SessionRecord, Passage) async throws -> FinalAssessmentResult) {
        guard finalAssessments[session.id] == nil else { return }
        let queue = FinalAssessmentQueue(assess: assess)
        queue.onResult = { [weak self] result in
            guard let self, let updated = result.applying(to: self.sessions.first(where: { $0.id == result.sessionID })) else { return }
            self.save(updated)
            if self.error == nil { onSaved(updated) }
        }
        queue.onSettled = { [weak self] id in self?.finalAssessments.removeValue(forKey: id) }
        if queue.submit(session) { finalAssessments[session.id] = queue }
    }

    private func invalidateSession(_ id: UUID) {
        finalAssessments[id]?.cancel(id)
        onSessionInvalidation?(id)
    }
    let container: ModelContainer
    private var document: StoredArchive
    @ObservationIgnored private let saveContext: (ModelContext) throws -> Void
    private let migrationBackupURL: URL?
    init(inMemory: Bool = false, saveContext: @escaping (ModelContext) throws -> Void = { try $0.save() }) throws {
        self.saveContext = saveContext
        migrationBackupURL = inMemory ? nil : LegacyLearningArchive.local.backupURL
        container = try ModelContainer(for: StoredArchive.self, configurations: ModelConfiguration(isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none))
        let context = container.mainContext
        if let existing = try context.fetch(FetchDescriptor<StoredArchive>()).first {
            document = existing
            archive = try Archive.decode(existing.payload)
            if let backup = migrationBackupURL,
               let root = try JSONSerialization.jsonObject(with: existing.payload) as? [String: Any], root["schemaVersion"] as? Int == 1 {
                let directory = backup.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try existing.payload.write(to: backup, options: [.atomic, .completeFileProtection])
                }
            }
            for i in archive.sessions.indices where archive.sessions[i].endedAt == nil {
                archive.sessions[i].endedAt = .now; archive.sessions[i].endReason = "App closed before finalization"
            }
        } else {
            document = StoredArchive(payload: try Archive().encoded()); context.insert(document)
        }
        // Initialization must fail visibly rather than hand out an unsaved archive.
        // The caller displays a retry screen and never replaces an unreadable store.
        let previousPayload = document.payload
        do {
            document.payload = try archive.encoded()
            try saveContext(context)
        } catch {
            document.payload = previousPayload
            throw error
        }
    }
    var preferences: Preferences { archive.preferences }
    var language: LanguageModule { LanguageRegistry.module(for: preferences.learningLanguageID)! }
    var sessions: [SessionRecord] { archive.sessions.sorted { $0.startedAt > $1.startedAt } }
    var learningSessions: [SessionRecord] { sessions.filter { $0.languageID == language.id } }
    var learner: LearnerState { LearningEngine.project(archive.sessions, languageID: language.id, hiddenWords: archive.preferences.hiddenWords) }
    func selectLanguage(_ id: String) {
        guard LanguageRegistry.module(for: id) != nil else { return }
        archive.preferences.learningLanguageID = id; persist()
    }
    func updatePreferences(_ change: (inout Preferences) -> Void) { change(&archive.preferences); persist() }
    func save(_ session: SessionRecord) {
        if let i = archive.sessions.firstIndex(where: { $0.id == session.id }) { archive.sessions[i] = session }
        else { archive.sessions.append(session) }
        persist()
    }
    func deleteSession(_ id: UUID) {
        archive.sessions.removeAll { $0.id == id }
        if persist() { invalidateSession(id) }
    }
    func hideWord(_ id: String) { archive.preferences.hiddenWords.append(id); persist() }
    func correctPassage(sessionID: UUID, passageID: String, text: String) {
        guard let index = archive.sessions.firstIndex(where: { $0.id == sessionID }),
              let passage = archive.sessions[index].passages.first(where: { $0.id == passageID && $0.speaker == .user }) else { return }
        for (offset, fragment) in passage.fragments.enumerated() {
            archive.sessions[index].correctFragment(id: fragment.id, text: offset == 0 ? String(text.prefix(10_000)) : "")
        }
        if persist() { invalidateSession(sessionID) }
    }
    func deleteAll() {
        let ids = archive.sessions.map { $0.id }
        archive.sessions = []
        archive.preferences = Preferences()
        guard persist() else { return }
        ids.forEach { invalidateSession($0) }
        if let migrationBackupURL {
            do { try FileManager.default.removeItem(at: migrationBackupURL) }
            catch CocoaError.fileNoSuchFile { return }
            catch { self.error = "学习记录已从应用移除，但无法删除旧版学习备份。请重试。" }
        }
    }
    func exportData() throws -> Data { try archive.encoded() }
    func importData(_ data: Data) throws {
        let imported = try Archive.decode(data)
        let merged = try archive.merging(imported)
        let payload = try merged.encoded()
        let previousPayload = document.payload
        do {
            document.payload = payload
            try saveContext(container.mainContext)
            archive = merged
            error = nil
        } catch {
            document.payload = previousPayload
            self.error = "导入未保存，原学习档案保持不变。请重试。"
            throw error
        }
    }
    @discardableResult private func persist() -> Bool {
        let previousPayload = document.payload
        do { document.payload = try archive.encoded(); try saveContext(container.mainContext); error = nil; return true }
        catch {
            // Restore both representations so failed changes cannot be autosaved later
            // or mistaken for persisted consent/progress by the UI.
            document.payload = previousPayload
            if let saved = try? Archive.decode(previousPayload) { archive = saved }
            self.error = "无法保存学习进度，本次修改未生效。请重试。"
            return false
        }
    }
}

