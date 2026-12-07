import AppKit
import ApplicationServices
import Darwin

// Diagnostics are local. The one lookup request comes from the authenticated
// iMCP host. No argument can select a target app or specify a Siri prompt.

func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success ? value : nil
}
func descendants(_ node: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    guard depth < 16 else { return [] }
    let children = attribute(node, "AXChildren") as? [AXUIElement] ?? []
    return [node] + children.flatMap { descendants($0, depth: depth + 1) }
}
func identifier(_ node: AXUIElement) -> String { attribute(node, "AXIdentifier") as? String ?? "" }
func find(_ node: AXUIElement, _ id: String) -> AXUIElement? {
    if identifier(node) == id { return node }
    // The sidebar contains unrelated conversations.
    if identifier(node) == "chatListView" { return nil }
    for child in attribute(node, "AXChildren") as? [AXUIElement] ?? [] {
        if let result = find(child, id) { return result }
    }
    return nil
}
func wait<T>(seconds: Double, _ result: () -> T?) -> T? {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    repeat {
        if let value = result() { return value }
        Thread.sleep(forTimeInterval: 0.25)
    } while ProcessInfo.processInfo.systemUptime < deadline
    return nil
}
func fail(_ message: String) -> Never {
    print(message)
    exit(1)
}
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty {
    // Check in with Launch Services before waiting for the host’s request.
    // openApplication must be able to return this process's PID first.
    let application = NSApplication.shared
    DispatchQueue.main.async {
        do {
            if try !serveFindMyLookupIfRequested() { requestAccessibility() }
            exit(0)
        } catch {
            exit(1)
        }
    }
    application.run()
    exit(0)
}
if arguments == ["--request-accessibility"] {
    requestAccessibility()
    exit(0)
}

func requestAccessibility() {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    print(
        AXIsProcessTrustedWithOptions(options)
            ? "Accessibility is enabled." : "Enable Accessibility in System Settings, then retry."
    )
}
guard arguments == ["--siri-test"] || arguments == ["--find-my-probe"] else {
    fail("Use --request-accessibility, --siri-test, or --find-my-probe.")
}
guard AXIsProcessTrusted() else {
    fail("Enable Accessibility for iMCP Accessibility Helper, then run the test again.")
}
if arguments == ["--find-my-probe"] {
    do { try probeFindMy() } catch { fail(error.localizedDescription) }
    exit(0)
}
let siriApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.campo")
guard siriApps.count == 1, let app = siriApps.first else {
    fail("Open the Siri app in an unlocked macOS session before running the test.")
}
let target = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(target, 1)
func window() -> AXUIElement? {
    guard let windows = attribute(target, "AXWindows") as? [AXUIElement], windows.count == 1 else { return nil }
    return windows.first
}
func control(_ id: String) -> AXUIElement? { window().flatMap { find($0, id) } }
func replies() -> [String] {
    guard let transcript = control("transcriptScrollView") else { return [] }
    return descendants(transcript).compactMap {
        guard identifier($0).hasPrefix("modelResponse-richText"),
            attribute($0, "AXRole") as? String == "AXStaticText"
        else { return nil }
        return (attribute($0, "AXValue") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { $0.count > 1 }
}
guard let new = control("newChatButton"),
    AXUIElementPerformAction(new, kAXPressAction as CFString) == .success,
    wait(
        seconds: 5,
        { () -> Bool? in
            guard control("promptViewTextField") != nil, control("transcriptScrollView") == nil else { return nil }
            return true
        }
    ) == true
else { fail("Could not establish a fresh Siri conversation") }
func send(_ prompt: String, expected: String, prior: [String]) -> [String] {
    guard let field = control("promptViewTextField"),
        AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, prompt as CFString) == .success,
        attribute(field, "AXValue") as? String == prompt
    else { fail("AX could not set and verify the prompt") }
    if let send = control("sendButton") ?? control("promptViewSendButton") {
        guard AXUIElementPerformAction(send, kAXPressAction as CFString) == .success else {
            fail("AX submit button could not be pressed")
        }
    } else {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false)
        else { fail("Could not make PID-targeted Return events") }
        _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
    }
    guard
        wait(
            seconds: 4,
            { () -> Bool? in
                guard let field = control("promptViewTextField"), attribute(field, "AXValue") as? String != prompt
                else { return nil }
                return true
            }
        ) == true
    else { fail("Prompt submission was not observed") }
    var previous: [String] = []
    var stable = 0
    guard
        let answer = wait(
            seconds: 20,
            {
                let current = replies()
                guard current != prior, current.last?.localizedCaseInsensitiveContains(expected) == true else {
                    return nil as [String]?
                }
                stable = current == previous ? stable + 1 : 0
                previous = current
                return stable >= 5 ? current : nil
            }
        )
    else { fail("Expected distinct reply did not stabilize") }
    print("Matched synthetic reply")
    return answer
}
let first = send(
    "For this conversation, remember the test word cedar. Reply with the word cedar only.",
    expected: "cedar",
    prior: []
)
_ = send(
    "What was the test word I asked you to remember? Reply with that word followed by the digit 7.",
    expected: "cedar7",
    prior: first
)
print("Native two-turn test passed")
