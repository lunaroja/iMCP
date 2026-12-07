import Foundation

final class SiriService: Service {
    static let shared = SiriService()
    static let enabledKey = "siriEnabled"
    static let toolName = "siri_conversation"

    var writesEnabledByDefault: Bool { false }

    var tools: [Tool] {
        Tool(
            name: Self.toolName,
            description:
                "Send a message to Siri on this Mac and return its reply. Omit conversation_id to start a fresh conversation, then pass the returned ID for follow-ups on the same MCP connection. Siri can take actions and may ask for confirmation in its app. If the result is uncertain, check Siri before trying again.",
            inputSchema: .object(
                properties: [
                    "prompt": .string(description: "Message to Siri, up to 2 KiB of UTF-8 text."),
                    "conversation_id": .string(description: "ID from the previous turn. Omit for a new conversation."),
                ],
                required: ["prompt"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Talk to Siri",
                readOnlyHint: false,
                destructiveHint: true,
                idempotentHint: false,
                openWorldHint: true
            )
        ) { arguments in
            guard arguments.keys.allSatisfy({ $0 == "prompt" || $0 == "conversation_id" }),
                let prompt = arguments["prompt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                !prompt.isEmpty, prompt.utf8.count <= AccessibilityLink.maximumSiriPromptBytes
            else { throw ConversationError.invalidPrompt }

            let id: UUID?
            if let value = arguments["conversation_id"] {
                guard let raw = value.stringValue, let parsed = UUID(uuidString: raw) else {
                    throw ConversationError.expired
                }
                id = parsed
            } else {
                id = nil
            }
            guard let owner = ToolCallContext.connectionID else { throw ConversationError.expired }
            return try await Self.shared.send(prompt, id: id, owner: owner)
        }
    }

    private struct Session {
        let id: UUID
        let owner: UUID
        let helper: AccessibilityHelperClient
    }

    private struct Answer: Encodable {
        let conversation_id: UUID
        let reply: String
    }

    @MainActor private var session: Session?
    @MainActor private var sendingFor: UUID?
    @MainActor private var invalidated = false
    @MainActor private var expiry: Task<Void, Never>?

    @MainActor
    func connectionClosed(_ owner: UUID) {
        if sendingFor == owner {
            invalidated = true
        } else if session?.owner == owner {
            close()
        }
    }

    @MainActor
    func refreshAvailability() {
        guard !isAvailable else { return }
        if sendingFor != nil {
            invalidated = true
        } else {
            close()
        }
    }

    @MainActor
    private var isAvailable: Bool {
        let defaults = UserDefaults.standard
        let disabled = defaults.data(forKey: "disabledTools") ?? Data()
        let disabledTools = (try? JSONDecoder().decode(Set<String>.self, from: disabled)) ?? []
        return defaults.bool(forKey: Self.enabledKey)
            && (defaults.object(forKey: "isEnabled") as? Bool ?? true)
            && areWritesEnabled(defaults: defaults)
            && !disabledTools.contains(Self.toolName)
    }

    @MainActor
    private func close() {
        expiry?.cancel()
        expiry = nil
        session?.helper.close()
        session = nil
    }

    @MainActor
    private func send(_ prompt: String, id: UUID?, owner: UUID) async throws -> Answer {
        guard isAvailable else { throw ConversationError.disabled }
        guard sendingFor == nil else { throw ConversationError.busy }
        if let id {
            guard session?.id == id, session?.owner == owner else { throw ConversationError.expired }
        } else {
            guard session == nil || session?.owner == owner else { throw ConversationError.busy }
            close()
        }

        sendingFor = owner
        invalidated = false
        expiry?.cancel()
        defer { sendingFor = nil }

        do {
            let active: Session
            if let session {
                active = session
            } else {
                let helper = try await AccessibilityHelperClient.open()
                active = Session(id: UUID(), owner: owner, helper: helper)
                session = active
            }
            try checkAvailable()
            let reply = try await active.helper.sendToSiri(prompt)
            try checkAvailable()
            // The helper enforces its own deadline. Release it a little earlier so
            // the app never offers a conversation whose helper has already exited.
            expiry = Task { [weak self] in
                do {
                    try await Task.sleep(for: AccessibilityLink.siriIdleTimeout - .seconds(5))
                    self?.close()
                } catch {}
            }
            return Answer(conversation_id: active.id, reply: reply)
        } catch {
            close()
            if error is AccessibilityLink.Error { throw ConversationError.unavailable }
            throw error
        }
    }

    @MainActor
    private func checkAvailable() throws {
        try Task.checkCancellation()
        guard !invalidated, isAvailable else { throw ConversationError.disabled }
    }

    private enum ConversationError: LocalizedError {
        case invalidPrompt, expired, busy, disabled, unavailable

        var errorDescription: String? {
            switch self {
            case .invalidPrompt: "Provide a nonempty Siri message of at most 2 KiB."
            case .expired: "This Siri conversation is no longer available to this connection."
            case .busy: "Another Siri turn or conversation is active. Wait for it to finish or expire."
            case .disabled: "Siri is disabled for this client or tool call."
            case .unavailable:
                "The Accessibility helper did not complete the Siri turn. Check Siri before trying again."
            }
        }
    }
}
