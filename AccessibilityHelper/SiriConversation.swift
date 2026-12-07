import AppKit
import ApplicationServices

func serveSiriConversation(firstPrompt: String, descriptor: Int32) throws {
    let conversation = SiriConversation()
    var prompt = firstPrompt
    while true {
        let reply: AccessibilityLink.SiriReply
        do {
            reply = .response(try conversation.send(prompt))
        } catch let failure as AccessibilityLink.SiriFailure {
            try AccessibilityLink.send(AccessibilityLink.SiriReply.failed(failure), to: descriptor)
            return
        }
        try AccessibilityLink.send(reply, to: descriptor)
        guard
            let request = try? AccessibilityLink.receive(
                AccessibilityLink.Request.self,
                from: descriptor,
                timeout: AccessibilityLink.siriIdleTimeout
            ),
            case .siri(let next) = request
        else { return }
        prompt = next
    }
}

private final class SiriConversation {
    private static let bundleIdentifier = "com.apple.campo"

    private struct Turn: Equatable {
        let prompt: String
        let reply: String
        let response: AXUIElement

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.prompt == rhs.prompt && lhs.reply == rhs.reply && CFEqual(lhs.response, rhs.response)
        }
    }

    private var target: AXUIElement?
    private var processID: pid_t?
    private var conversationWindow: AXUIElement?
    private var conversationRow: AXUIElement?
    private var lastTurn: Turn?

    func send(_ prompt: String) throws -> String {
        guard AXIsProcessTrusted() else { throw AccessibilityLink.SiriFailure.permission }
        guard prompt.utf8.count <= AccessibilityLink.maximumSiriPromptBytes else {
            throw AccessibilityLink.SiriFailure.tooLong
        }

        if let lastTurn {
            guard let window = window(), isCurrentConversation(window), latestTurn(in: window) == lastTurn,
                let field = find(window, "promptViewTextField"),
                attribute(field, "AXValue") as? String == ""
            else { throw AccessibilityLink.SiriFailure.changed }
        } else {
            try startConversation()
        }

        guard let window = window(), let field = find(window, "promptViewTextField"),
            let processID, attribute(field, "AXValue") as? String == ""
        else { throw AccessibilityLink.SiriFailure.changed }

        // Focus and submit only in the verified Siri window. A native sheet or a
        // changed focus must leave control with the person at the Mac.
        guard AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
            let target, let focused = focusedElement(in: target),
            CFEqual(focused, field),
            AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, prompt as CFString) == .success,
            attribute(field, "AXValue") as? String == prompt,
            let currentWindow = self.window(), CFEqual(window, currentWindow),
            lastTurn == nil ? find(currentWindow, "transcriptScrollView") == nil : isCurrentConversation(currentWindow)
        else { throw AccessibilityLink.SiriFailure.notSubmitted }

        if let send = find(currentWindow, "sendButton") ?? find(currentWindow, "promptViewSendButton") {
            guard AXUIElementPerformAction(send, kAXPressAction as CFString) == .success else {
                throw AccessibilityLink.SiriFailure.unverified
            }
        } else {
            guard let focused = focusedElement(in: target), CFEqual(focused, field),
                let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
                let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false)
            else { throw AccessibilityLink.SiriFailure.notSubmitted }
            down.postToPid(processID)
            up.postToPid(processID)
        }

        var candidate: Turn?
        var candidateRow: AXUIElement?
        var candidateSince = ContinuousClock.now
        var leftConversation = false
        let completed = wait(seconds: 24) {
            guard !leftConversation, let window = self.window(), let original = conversationWindow,
                CFEqual(window, original)
            else { return nil as Turn? }

            guard let row = selectedRow(in: window) else {
                candidate = nil
                return nil
            }
            if let conversationRow, !CFEqual(row, conversationRow) {
                leftConversation = true
                return nil
            }
            guard let field = find(window, "promptViewTextField"),
                attribute(field, "AXValue") as? String == "",
                let turn = latestTurn(in: window), turn.prompt == prompt, !turn.reply.isEmpty,
                lastTurn.map({ !CFEqual(turn.response, $0.response) }) ?? true,
                let currentRow = selectedRow(in: window), CFEqual(row, currentRow)
            else {
                candidate = nil
                return nil
            }
            // A blank chat can retain the old sidebar selection until Siri sends
            // the prompt. Bind the first turn only after its transcript and row
            // are both stable. Follow-ups must keep the row bound by that turn.
            if candidate != turn || candidateRow.map({ !CFEqual($0, row) }) != false {
                candidate = turn
                candidateRow = row
                candidateSince = .now
            }
            guard candidateSince.duration(to: .now) >= .seconds(2) else { return nil }
            conversationRow = row
            return turn
        }
        guard let completed, AXIsProcessTrusted() else { throw AccessibilityLink.SiriFailure.unverified }
        guard completed.reply.utf8.count <= AccessibilityLink.maximumSiriReplyBytes else {
            throw AccessibilityLink.SiriFailure.replyTooLong
        }
        lastTurn = completed
        return completed.reply
    }

    private func startConversation() throws {
        let workspace = NSWorkspace.shared
        let bundle = Self.bundleIdentifier
        // Opening the app also sends Reopen when Siri is running with no window.
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
            if let url = workspace.urlForApplication(withBundleIdentifier: bundle) { _ = workspace.open(url) }
        }
        guard
            let app = wait(
                seconds: 4,
                {
                    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                    return apps.count == 1 ? apps.first : nil
                }
            )
        else { throw AccessibilityLink.SiriFailure.window }

        processID = app.processIdentifier
        let target = AXUIElementCreateApplication(app.processIdentifier)
        self.target = target
        AXUIElementSetMessagingTimeout(target, 1)
        if (attribute(target, "AXWindows") as? [AXUIElement])?.isEmpty == true,
            let url = app.bundleURL
        {
            _ = workspace.open(url)
        }
        guard
            let window = wait(
                seconds: 6,
                {
                    guard let current = self.window(), find(current, "promptViewTextField") != nil else {
                        return nil as AXUIElement?
                    }
                    return current
                }
            )
        else { throw AccessibilityLink.SiriFailure.window }
        guard let field = find(window, "promptViewTextField"), attribute(field, "AXValue") as? String == ""
        else { throw AccessibilityLink.SiriFailure.changed }

        if find(window, "transcriptScrollView") != nil {
            guard let new = find(window, "newChatButton"),
                AXUIElementPerformAction(new, kAXPressAction as CFString) == .success,
                wait(
                    seconds: 4,
                    {
                        guard let current = self.window(), CFEqual(window, current),
                            find(current, "transcriptScrollView") == nil,
                            let field = find(current, "promptViewTextField"),
                            attribute(field, "AXValue") as? String == ""
                        else { return nil as Bool? }
                        return true
                    }
                ) == true
            else { throw AccessibilityLink.SiriFailure.window }
        }
        conversationWindow = window
    }

    private func window() -> AXUIElement? {
        guard let target, let processID,
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)
                .map(\.processIdentifier) == [processID],
            let windows = attribute(target, "AXWindows") as? [AXUIElement], windows.count == 1,
            let window = windows.first,
            !(attribute(window, "AXChildren") as? [AXUIElement] ?? []).contains(where: {
                attribute($0, "AXRole") as? String == "AXSheet"
            })
        else { return nil }
        return window
    }

    private func focusedElement(in target: AXUIElement) -> AXUIElement? {
        guard let value = attribute(target, "AXFocusedUIElement"), CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private func selectedRow(in window: AXUIElement) -> AXUIElement? {
        guard let outline = find(window, "chatListView"),
            let rows = attribute(outline, "AXSelectedRows") as? [AXUIElement], rows.count == 1
        else { return nil }
        return rows.first
    }

    private func isCurrentConversation(_ window: AXUIElement) -> Bool {
        guard let original = conversationWindow, CFEqual(window, original),
            let row = selectedRow(in: window), let conversationRow
        else { return false }
        return CFEqual(row, conversationRow)
    }

    private func latestTurn(in window: AXUIElement) -> Turn? {
        guard let transcript = find(window, "transcriptScrollView") else { return nil }
        let entries = descendants(transcript).filter {
            attribute($0, "AXRole") as? String == "AXTextArea"
                && (find($0, "userPrompt") != nil || find($0, "modelResponse") != nil)
        }
        guard entries.count >= 2, let response = entries.last,
            let model = find(response, "modelResponse"),
            descendants(model).contains(where: { identifier($0).hasPrefix("modelResponse-richText") })
        else { return nil }
        let request = entries[entries.count - 2]
        guard find(request, "userPrompt") != nil,
            let prompt = (attribute(request, "AXValue") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            let reply = (attribute(response, "AXValue") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        return Turn(prompt: prompt, reply: reply, response: response)
    }
}
