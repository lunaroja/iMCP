import AppKit
import Darwin

@MainActor
final class AccessibilityHelperClient {
    private static var opening = false

    private let descriptor: Int32
    private let helper: NSRunningApplication

    private init(descriptor: Int32, helper: NSRunningApplication) {
        self.descriptor = descriptor
        self.helper = helper
    }

    func close() {
        Darwin.close(descriptor)
        if !helper.isTerminated { helper.terminate() }
    }

    static func open() async throws -> AccessibilityHelperClient {
        guard !opening else { throw AccessibilityLink.Error.unavailable }
        opening = true
        defer { opening = false }

        let bundleURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent(AccessibilityLink.helperName, isDirectory: true)
        guard let helperID = Bundle(url: bundleURL)?.bundleIdentifier,
            let hostID = Bundle.main.bundleIdentifier
        else { throw AccessibilityLink.Error.unavailable }
        let requirement = try AccessibilityLink.requirement(identifier: helperID)

        let path = AccessibilityLink.socketPath(hostIdentifier: hostID)
        let hostRequirement = try AccessibilityLink.requirement(identifier: hostID)
        let listener = try LocalSocket.listen(at: path, backlog: 4) { descriptor in
            LocalSocket.peerSatisfies(hostRequirement, descriptor: descriptor, usesDynamicCode: true)
        }
        let identity = LocalSocket.status(at: path)
        defer {
            Darwin.close(listener)
            if LocalSocket.status(at: path) == identity { _ = unlink(path) }
        }

        let flags = fcntl(listener, F_GETFL)
        guard flags >= 0, fcntl(listener, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw AccessibilityLink.Error.unavailable
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        let launched = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration)
        do {
            let pid = launched.processIdentifier
            let descriptor = try await Task.detached {
                try Self.acceptHelper(listener: listener, requirePID: pid, requirement: requirement)
            }.value
            return AccessibilityHelperClient(descriptor: descriptor, helper: launched)
        } catch {
            if !launched.isTerminated { launched.terminate() }
            throw error
        }
    }

    nonisolated private static func acceptHelper(listener: Int32, requirePID: pid_t, requirement: String) throws
        -> Int32
    {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            let count = poll(&ready, 1, 100)
            if count == 0 || (count < 0 && errno == EINTR) { continue }
            guard count > 0, ready.revents & Int16(POLLIN) != 0 else { break }
            let descriptor: Int32
            do {
                descriptor = try LocalSocket.accept(listener)
            } catch let error as LocalSocket.Error where error.code == EAGAIN || error.code == EINTR {
                continue
            }
            if let token = try? LocalSocket.peerAuditToken(of: descriptor),
                LocalSocket.processID(of: token) == requirePID
            {
                do {
                    try CodeRequirement.check(auditToken: token, against: requirement, usesDynamicCode: true)
                    return descriptor
                } catch {
                    Darwin.close(descriptor)
                    throw AccessibilityLink.Error.authentication
                }
            }
            Darwin.close(descriptor)
        }
        throw AccessibilityLink.Error.unavailable
    }

    func result(person: String) async throws -> [String: String] {
        let descriptor = self.descriptor
        let reply = try await Task.detached {
            try AccessibilityLink.send(AccessibilityLink.Request.findMy(person: person), to: descriptor)
            return try AccessibilityLink.receive(AccessibilityLink.Reply.self, from: descriptor, timeout: .seconds(8))
        }.value
        switch reply {
        case .window: throw AccessibilityLink.Error.window
        case .permission: throw AccessibilityLink.Error.permission
        case .row: throw AccessibilityLink.Error.row
        case .result(let result):
            guard FindMyPeopleRows.isValidAccessibilityResult(result) else { throw AccessibilityLink.Error.row }
            return result
        }
    }

    func sendToSiri(_ prompt: String) async throws -> String {
        let descriptor = self.descriptor
        let reply = try await Task.detached {
            try AccessibilityLink.send(AccessibilityLink.Request.siri(prompt: prompt), to: descriptor)
            return try AccessibilityLink.receive(
                AccessibilityLink.SiriReply.self,
                from: descriptor,
                timeout: .seconds(40)
            )
        }.value
        switch reply {
        case .response(let text): return text
        case .failed(let failure): throw failure
        }
    }

    func verifyPermissionAfterConfirmation() async throws {
        let descriptor = self.descriptor
        let granted = try await Task.detached {
            try AccessibilityLink.send(AccessibilityLink.Consent.check, to: descriptor)
            return try AccessibilityLink.receive(
                AccessibilityLink.Permission.self,
                from: descriptor,
                timeout: .seconds(2)
            )
            .granted
        }.value
        guard granted else { throw AccessibilityLink.Error.permission }
    }
}
