import Foundation

extension Bundle {
    var name: String? {
        infoDictionary?["CFBundleName"] as? String
    }

    var shortVersionString: String? {
        infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// Includes the build so MCP clients can distinguish builds with different tool catalogs.
    var serverVersion: String {
        guard let version = shortVersionString else { return "unknown" }
        guard let build = infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty else { return version }
        return "\(version)+\(build)"
    }

    var copyright: String? {
        infoDictionary?["NSHumanReadableCopyright"] as? String
    }
}
