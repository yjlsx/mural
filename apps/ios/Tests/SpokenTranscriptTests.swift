import XCTest
@testable import MuralCore

final class SpokenTranscriptTests: XCTestCase {
    func testGrowingAndRevisedResultsReplaceTheCurrentSegment() {
        var transcript = SpokenTranscript()
        for (result, expected) in [
            ("I want", "I want"),
            ("I want to go to the train", "I want to go to the train"),
            ("I want to go to the train station", "I want to go to the train station"),
            ("I wanna go", "I wanna go"),
            ("我想去火车站", "我想去火车站"),
            ("我想去火车展", "我想去火车展"),
            ("我订了票", "我订了票"),
            ("我退了票", "我退了票")
        ] {
            XCTAssertEqual(transcript.update(result), expected, result)
        }
        XCTAssertEqual(transcript.committed, "")
    }

    func testResetAfterPauseKeepsTheEarlierWords() {
        var transcript = SpokenTranscript()
        transcript.update("Where is the train station")
        XCTAssertEqual(transcript.update("How"), "Where is the train station How")
        XCTAssertEqual(transcript.update("How much is a ticket"), "Where is the train station How much is a ticket")
        XCTAssertEqual(transcript.committed, "Where is the train station")
    }

    func testCJKSegmentsJoinWithoutSpaces() {
        var transcript = SpokenTranscript()
        transcript.update("我想去火车站。")
        XCTAssertEqual(transcript.update("请问"), "我想去火车站。请问")
        XCTAssertEqual(transcript.update("请问怎么走"), "我想去火车站。请问怎么走")
        var japanese = SpokenTranscript()
        japanese.update("駅はどこですか")
        XCTAssertEqual(japanese.update("切符"), "駅はどこですか切符")
    }

    func testFinalResultWithTheWholeTurnIsNotDuplicated() {
        var transcript = SpokenTranscript()
        transcript.update("Where is the train station")
        transcript.update("How much")
        XCTAssertEqual(transcript.update("Where is the train station? How much is it?"), "Where is the train station? How much is it?")
        XCTAssertEqual(transcript.committed, "")
        XCTAssertEqual(transcript.update("How much is it?"), "Where is the train station? How much is it?")
    }

    func testFinalResultWithOnlyTheLastSegmentKeepsTheEarlierWords() {
        var transcript = SpokenTranscript()
        transcript.update("我想去火车站")
        transcript.update("请问")
        transcript.update("请问怎么走")
        XCTAssertEqual(transcript.update("请问怎么走？"), "我想去火车站请问怎么走？")
    }

    func testRepeatedTailIsKeptOnce() {
        var transcript = SpokenTranscript()
        transcript.update("I said thank")
        XCTAssertEqual(transcript.update("Thank"), "I said Thank")
        XCTAssertEqual(transcript.update("Thank you very much"), "I said Thank you very much")
    }

    func testShortOrSimilarLengthRewritesDoNotStartANewSegment() {
        XCTAssertFalse(SpokenTranscript.startsNewSegment(previous: "Hello", next: "Hi"))
        XCTAssertFalse(SpokenTranscript.startsNewSegment(previous: "Ice cream is good", next: "I scream is good"))
        XCTAssertFalse(SpokenTranscript.startsNewSegment(previous: "Where is the station", next: "Where's"))
        XCTAssertFalse(SpokenTranscript.startsNewSegment(previous: "Où est la gare", next: "OU EST"))
        XCTAssertTrue(SpokenTranscript.startsNewSegment(previous: "Where is the train station", next: "Thanks"))
    }

    func testBlankResultsKeepTheTurn() {
        var transcript = SpokenTranscript()
        transcript.update("Where is the train station")
        XCTAssertEqual(transcript.update("  \n"), "Where is the train station")
    }
}
