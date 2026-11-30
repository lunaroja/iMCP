import AppKit
import Contacts
import ImageIO
import JSONSchema
import UniformTypeIdentifiers

final class ContactPhotoEditor: @unchecked Sendable {
    static let phoneSetting = "contactPhotoTargetPhone"
    static let lookupName = "contacts_lookup_photo_target"
    static let replaceName = "contacts_replace_photo"
    static let toolNames = [lookupName, replaceName]

    static func enabledKey(for name: String) -> String {
        "contactPhotoEditor.\(name)"
    }

    private struct Target {
        let identifier: String
        let phone: String
        let history: Data
        let displayName: String
        let expires: ContinuousClock.Instant
    }

    private struct Receipt: Encodable {
        let status: String
        let verifiedOnMac: Bool
    }

    private let store = CNContactStore()
    private let queue = DispatchQueue(label: "iMCP.contact-photo", qos: .utility)
    private let settings: UserDefaults
    private let hasContactsAccess: @Sendable () -> Bool
    private var targets: [String: Target] = [:]
    @MainActor private static var pickerOpen = false

    init(
        settings: UserDefaults = .standard,
        hasContactsAccess: @escaping @Sendable () -> Bool = {
            CNContactStore.authorizationStatus(for: .contacts) == .authorized
        }
    ) {
        self.settings = settings
        self.hasContactsAccess = hasContactsAccess
    }

    var lookupTool: Tool {
        Tool(
            name: Self.lookupName,
            description:
                "Check the single contact authorized for photo replacement in iMCP settings. Returns a temporary revision for the photo operation.",
            inputSchema: .object(properties: [:], additionalProperties: false),
            annotations: .init(title: "Check Contact Photo Target", readOnlyHint: true, openWorldHint: false)
        ) { arguments in
            guard arguments.isEmpty else { throw Failure.invalidRequest }
            return try await self.onQueue { try self.lookup() }
        }
    }

    var replaceTool: Tool {
        Tool(
            name: Self.replaceName,
            description:
                "Replace the photo on the authorized existing contact. The user selects and approves a local JPEG or PNG on the Mac.",
            inputSchema: .object(
                properties: ["revision": .string(description: "Recent revision from contacts_lookup_photo_target.")],
                required: ["revision"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Replace Contact Photo",
                readOnlyHint: false,
                destructiveHint: true,
                idempotentHint: true,
                openWorldHint: true
            )
        ) { arguments in
            guard arguments.count == 1, let revision = arguments["revision"]?.stringValue,
                revision.utf8.count == 72
            else { throw Failure.invalidRequest }

            let target = try await self.onQueue {
                guard let target = self.targets.removeValue(forKey: revision) else { throw Failure.stale }
                try self.check(target)
                return target
            }
            let url = try await Self.choosePhoto(for: target.displayName)
            try Task.checkCancellation()
            return try await self.onQueue {
                let image = try Self.readPhoto(at: url)
                return try self.replace(target, with: image)
            }
        }
    }

    private func onQueue<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: operation)) }
        }
    }

    private func lookup() throws -> [String: String] {
        let phone = try authorizedPhone(for: Self.lookupName)
        guard let history = store.currentHistoryToken else { throw Failure.stale }
        let contact = try matchingContact(phone: phone)
        guard history == store.currentHistoryToken else { throw Failure.stale }

        let now = ContinuousClock.now
        targets = targets.filter { $0.value.expires > now }
        guard targets.count < 16 else { throw Failure.busy }
        let revision = UUID().uuidString + UUID().uuidString
        let fullName = [contact.givenName, contact.familyName].joined(separator: " ")
        let name = String(
            fullName.unicodeScalars.filter { scalar in
                !CharacterSet.controlCharacters.contains(scalar)
                    && !(0x202A ... 0x202E).contains(scalar.value) && !(0x2066 ... 0x2069).contains(scalar.value)
            }
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.noUniqueMatch }
        targets[revision] = Target(
            identifier: contact.identifier,
            phone: phone,
            history: history,
            displayName: String(name.prefix(160)),
            expires: now.advanced(by: .seconds(180))
        )
        return ["status": "matched", "revision": revision]
    }

    private func check(_ target: Target) throws {
        let phone = try authorizedPhone(for: Self.replaceName)
        guard phone == target.phone, target.expires > .now, target.history == store.currentHistoryToken else {
            throw Failure.stale
        }
    }

    private func authorizedPhone(for tool: String) throws -> String {
        guard (settings.object(forKey: "isEnabled") as? Bool ?? true), settings.bool(forKey: "contactsEnabled"),
            settings.bool(forKey: Self.enabledKey(for: tool)), hasContactsAccess()
        else { throw Failure.permission }
        guard let phone = settings.string(forKey: Self.phoneSetting), Self.normalizedPhone(phone) != nil else {
            throw Failure.targetNotConfigured
        }
        return phone
    }

    static func normalizedPhone(_ phone: String) -> String? {
        let boundary = CharacterSet(charactersIn: "+0123456789()-. ").union(.whitespaces)
        let compact = phone.trimmingCharacters(in: .whitespaces)
        guard compact.utf8.count <= 64, compact.unicodeScalars.allSatisfy(boundary.contains),
            !compact.dropFirst().contains("+")
        else { return nil }
        let digits = compact.filter { ("0" ... "9").contains($0) && $0.isASCII }
        return (7 ... 15).contains(digits.count) ? digits : nil
    }

    private func matchingContact(phone: String) throws -> CNContact {
        let request = CNContactFetchRequest(keysToFetch: [
            CNContactIdentifierKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor, CNContactFamilyNameKey as CNKeyDescriptor,
        ])
        request.unifyResults = false
        request.predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone))
        return try Self.uniqueContact(matching: phone) { visit in
            try store.enumerateContacts(with: request) { contact, stop in
                visit(contact, stop)
            }
        }
    }

    static func uniqueContact(
        matching phone: String,
        enumerate: (_ visit: (CNContact, UnsafeMutablePointer<ObjCBool>) -> Void) throws -> Void
    ) throws -> CNContact {
        guard let normalized = normalizedPhone(phone) else { throw Failure.noUniqueMatch }
        var matches: [CNContact] = []
        do {
            try enumerate { contact, stop in
                if contact.phoneNumbers.contains(where: { normalizedPhone($0.value.stringValue) == normalized }) {
                    matches.append(contact)
                    stop.pointee = ObjCBool(matches.count > 1)
                }
            }
        } catch { throw Failure.unavailable }
        guard matches.count == 1 else { throw Failure.noUniqueMatch }
        return matches[0]
    }

    private func photoRecord(_ identifier: String, mutable: Bool) throws -> CNContact {
        let request = CNContactFetchRequest(keysToFetch: [
            CNContactIdentifierKey as CNKeyDescriptor, CNContactImageDataKey as CNKeyDescriptor,
        ])
        request.unifyResults = false
        request.mutableObjects = mutable
        request.predicate = CNContact.predicateForContacts(withIdentifiers: [identifier])
        var result: CNContact?
        try store.enumerateContacts(with: request) { contact, stop in
            result = contact
            stop.pointee = true
        }
        guard let result, result.identifier == identifier else { throw Failure.stale }
        return result
    }

    private func replace(_ target: Target, with image: Data) throws -> Receipt {
        try check(target)
        guard try matchingContact(phone: target.phone).identifier == target.identifier else { throw Failure.stale }
        let record: CNMutableContact
        do {
            guard let mutable = try photoRecord(target.identifier, mutable: true) as? CNMutableContact else {
                throw Failure.stale
            }
            record = mutable
        } catch { throw Failure.unavailable }
        try check(target)
        if record.imageData == image { return Receipt(status: "already_current", verifiedOnMac: true) }

        record.imageData = image
        let save = CNSaveRequest()
        save.update(record)
        do {
            try store.execute(save)
        } catch let error as CNError where error.code == .recordNotWritable || error.code == .parentContainerNotWritable
        {
            throw Failure.readOnly
        } catch { throw Failure.saveRejected }

        guard (try? photoRecord(target.identifier, mutable: false).imageData) == image else {
            return Receipt(status: "applied_unverified", verifiedOnMac: false)
        }
        return Receipt(status: "updated", verifiedOnMac: true)
    }

    @MainActor private static func choosePhoto(for name: String) async throws -> URL {
        guard !pickerOpen, NSApp.modalWindow == nil else { throw Failure.busy }
        pickerOpen = true
        defer { pickerOpen = false }
        let panel = NSOpenPanel()
        panel.title = "Replace Contact Photo"
        panel.message = "Choose a JPEG or PNG to replace the photo on the contact named \(name)."
        panel.prompt = "Replace Photo"
        panel.allowedContentTypes = [.jpeg, .png]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        let result = await panel.begin()
        guard result == .OK, let url = panel.url else { throw Failure.cancelled }
        return url
    }

    private static func readPhoto(at url: URL) throws -> Data {
        let limit = 4 * 1024 * 1024
        guard let file = try? FileHandle(forReadingFrom: url) else { throw Failure.invalidPhoto }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: limit + 1), data.count <= limit,
            let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
            let type = CGImageSourceGetType(source) as String?,
            type == UTType.jpeg.identifier || type == UTType.png.identifier,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, (1 ... 2048).contains(width),
            let height = properties[kCGImagePropertyPixelHeight] as? Int, (1 ... 2048).contains(height),
            CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw Failure.invalidPhoto }
        return data
    }

    private enum Failure: String, LocalizedError, CustomStringConvertible {
        case invalidRequest = "Invalid contact photo request."
        case permission = "Contact photo access is unavailable or disabled."
        case targetNotConfigured = "Set an exact photo target in iMCP Contacts settings."
        case noUniqueMatch = "The authorized phone did not match exactly one existing card."
        case stale = "The contact lookup expired or the Contacts store changed. Run the lookup again."
        case busy = "Another contact photo request is in progress."
        case unavailable = "Contacts could not read the requested card."
        case cancelled = "Contact photo replacement was cancelled on the Mac."
        case invalidPhoto = "Choose a complete JPEG or PNG no larger than 4 MiB or 2048 pixels per side."
        case readOnly = "The Contacts account does not allow this card to be modified."
        case saveRejected = "Contacts did not confirm the attempted save. Check the card before retrying."

        var errorDescription: String? { rawValue }
        var description: String { rawValue }
    }
}
