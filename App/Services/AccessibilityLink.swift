import Darwin
import Foundation
import Security

/// The socket is only a rendezvous. Both peers authenticate kernel-supplied audit tokens
/// before exchanging Find My or Siri data.
enum AccessibilityLink {
    static let helperName = "iMCP Accessibility Helper.app"
    private static let maximumMessageLength = 64 * 1024
    static let siriIdleTimeout: Duration = .seconds(180)
    static let maximumSiriPromptBytes = 2 * 1024
    static let maximumSiriReplyBytes = 8 * 1024

    enum Error: LocalizedError {
        case unavailable, authentication, permission, window, row

        var errorDescription: String? {
            switch self {
            case .unavailable: "The bundled Accessibility helper did not respond."
            case .authentication: "iMCP could not authenticate the bundled Accessibility helper connection."
            case .permission: "Grant Accessibility to iMCP’s bundled helper in System Settings."
            case .window: "Open one Find My window to People in an unlocked desktop session."
            case .row: "iMCP could not verify the approved Find My row."
            }
        }
    }

    enum Request: Codable {
        case findMy(person: String)
        case siri(prompt: String)
    }

    enum SiriReply: Codable, Sendable {
        case response(String)
        case failed(SiriFailure)
    }

    enum SiriFailure: String, Codable, LocalizedError {
        case window, changed, notSubmitted, unverified, tooLong, replyTooLong, permission

        var errorDescription: String? {
            switch self {
            case .window: "Open a single Siri chat window in an unlocked macOS session."
            case .changed: "The Siri conversation or draft changed. No follow-up was sent."
            case .notSubmitted: "iMCP could not prepare or focus the Siri composer. No prompt was submitted."
            case .unverified:
                "iMCP could not verify Siri’s reply. Check Siri for the result or a confirmation before sending another prompt."
            case .tooLong: "The Siri prompt exceeds the service text limit."
            case .replyTooLong: "Siri answered, but its reply exceeds the text limit. Read the result in Siri."
            case .permission: AccessibilityLink.Error.permission.errorDescription
            }
        }
    }

    enum Reply: Codable, Sendable {
        case result([String: String])
        case permission, window, row
    }

    enum Consent: Codable {
        case check
    }

    struct Permission: Codable {
        let granted: Bool
    }

    static func socketPath(hostIdentifier: String) -> String {
        let directory = (LocalSocket.containerPath(appBundleIdentifier: hostIdentifier) as NSString)
            .deletingLastPathComponent
        return directory + "/ax.sock"
    }

    static func requirement(identifier: String) throws -> String {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard identifier.range(of: #"\A[A-Za-z0-9.-]+\z"#, options: .regularExpression) != nil,
            SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess,
            let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
            team.range(of: #"\A[A-Z0-9]{10}\z"#, options: .regularExpression) != nil
        else { throw Error.authentication }
        return CodeRequirement.signed(identifier: identifier, team: team)
    }

    static func send(_ message: some Encodable, to descriptor: Int32) throws {
        var bytes = try JSONEncoder().encode(message)
        guard bytes.count <= maximumMessageLength else { throw Error.unavailable }
        bytes.append(UInt8(ascii: "\n"))
        var interval = timeval(tv_sec: 2, tv_usec: 0)
        guard setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &interval, socklen_t(MemoryLayout<timeval>.size)) == 0
        else { throw Error.unavailable }

        try bytes.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { throw Error.unavailable }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, start.advanced(by: offset), buffer.count - offset)
                guard count > 0 else { throw Error.unavailable }
                offset += count
            }
        }
    }

    static func receive<Message: Decodable>(
        _ type: Message.Type,
        from descriptor: Int32,
        timeout: Duration
    ) throws -> Message {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var bytes = Data()
        while clock.now < deadline {
            var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let available = poll(&ready, 1, 50)
            if available == 0 || (available < 0 && errno == EINTR) { continue }
            guard available > 0, ready.revents & Int16(POLLIN) != 0 else { throw Error.unavailable }
            var byte: UInt8 = 0
            let count = recv(descriptor, &byte, 1, MSG_DONTWAIT)
            if count < 0, errno == EINTR || errno == EAGAIN { continue }
            guard count == 1 else { throw Error.unavailable }
            if byte == UInt8(ascii: "\n") { return try JSONDecoder().decode(type, from: bytes) }
            guard bytes.count < maximumMessageLength else { throw Error.unavailable }
            bytes.append(byte)
        }
        throw Error.unavailable
    }
}
