import AppKit
import ApplicationServices

// This diagnostic confirms the People tab and checks the shape of its controls.
// It does not navigate or return identifiers, row text, or locations.
private func findMyPeopleElements() throws -> [AXUIElement] {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.findmy")
    guard apps.count == 1, let app = apps.first else {
        throw AccessibilityLink.Error.window
    }

    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, 1)
    guard let windows = attribute(target, kAXWindowsAttribute as String) as? [AXUIElement],
        windows.count == 1, let window = windows.first
    else {
        throw AccessibilityLink.Error.window
    }

    let nodes = descendants(window)
    guard
        let people = nodes.first(where: { node in
            attribute(node, kAXRoleAttribute as String) as? String == kAXRadioButtonRole as String
                && [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].contains { name in
                    attribute(node, name as String) as? String == "People"
                }
        }),
        (attribute(people, kAXSelectedAttribute as String) as? Bool
            ?? attribute(people, kAXValueAttribute as String) as? Bool) == true
    else {
        throw AccessibilityLink.Error.window
    }

    return nodes
}

func probeFindMy() throws {
    let nodes = try findMyPeopleElements()
    let labelledButtons = nodes.filter { node in
        attribute(node, kAXRoleAttribute as String) as? String == kAXButtonRole as String
            && nonemptyText(node, attribute: kAXDescriptionAttribute)
    }.count
    let valueButtons = nodes.filter { node in
        attribute(node, kAXRoleAttribute as String) as? String == kAXButtonRole as String
            && nonemptyText(node, attribute: kAXValueAttribute)
    }.count

    print("Find My People tab is accessible.")
    print("Window buttons with an Accessibility description: \(labelledButtons)")
    print("Window buttons with an Accessibility text value: \(valueButtons)")
    print("This diagnostic does not inspect a named row or return a location.")
}

private func nonemptyText(_ node: AXUIElement, attribute name: String) -> Bool {
    guard let value = attribute(node, name) as? String else { return false }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

// Launch Services starts this helper as a separate app so its Accessibility grant applies.
// Only its enclosing, same-team signed iMCP app can send a request.
func serveFindMyLookupIfRequested() throws -> Bool {
    let helper = Bundle.main.bundleURL
    let helpers = helper.deletingLastPathComponent()
    let contents = helpers.deletingLastPathComponent()
    guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
        let host = Bundle(url: contents.deletingLastPathComponent())?.bundleIdentifier
    else { throw AccessibilityLink.Error.authentication }

    let socketPath = AccessibilityLink.socketPath(hostIdentifier: host)
    guard LocalSocket.hasSocket(at: socketPath) else { return false }
    let descriptor = try LocalSocket.connect(to: socketPath)
    defer { close(descriptor) }
    let requirement = try AccessibilityLink.requirement(identifier: host)
    guard LocalSocket.peerSatisfies(requirement, descriptor: descriptor, usesDynamicCode: false) else {
        throw AccessibilityLink.Error.authentication
    }

    let request = try AccessibilityLink.receive(AccessibilityLink.Request.self, from: descriptor, timeout: .seconds(4))
    let person = request.person
    guard person.utf8.count <= 256, !FindMyPeopleRows.normalizedName(person).isEmpty else {
        try AccessibilityLink.send(AccessibilityLink.Reply.row, to: descriptor)
        return true
    }
    guard AXIsProcessTrusted() else {
        try AccessibilityLink.send(AccessibilityLink.Reply.permission, to: descriptor)
        return true
    }

    let nodes: [AXUIElement]
    do {
        nodes = try findMyPeopleElements()
    } catch {
        try AccessibilityLink.send(AccessibilityLink.Reply.window, to: descriptor)
        return true
    }
    let descriptions = nodes.compactMap { node -> String? in
        guard attribute(node, kAXRoleAttribute) as? String == kAXButtonRole else { return nil }
        return attribute(node, kAXDescriptionAttribute) as? String
    }
    guard let result = FindMyPeopleRows.accessibilityResult(descriptions: descriptions, person: person) else {
        try AccessibilityLink.send(AccessibilityLink.Reply.row, to: descriptor)
        return true
    }

    try AccessibilityLink.send(AccessibilityLink.Reply.result(result), to: descriptor)
    _ = try AccessibilityLink.receive(AccessibilityLink.Consent.self, from: descriptor, timeout: .seconds(40))
    try AccessibilityLink.send(AccessibilityLink.Permission(granted: AXIsProcessTrusted()), to: descriptor)
    return true
}
