import XCTest
@testable import MuralCore

final class ConversationSpeechQueueTests: XCTestCase {
    private let session = UUID()
    private func item(_ index: Int, text: String = "你好") -> ConversationSpeechItem {
        ConversationSpeechItem(segmentID: ConversationSegmentID(sessionID: session, sequence: index), targetLanguage: .zh, text: text)
    }

    func testFIFOIsStable() throws {
        var queue = ConversationSpeechQueue()
        for index in 0...2 { XCTAssertTrue(queue.enqueue(item(index))) }
        var order: [Int] = []
        while let value = queue.next() {
            order.append(value.segmentID.sequence)
            XCTAssertNil(queue.next())
            queue.complete(id: value.segmentID)
        }
        XCTAssertEqual(order, [0, 1, 2])
    }

    func testQueueLimitsIncludeCurrentItem() throws {
        var queue = ConversationSpeechQueue()
        XCTAssertTrue(queue.enqueue(item(0)))
        let first = try XCTUnwrap(queue.next())
        for index in 1...9 { XCTAssertTrue(queue.enqueue(item(index))) }
        XCTAssertFalse(queue.enqueue(item(10)))
        queue.complete(id: first.segmentID)
        XCTAssertTrue(queue.enqueue(item(10)))
        queue.cancelAll()
        XCTAssertTrue(queue.enqueue(item(20, text: String(repeating: "中", count: 2000))))
        _ = queue.next()
        XCTAssertFalse(queue.enqueue(item(21, text: "文")))
    }

    func testDuplicateActiveItemIsNotQueuedTwice() {
        var queue = ConversationSpeechQueue()
        XCTAssertTrue(queue.enqueue(item(0)))
        XCTAssertFalse(queue.enqueue(item(0)))
        _ = queue.next()
        XCTAssertFalse(queue.enqueue(item(0)))
        queue.complete(id: item(0).segmentID)
        XCTAssertTrue(queue.enqueue(item(0)))
    }

    func testCancelReleasesAllCapacity() {
        var queue = ConversationSpeechQueue()
        XCTAssertTrue(queue.enqueue(item(0, text: String(repeating: "x", count: 2000))))
        _ = queue.next()
        queue.cancelAll()
        XCTAssertNil(queue.next())
        XCTAssertTrue(queue.enqueue(item(1, text: String(repeating: "x", count: 2000))))
    }

    func testRetainingHistoryRemovesDeletedCurrentAndReleasesCapacity() throws {
        var queue = ConversationSpeechQueue()
        XCTAssertTrue(queue.enqueue(item(0, text: String(repeating: "x", count: 1998))))
        XCTAssertEqual(queue.next()?.segmentID.sequence, 0)
        XCTAssertTrue(queue.enqueue(item(1)))
        queue.retain(segmentIDs: [item(1).segmentID])
        XCTAssertTrue(queue.enqueue(item(2, text: String(repeating: "x", count: 1998))))
        let next = try XCTUnwrap(queue.next())
        XCTAssertEqual(next.segmentID.sequence, 1)
        queue.complete(id: next.segmentID)
        XCTAssertEqual(queue.next()?.segmentID.sequence, 2)
    }

    func testRetainingHistoryKeepsCurrentAndWaitingOrder() throws {
        var queue = ConversationSpeechQueue()
        for index in 0...3 { XCTAssertTrue(queue.enqueue(item(index))) }
        XCTAssertEqual(queue.next()?.segmentID.sequence, 0)
        queue.retain(segmentIDs: [item(0).segmentID, item(2).segmentID, item(3).segmentID])
        XCTAssertNil(queue.next())
        queue.complete(id: item(0).segmentID)
        XCTAssertEqual(queue.next()?.segmentID.sequence, 2)
        queue.complete(id: item(2).segmentID)
        XCTAssertEqual(queue.next()?.segmentID.sequence, 3)
    }
}
