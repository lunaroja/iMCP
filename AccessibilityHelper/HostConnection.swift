import AppKit

// Launch Services starts this helper as a separate app so its Accessibility grant applies.
// Only its enclosing, same-team signed iMCP app can send a request.
func serveAccessibilityRequestIfPresent() throws -> Bool {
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
    switch request {
    case .findMy(let person): try serveFindMyLookup(person: person, descriptor: descriptor)
    case .siri(let prompt): try serveSiriConversation(firstPrompt: prompt, descriptor: descriptor)
    }
    return true
}
