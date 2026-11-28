import XCTest
import SwiftData
import MuralCore
@testable import Mural

@MainActor
final class LearningStoreTests: XCTestCase {
    private func legacyFiles() throws -> LegacyLearningArchive {
        let directory = makeHistoryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return LegacyLearningArchive(storeURL: directory.appendingPathComponent("learning.store"),
                                     backupURL: directory.appendingPathComponent("before-language-modules.json"))
    }

    private func openContext(for files: LegacyLearningArchive) throws -> ModelContext {
        let configuration = ModelConfiguration(url: files.storeURL, cloudKitDatabase: .none)
        return ModelContext(try ModelContainer(for: StoredArchive.self, configurations: configuration))
    }

    func testLegacyLearningExportNeitherCreatesAnArchiveNorWritesBackAMigration() throws {
        let files = try legacyFiles()
        XCTAssertNil(try files.exportData())
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.storeURL.path))
        var archive = Archive()
        archive.schemaVersion = 1
        let openSession = SessionRecord(languageID: LanguageRegistry.defaultID)
        archive.sessions = [openSession]
        var original = try XCTUnwrap(JSONSerialization.jsonObject(with: archive.encoded()) as? [String: Any])
        original["unrecognizedSetting"] = "do-not-export-this-marker"
        let bytes = try JSONSerialization.data(withJSONObject: original)
        do {
            let context = try openContext(for: files)
            context.insert(StoredArchive(payload: bytes))
            try context.save()
        }

        let exported = try XCTUnwrap(files.exportData())
        let decoded = try Archive.decode(exported)
        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertEqual(decoded.sessions.map(\.id), [openSession.id])
        XCTAssertNil(decoded.sessions.first?.endedAt)
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("do-not-export-this-marker"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.backupURL.path))
        let context = try openContext(for: files)
        XCTAssertEqual(try context.fetch(FetchDescriptor<StoredArchive>()).first?.payload, bytes)
    }

    func testExplicitErasureDoesNotRequireDecodingAndPreservesUnrelatedDocuments() throws {
        let files = try legacyFiles()
        do {
            let context = try openContext(for: files)
            context.insert(StoredArchive(payload: Data("unsupported payload".utf8)))
            let unrelated = StoredArchive(payload: Data("unrelated".utf8))
            unrelated.key = "unrelated-test-document"
            context.insert(unrelated)
            try context.save()
        }
        try Data("migration backup".utf8).write(to: files.backupURL)
        XCTAssertThrowsError(try files.exportData())
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.backupURL.path))

        try files.erase()
        try files.erase()

        XCTAssertNil(try files.exportData())
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.backupURL.path))
        let context = try openContext(for: files)
        XCTAssertEqual(try context.fetch(FetchDescriptor<StoredArchive>()).map(\.key), ["unrelated-test-document"])
    }

    func testLegacyErasureHandlesBackupAloneWithoutCreatingStoreOrRecursivelyDeletingDirectories() throws {
        let files = try legacyFiles()
        try FileManager.default.createDirectory(at: files.backupURL, withIntermediateDirectories: false)
        let nested = files.backupURL.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: nested)
        XCTAssertThrowsError(try files.erase())
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
        try FileManager.default.removeItem(at: nested)
        try FileManager.default.removeItem(at: files.backupURL)
        try Data("orphaned backup".utf8).write(to: files.backupURL)
        try files.erase()
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.storeURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.backupURL.path))
    }

    func testInitialSaveFailureDoesNotReturnAnApparentlyUsableStore() {
        enum Failure: Error { case disk }
        XCTAssertThrowsError(try LearningStore(inMemory: true, saveContext: { _ in throw Failure.disk }))
    }

    func testFinalAssessmentPersistsWithoutPageOwnerAndDoesNotAlterNewSession() async throws {
        let store = try LearningStore(inMemory: true)
        var old = SessionRecord(languageID: "es")
        old.append(Fragment(speaker: .user, text: "radio", startMS: 0, endMS: 1000))
        old.endedAt = .now
        store.save(old)
        let newer = SessionRecord(languageID: "es")
        store.save(newer)
        let saved = expectation(description: "Final assessment saved")
        store.submitFinalAssessment(old, onSaved: { _ in saved.fulfill() }) { snapshot, passage in
            let assessment = Assessment(passageID: passage.id, revisionKey: passage.revisionKey, outcome: .success,
                suggestedLevel: 1, nextGoal: "Otra pregunta", capability: "Names an object",
                words: [WordProposal(lemma: "la radio", meaning: "radio", form: "radio", kind: .independent, confidence: 0.95,
                    sourceIDs: passage.fragments.map { $0.id }, quote: passage.text, language: snapshot.languageID)])
            return FinalAssessmentResult(sessionID: snapshot.id, languageID: snapshot.languageID, assessment: assessment)
        }
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(store.sessions.first { $0.id == old.id }?.assessments.count, 1)
        XCTAssertTrue(try XCTUnwrap(store.sessions.first { $0.id == newer.id }).assessments.isEmpty)
    }

    func testFailedDeletionPreservesSessionAndDoesNotCancelAssessment() throws {
        enum Failure: Error { case disk }
        var fail = false
        let store = try LearningStore(inMemory: true, saveContext: { context in
            if fail { throw Failure.disk }
            try context.save()
        })
        let session = SessionRecord(languageID: "en")
        store.save(session)
        var invalidated: [UUID] = []
        store.onSessionInvalidation = { invalidated.append($0) }
        fail = true
        store.deleteSession(session.id)
        XCTAssertEqual(store.sessions.map { $0.id }, [session.id])
        XCTAssertTrue(invalidated.isEmpty)
        fail = false
        store.deleteSession(session.id)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(invalidated, [session.id])
    }

    func testFailedDeleteAllPreservesLearningArchive() throws {
        enum Failure: Error { case disk }
        var fail = false
        let store = try LearningStore(inMemory: true, saveContext: { context in
            if fail { throw Failure.disk }
            try context.save()
        })
        let session = SessionRecord(languageID: "en")
        store.save(session)
        store.updatePreferences {
            $0.learningLanguageID = "es"
            $0.meaningVisible = false
            $0.meaningLanguage = "Spanish"
            $0.sessionMinutes = 30
            $0.hiddenWords = ["en|hello"]
            $0.interests = "Travel"
            $0.hasOnboarded = true
            $0.aiConsentVersion = 2
        }
        var invalidated: [UUID] = []
        store.onSessionInvalidation = { invalidated.append($0) }

        fail = true
        store.deleteAll()

        XCTAssertEqual(store.sessions.map(\.id), [session.id])
        XCTAssertEqual(store.preferences.learningLanguageID, "es")
        XCTAssertEqual(store.preferences.interests, "Travel")
        XCTAssertTrue(invalidated.isEmpty)
        XCTAssertNotNil(store.error)

        fail = false
        store.deleteAll()
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.preferences.learningLanguageID, LanguageRegistry.defaultID)
        XCTAssertTrue(store.preferences.hiddenWords.isEmpty)
        XCTAssertTrue(store.preferences.interests.isEmpty)
        XCTAssertFalse(store.preferences.hasOnboarded)
        XCTAssertNil(store.preferences.aiConsentVersion)
        XCTAssertEqual(invalidated, [session.id])
        XCTAssertNil(store.error)
        let clearedArchive = try Archive.decode(store.exportData())
        XCTAssertEqual(clearedArchive.preferences.learningLanguageID, LanguageRegistry.defaultID)
        XCTAssertTrue(clearedArchive.preferences.hiddenWords.isEmpty)
    }

    func testFailedPreferenceWriteDoesNotGrantConsentOrHideWords() throws {
        enum Failure: Error { case disk }
        var fail = false
        let store = try LearningStore(inMemory: true, saveContext: { context in
            if fail { throw Failure.disk }
            try context.save()
        })
        let consent = store.preferences.aiConsentVersion
        let hidden = store.preferences.hiddenWords
        fail = true
        store.updatePreferences { $0.aiConsentVersion = 2 }
        XCTAssertEqual(store.preferences.aiConsentVersion, consent)
        store.hideWord("en|hello")
        XCTAssertEqual(store.preferences.hiddenWords, hidden)
        XCTAssertNotNil(store.error)
        fail = false
        store.hideWord("en|hello")
        XCTAssertTrue(store.preferences.hiddenWords.contains("en|hello"))
        XCTAssertNil(store.error)
    }

    func testExportedDocumentRetainsArchiveBytes() throws {
        let store = try LearningStore(inMemory: true)
        let session = SessionRecord(languageID: "en")
        store.save(session)
        let data = try store.exportData()
        let document = ExportDocument(data: data)
        XCTAssertEqual(document.data, data)
        XCTAssertEqual(try Archive.decode(document.data).sessions.map { $0.id }, [session.id])
    }

    func testImportSaveFailureThrowsAndRetainsPreviousArchive() throws {
        enum Failure: Error { case disk }
        var fail = false
        let store = try LearningStore(inMemory: true, saveContext: { context in
            if fail { throw Failure.disk }
            try context.save()
        })
        let original = SessionRecord(languageID: "en")
        store.save(original)
        let before = try store.exportData()
        var imported = Archive()
        imported.sessions = [SessionRecord(languageID: "en")]
        fail = true
        XCTAssertThrowsError(try store.importData(imported.encoded()))
        XCTAssertEqual(store.sessions.map { $0.id }, [original.id])
        XCTAssertNotNil(store.error)
        let document = try XCTUnwrap(store.container.mainContext.fetch(FetchDescriptor<StoredArchive>()).first)
        XCTAssertEqual(try Archive.decode(document.payload).sessions.map { $0.id }, try Archive.decode(before).sessions.map { $0.id })
    }

    func testSavedSessionIsEncodedInOriginalArchiveDocument() throws {
        let store = try LearningStore(inMemory: true)
        let session = SessionRecord(languageID: "en")
        store.save(session)
        XCTAssertNil(store.error)
        let document = try XCTUnwrap(store.container.mainContext.fetch(FetchDescriptor<StoredArchive>()).first)
        XCTAssertEqual(document.key, "mural-v1")
        let archive = try Archive.decode(document.payload)
        XCTAssertEqual(archive.sessions.map { $0.id }, [session.id])
    }

    func testImportPreservesLanguageAndInvalidInputDoesNotEraseSessions() throws {
        let store = try LearningStore(inMemory: true)
        store.selectLanguage("en")
        var imported = Archive()
        let session = SessionRecord(languageID: "en")
        imported.sessions = [session]
        try store.importData(imported.encoded())
        XCTAssertEqual(store.language.id, "en")
        XCTAssertThrowsError(try store.importData(Data("invalid".utf8)))
        XCTAssertEqual(store.sessions.map { $0.id }, [session.id])
    }

    func testHidingWordsAndDeletingSessionsPersistWithoutInventingEvidence() throws {
        let store = try LearningStore(inMemory: true)
        let session = SessionRecord(languageID: "en")
        store.save(session)
        XCTAssertTrue(store.learner.words.isEmpty)
        store.hideWord("en|hello|你好")
        var archive = try Archive.decode(store.exportData())
        XCTAssertEqual(archive.preferences.hiddenWords, ["en|hello|你好"])
        store.deleteSession(session.id)
        archive = try Archive.decode(store.exportData())
        XCTAssertTrue(archive.sessions.isEmpty)
        XCTAssertNil(store.error)
    }
}
