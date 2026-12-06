import AppKit
import ApplicationServices

// This diagnostic confirms the People tab and checks the shape of its controls.
// It does not navigate or return identifiers, row text, or locations.
func probeFindMy() {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.findmy")
    guard apps.count == 1, let app = apps.first else {
        fail("Open Find My to People before running the Accessibility probe.")
    }

    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, 1)
    guard let windows = attribute(target, kAXWindowsAttribute as String) as? [AXUIElement],
        windows.count == 1, let window = windows.first
    else {
        fail("Find My must have exactly one accessible window.")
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
        fail("Select the People tab in Find My before running the Accessibility probe.")
    }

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
    print("No Find My row or location was verified. OCR is still required.")
}

private func nonemptyText(_ node: AXUIElement, attribute name: String) -> Bool {
    guard let value = attribute(node, name) as? String else { return false }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}
