import Contacts
import XCTest

final class ContactFieldsTests: XCTestCase {
    func testReciprocalSpouseKeepsOtherEntriesAndSupportsTargetedChanges() throws {
        let first = CNMutableContact()
        first.givenName = "Synthetic First"
        first.departmentName = "Fixture"
        let friend = CNLabeledValue(
            label: CNLabelContactRelationFriend,
            value: CNContactRelation(name: "Synthetic Friend")
        )
        first.contactRelations = [friend]
        let second = CNMutableContact()
        second.givenName = "Synthetic Second"

        try addSpouse(to: first, name: second.givenName)
        let spouseID = try XCTUnwrap(first.contactRelations.last?.identifier)
        let spouseRevision = try relationRevision(first, id: spouseID)
        try addSpouse(to: second, name: first.givenName)
        try addSpouse(to: first, name: second.givenName)
        try addSpouse(to: second, name: first.givenName)

        XCTAssertEqual(
            first.contactRelations.map(\.label),
            [CNLabelContactRelationFriend, CNLabelContactRelationSpouse]
        )
        XCTAssertEqual(first.contactRelations.map(\.identifier), [friend.identifier, spouseID])
        XCTAssertEqual(first.contactRelations.last?.value.name, second.givenName)
        XCTAssertEqual(second.contactRelations.map(\.value.name), [first.givenName])
        XCTAssertEqual(first.departmentName, "Fixture")

        try patch(
            first,
            [
                "contactRelations": [
                    [
                        "op": "set", "id": .string(spouseID), "expectedRevision": spouseRevision,
                        "value": "Synthetic Replacement",
                    ]
                ]
            ]
        )
        XCTAssertEqual(first.contactRelations.last?.identifier, spouseID)
        XCTAssertEqual(first.contactRelations.last?.label, CNLabelContactRelationSpouse)
        XCTAssertEqual(first.contactRelations.last?.value.name, "Synthetic Replacement")
        let currentRevision = try relationRevision(first, id: spouseID)
        XCTAssertNotEqual(currentRevision, spouseRevision)
        XCTAssertThrowsError(
            try patch(
                first,
                ["contactRelations": [["op": "remove", "id": .string(spouseID), "expectedRevision": spouseRevision]]]
            )
        ) {
            XCTAssertEqual(($0 as? ContactField.FieldError)?.failure, .staleEntry)
        }
        XCTAssertEqual(first.contactRelations.last?.value.name, "Synthetic Replacement")
        try patch(
            first,
            ["contactRelations": [["op": "remove", "id": .string(spouseID), "expectedRevision": currentRevision]]]
        )
        XCTAssertEqual(first.contactRelations, [friend])
        XCTAssertEqual(second.contactRelations.count, 1)
    }

    func testBadEntryIDsAndConflictingValuesDoNotAlterTheField() throws {
        let card = CNMutableContact()
        try addSpouse(to: card, name: "Synthetic First")
        try addSpouse(to: card, name: "Synthetic Second")
        let original = card.contactRelations
        let currentRevision = try relationRevision(card, id: original[0].identifier)
        XCTAssertThrowsError(
            try patch(
                card,
                [
                    "contactRelations": [
                        ["op": "remove", "id": "unknown-fixture-id", "expectedRevision": currentRevision]
                    ]
                ]
            )
        ) {
            XCTAssertEqual(($0 as? ContactField.FieldError)?.failure, .missingEntry)
        }
        XCTAssertThrowsError(
            try patch(
                card,
                [
                    "contactRelations": [
                        [
                            "op": "set", "id": .string(original[0].identifier), "expectedRevision": currentRevision,
                            "value": "Synthetic Second",
                        ]
                    ]
                ]
            )
        )
        XCTAssertEqual(card.contactRelations, original)
        XCTAssertThrowsError(try ContactField.selected(["note"]))
        XCTAssertThrowsError(try ContactField.selected(["givenName", "givenName"]))
    }

    func testScalarDatesAndStructuredLabeledValuesReadBack() throws {
        let card = CNMutableContact()
        try patch(
            card,
            [
                "contactType": "organization",
                "organizationName": "Synthetic Organization",
                "birthday": ["month": 2, "day": 29],
                "nonGregorianBirthday": ["calendar": "hebrew", "month": 3, "day": 5],
                "dates": [["op": "add", "label": "anniversary", "value": ["month": 9, "day": 22]]],
                "postalAddresses": [
                    [
                        "op": "add", "label": "work",
                        "value": ["subLocality": "Fixture District", "isoCountryCode": "US"],
                    ]
                ],
                "socialProfiles": [["op": "add", "value": ["username": "fixture", "service": "Example"]]],
                "instantMessageAddresses": [
                    ["op": "add", "label": "home", "value": ["username": "fixture", "service": "Jabber"]]
                ],
                "urlAddresses": [["op": "add", "label": "homepage", "value": "https://example.invalid"]],
            ]
        )
        XCTAssertEqual(card.contactType, .organization)
        XCTAssertEqual(card.organizationName, "Synthetic Organization")
        XCTAssertEqual(card.birthday?.day, 29)
        XCTAssertEqual(card.nonGregorianBirthday?.calendar?.identifier, .hebrew)
        XCTAssertEqual(card.dates.first?.label, CNLabelDateAnniversary)
        XCTAssertEqual(card.postalAddresses.first?.value.subLocality, "Fixture District")
        XCTAssertEqual(card.socialProfiles.first?.value.username, "fixture")
        XCTAssertEqual(card.instantMessageAddresses.first?.value.service, "Jabber")
        XCTAssertEqual(card.urlAddresses.first?.label, CNLabelURLAddressHomePage)
        try patch(card, ["birthday": .null, "nonGregorianBirthday": .null, "organizationName": ""])
        XCTAssertNil(card.birthday)
        XCTAssertNil(card.nonGregorianBirthday)
        XCTAssertEqual(card.organizationName, "")
        XCTAssertThrowsError(try patch(card, ["birthday": ["month": 2, "day": 30]]))
        XCTAssertThrowsError(
            try patch(card, ["nonGregorianBirthday": ["calendar": "hebrew", "year": 5786, "month": 1, "day": 31]])
        )
        XCTAssertThrowsError(try patch(card, ["nonGregorianBirthday": ["calendar": "islamic", "month": 13, "day": 1]]))
    }

    func testSelectedReadbackIncludesOnlyRequestedFieldAndStableEntryID() throws {
        let card = CNMutableContact()
        card.givenName = "Synthetic"
        try addSpouse(to: card, name: "Synthetic Spouse")
        let fields = try ContactField.selected(["contactRelations"])
        XCTAssertEqual(
            fields.mapValues { $0.read(card) },
            [
                "contactRelations": [
                    [
                        "id": .string(card.contactRelations[0].identifier), "label": "spouse",
                        "rawLabel": .string(CNLabelContactRelationSpouse),
                        "revision": try relationRevision(card, id: card.contactRelations[0].identifier),
                        "value": "Synthetic Spouse",
                    ]
                ]
            ]
        )
    }

    func testCustomLabelCanRoundTripWithoutBecomingStandard() throws {
        let card = CNMutableContact()
        try patch(card, ["contactRelations": [["op": "add", "rawLabel": "spouse", "value": "Synthetic Custom"]]])
        try addSpouse(to: card, name: "Synthetic Standard")
        let rows = try XCTUnwrap(ContactField.fields["contactRelations"]?.read(card).arrayValue)
        XCTAssertEqual(rows.map { $0.objectValue?["label"] }, ["spouse", "spouse"])
        XCTAssertEqual(rows.map { $0.objectValue?["rawLabel"] }, ["spouse", .string(CNLabelContactRelationSpouse)])
        let entry = try XCTUnwrap(rows.first?.objectValue)
        try patch(
            card,
            [
                "contactRelations": [
                    [
                        "op": "set", "id": try XCTUnwrap(entry["id"]),
                        "expectedRevision": try XCTUnwrap(entry["revision"]),
                        "rawLabel": try XCTUnwrap(entry["rawLabel"]), "value": "Synthetic Revised",
                    ]
                ]
            ]
        )
        XCTAssertEqual(card.contactRelations.map(\.label), ["spouse", CNLabelContactRelationSpouse])
    }

    private func relationRevision(_ card: CNMutableContact, id: String) throws -> Value {
        let rows = ContactField.fields["contactRelations"]?.read(card).arrayValue
        return try XCTUnwrap(rows?.first { $0.objectValue?["id"]?.stringValue == id }?.objectValue?["revision"])
    }

    private func addSpouse(to card: CNMutableContact, name: String) throws {
        try patch(card, ["contactRelations": [["op": "add", "label": "spouse", "value": .string(name)]]])
    }

    private func patch(_ card: CNMutableContact, _ patch: [String: Value]) throws {
        try ContactField.applyPatch(patch, fields: ContactField.selected(Array(patch.keys)), to: card)
    }
}
