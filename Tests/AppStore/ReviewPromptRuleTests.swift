import XCTest
@testable import Arras

final class ReviewPromptRuleTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private let day0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func day(_ n: Int) -> Date { day0.addingTimeInterval(Double(n) * 86_400) }

    private func used(on days: [Int]) -> ReviewPromptRule.State {
        days.reduce(ReviewPromptRule.State()) { ReviewPromptRule.recording(day($1), in: $0, calendar: calendar) }
    }

    func testNeedsThreeDaysAndAPlacedWidget() {
        let twoDays = used(on: [0, 0, 1])
        XCTAssertEqual(twoDays.activeDays.count, 2, "The same day counts once")
        XCTAssertFalse(ReviewPromptRule.shouldAsk(twoDays, hasPlacedWidget: true, version: "2.6.0", now: day(1), calendar: calendar))
        let threeDays = used(on: [0, 1, 5])
        XCTAssertFalse(ReviewPromptRule.shouldAsk(threeDays, hasPlacedWidget: false, version: "2.6.0", now: day(5), calendar: calendar))
        XCTAssertTrue(ReviewPromptRule.shouldAsk(threeDays, hasPlacedWidget: true, version: "2.6.0", now: day(5), calendar: calendar))
    }

    func testOncePerVersionAndEveryNinetyDays() {
        let asked = ReviewPromptRule.asked(used(on: [0, 1, 2]), version: "2.6.0", now: day(2))
        XCTAssertFalse(ReviewPromptRule.shouldAsk(asked, hasPlacedWidget: true, version: "2.6.0", now: day(200), calendar: calendar))
        XCTAssertFalse(ReviewPromptRule.shouldAsk(asked, hasPlacedWidget: true, version: "2.7.0", now: day(60), calendar: calendar))
        XCTAssertTrue(ReviewPromptRule.shouldAsk(asked, hasPlacedWidget: true, version: "2.7.0", now: day(95), calendar: calendar))
    }

    func testRemembersOnlyRecentDays() {
        let state = used(on: Array(0..<45))
        XCTAssertEqual(state.activeDays.count, 30)
        XCTAssertEqual(state.activeDays.last, ReviewPromptRule.dayKey(day(44), calendar: calendar))
    }
}
