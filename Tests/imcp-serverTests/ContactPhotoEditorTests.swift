import Contacts
import XCTest

final class ContactPhotoEditorTests: XCTestCase {
    func testNormalizesFormattingWithoutMatchingSuffixesOrExtensions() {
        let normalize = ContactPhotoEditor.normalizedPhone
        XCTAssertEqual(normalize("+1 (202) 555-0104"), normalize("1 202.555.0104"))
        XCTAssertNotEqual(normalize("+1 (202) 555-0104"), normalize("2025550104"))
        XCTAssertNil(normalize("+1 (202) 555-0104 x200"))
        XCTAssertNil(normalize("202+5550104"))
        XCTAssertNil(normalize("555"))
        XCTAssertNil(normalize("２０２５５５０１０４"))
    }

    func testExactMatchAcceptsOnlyOneContactAndStopsAtAmbiguity() throws {
        let phone = "+1 (202) 555-0104"
        func contact(_ value: String) -> CNContact {
            let contact = CNMutableContact()
            contact.phoneNumbers = [
                CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: value))
            ]
            return contact
        }
        let first = contact(phone)
        let duplicate = contact("1 202.555.0104")
        let suffixOnly = contact("2025550104")

        var visited = 0
        func match(_ candidates: [CNContact]) throws -> CNContact {
            try ContactPhotoEditor.uniqueContact(matching: phone) { visit in
                for candidate in candidates {
                    visited += 1
                    var stop: ObjCBool = false
                    visit(candidate, &stop)
                    if stop.boolValue { break }
                }
            }
        }

        XCTAssertTrue(try match([suffixOnly, first]) === first)
        XCTAssertThrowsError(try match([suffixOnly])) {
            XCTAssertEqual($0.localizedDescription, "The authorized phone did not match exactly one existing card.")
        }
        visited = 0
        XCTAssertThrowsError(try match([first, duplicate, suffixOnly])) {
            XCTAssertEqual($0.localizedDescription, "The authorized phone did not match exactly one existing card.")
        }
        XCTAssertEqual(visited, 2)
    }

    func testLookupRefusesCallerSuppliedContactFields() async {
        let editor = ContactPhotoEditor()
        do {
            _ = try await editor.lookupTool(["name": .string("Synthetic Contact")])
            XCTFail("Lookup accepted an extra field")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Invalid contact photo request.")
        }
    }

    func testLookupRefusesDeniedContactsPermissionAndDisabledTool() async throws {
        let suite = "imcp-photo-test-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        settings.set(true, forKey: "contactsEnabled")
        let toolSetting = ContactPhotoEditor.enabledKey(for: ContactPhotoEditor.lookupName)
        settings.set(true, forKey: toolSetting)
        let denied = ContactPhotoEditor(settings: settings, hasContactsAccess: { false })
        let permitted = ContactPhotoEditor(settings: settings, hasContactsAccess: { true })
        do {
            _ = try await denied.lookupTool([:])
            XCTFail("Lookup ran with Contacts permission denied")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Contact photo access is unavailable or disabled.")
        }
        settings.set(false, forKey: toolSetting)
        do {
            _ = try await permitted.lookupTool([:])
            XCTFail("Lookup ran after the photo tool was disabled")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Contact photo access is unavailable or disabled.")
        }
    }

    func testReplacementRejectsAFilePathAndUnknownRevision() async {
        let editor = ContactPhotoEditor()
        let unknown = String(repeating: "a", count: 72)
        do {
            _ = try await editor.replaceTool(["revision": .string(unknown), "path": .string("synthetic.png")])
            XCTFail("Replacement accepted a caller-supplied path")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Invalid contact photo request.")
        }
        do {
            _ = try await editor.replaceTool(["revision": .string(unknown)])
            XCTFail("Replacement accepted an unknown revision")
        } catch {
            XCTAssertEqual(
                error.localizedDescription,
                "The contact lookup expired or the Contacts store changed. Run the lookup again."
            )
        }
    }
}
