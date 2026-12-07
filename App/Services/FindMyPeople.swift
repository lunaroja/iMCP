import AppKit

final class FindMyPeopleService: Service {
    static let shared = FindMyPeopleService()
    static let toolName = "find_my_person"
    static let enabledKey = "findMyPeopleEnabled"
    static let personKey = "findMyPeopleApprovedName"

    @MainActor private static var lookupInProgress = false

    var tools: [Tool] {
        Tool(
            name: Self.toolName,
            description:
                "Read one locally approved person's shared Find My location. Open Find My on People with the row visible and confirm the preview on this Mac. Paused sharing and unavailable locations return distinct statuses without place or age.",
            inputSchema: .object(
                properties: ["person": .string(description: "Exact approved name as shown in Find My.")],
                required: ["person"],
                additionalProperties: false
            ),
            annotations: .init(title: "Look Up a Find My Person", readOnlyHint: true, openWorldHint: false)
        ) { arguments in
            guard arguments.count == 1, let person = arguments["person"]?.stringValue else {
                throw LookupError.notApproved
            }
            return try await Self.lookup(person: person)
        }
    }

    @MainActor
    private static func lookup(person: String) async throws -> [String: String] {
        let settings = UserDefaults.standard
        let approved = settings.string(forKey: personKey) ?? ""
        let normalized = FindMyPeopleRows.normalizedName(person)
        guard isEnabled(settings),
            person.utf8.count <= 256, !normalized.isEmpty,
            normalized == FindMyPeopleRows.normalizedName(approved)
        else { throw LookupError.notApproved }
        guard !lookupInProgress, NSApp.modalWindow == nil else { throw LookupError.busy }
        lookupInProgress = true
        defer { lookupInProgress = false }

        do {
            let client = try await AccessibilityHelperClient.open()
            defer { client.close() }
            let result = try await client.result(person: approved)
            try Task.checkCancellation()
            guard isEnabled(settings), settings.string(forKey: personKey) == approved else {
                throw LookupError.notApproved
            }
            guard confirm(person: approved, result: result) else { throw LookupError.cancelled }
            try Task.checkCancellation()
            try await client.verifyPermissionAfterConfirmation()
            try Task.checkCancellation()
            guard isEnabled(settings), settings.string(forKey: personKey) == approved else {
                throw LookupError.notApproved
            }
            return result
        } catch let error as AccessibilityLink.Error {
            throw error
        } catch let error as LookupError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AccessibilityLink.Error.unavailable
        }
    }

    private static func isEnabled(_ settings: UserDefaults) -> Bool {
        guard settings.bool(forKey: enabledKey),
            settings.object(forKey: "isEnabled") as? Bool ?? true
        else { return false }
        let disabled = settings.data(forKey: "disabledTools") ?? Data()
        let tools = (try? JSONDecoder().decode(Set<String>.self, from: disabled)) ?? []
        return !tools.contains(toolName)
    }

    @MainActor
    private static func confirm(person: String, result: [String: String]) -> Bool {
        guard NSApp.modalWindow == nil else { return false }
        let alert = NSAlert()
        alert.messageText = "Share this Find My lookup with the requesting client?"
        let summary: String
        switch result["status"] {
        case "paused":
            summary = "Location sharing is paused."
        case "unavailable":
            summary = "Location is unavailable."
        default:
            summary = [result["place"], result["lastSeen"]].compactMap { $0 }.joined(separator: " · ")
        }
        alert.informativeText =
            "\(person)\n\(summary)\n\nVerify this People result before sharing. The client may keep the answer."
        let cancel = alert.addButton(withTitle: "Cancel")
        let share = alert.addButton(withTitle: "Share Result")
        cancel.keyEquivalent = "\u{1b}"
        share.keyEquivalent = ""

        NSApp.activate()
        let deadline = Date.now.addingTimeInterval(30)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak alert] _ in
            MainActor.assumeIsolated {
                if Date.now >= deadline, let alert, NSApp.modalWindow === alert.window {
                    NSApp.abortModal()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        return alert.runModal() == .alertSecondButtonReturn && Date.now < deadline
    }

    private enum LookupError: String, LocalizedError {
        case notApproved, busy, cancelled

        var errorDescription: String? {
            switch self {
            case .notApproved: "Find My is disabled or the requested person is not approved."
            case .busy: "Another lookup or confirmation is already open."
            case .cancelled: "Find My lookup was not confirmed."
            }
        }
    }
}
