import XCTest

final class FindMyPeopleRowsTests: XCTestCase {
    func testAccessibilityMatchesExactNameAndPreservesCommaInDisplayName() {
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityFields(in: "Example, Alex, Nearby, Now", person: "example, alex"),
            ["Nearby", "Now"]
        )
        XCTAssertNil(
            FindMyPeopleRows.accessibilityFields(in: "Test Person Jr, Nearby, Now", person: "Test Person")
        )
        XCTAssertNil(
            FindMyPeopleRows.accessibilityFields(in: "Directions to Test Person, Now", person: "Test Person")
        )
        XCTAssertEqual(FindMyPeopleRows.accessibilityFields(in: "Test Person", person: "Test Person"), [])
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityFields(in: "Test Person\u{00a0}· Nearby, Now", person: "Test Person"),
            ["Nearby", "Now"]
        )
    }

    func testAccessibilityAvailabilityWithholdsEarlierPlaceAndAge() {
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityResult(fields: ["Nearby", "456 Example St", "Now", "Paused"]),
            ["status": "paused"]
        )
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityResult(fields: ["Home", "2 min. ago", "No Location Found"]),
            ["status": "unavailable"]
        )
        XCTAssertFalse(FindMyPeopleRows.isValidAccessibilityResult(["status": "paused", "place": "Home"]))
    }

    func testAccessibilityKeepsCoarsePlaceAndRejectsAmbiguousFreshness() {
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityResult(fields: ["Nearby", "456 Example St", "Springfield", "Now"]),
            ["status": "reported", "place": "Nearby", "lastSeen": "Now"]
        )
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityResult(fields: ["Springfield", "IL", "3 hr. ago"]),
            ["status": "reported", "place": "Springfield, IL", "lastSeen": "3 hr. ago"]
        )
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityResult(fields: ["1.3 mi", "Springfield", "IL", "Now"]),
            ["status": "reported", "place": "Springfield, IL", "lastSeen": "Now"]
        )
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityResult(fields: ["456 Example St", "Springfield", "IL", "Now"]),
            ["status": "place_withheld", "lastSeen": "Now"]
        )
        XCTAssertNil(FindMyPeopleRows.accessibilityResult(fields: ["Home", "Yesterday"]))
        XCTAssertNil(FindMyPeopleRows.accessibilityResult(fields: ["Work", "Now", "2 min. ago"]))
        XCTAssertFalse(
            FindMyPeopleRows.isValidAccessibilityResult([
                "status": "reported", "place": "456 Example St", "lastSeen": "Now",
            ])
        )
    }

    func testAccessibilityRequiresOneUniqueRow() {
        let row = "Test Person\u{00a0}· Home, Now"
        XCTAssertEqual(
            FindMyPeopleRows.accessibilityResult(
                descriptions: ["Test Person Jr, Work, Now", row],
                person: "Test Person"
            ),
            ["status": "reported", "place": "Home", "lastSeen": "Now"]
        )
        XCTAssertNil(FindMyPeopleRows.accessibilityResult(descriptions: [row, row], person: "Test Person"))
        XCTAssertNil(
            FindMyPeopleRows.accessibilityResult(descriptions: [row, "Test Person"], person: "Test Person")
        )
    }

}
