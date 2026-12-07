import Foundation

enum FindMyPeopleRows {
    private static let coarseLabels: Set<String> = ["Home", "Work", "School", "Nearby"]

    private static let usRegions: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID",
        "IL", "IN", "IA", "KS", "KY", "LA", "ME", "MD", "MA", "MI", "MN", "MS", "MO",
        "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA",
        "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY", "PR",
    ]
    private static let streetWords: Set<String> = [
        "alley", "ave", "avenue", "boulevard", "blvd", "court", "ct", "drive", "dr",
        "highway", "hwy", "lane", "ln", "parkway", "pkwy", "rd", "road", "st", "street", "way",
    ]

    static func normalizedName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    /// Find My exposes the People button as a description beginning with the display name.
    /// Preserve the full name, including any comma, before splitting the remaining fields.
    static func accessibilityFields(in description: String, person: String) -> [String]? {
        let text = description.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = person.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
            let prefix = text.range(of: name, options: [.anchored, .caseInsensitive])
        else { return nil }
        let remainder = text[prefix.upperBound...].drop(while: { $0.isWhitespace && !$0.isNewline })
        func isSeparator(_ character: Character) -> Bool {
            ",•·".contains(character) || character.isNewline
        }
        guard let separator = remainder.first, isSeparator(separator) else {
            // A name-only row still counts when checking uniqueness.
            return remainder.isEmpty ? [] : nil
        }
        return remainder.split(whereSeparator: isSeparator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func accessibilityResult(fields: [String]) -> [String: String]? {
        let lower = fields.map { $0.lowercased() }
        if lower.contains("paused") { return ["status": "paused"] }
        if lower.contains("no location found") || lower.contains("location not available") {
            return ["status": "unavailable"]
        }
        let ages = fields.filter(isFreshness)
        guard ages.count == 1, let age = ages.first else { return nil }
        // The compact People row may put distance before the location.
        // Skip a standalone distance only, never an address-like prefix.
        let location = fields.drop(while: isDistance)
        let place: String
        if let label = location.first, coarseLabels.contains(label) {
            place = label
        } else if location.count >= 3,
            let first = location.first, let second = location.dropFirst().first,
            !isFreshness(first), !isFreshness(second)
        {
            place = "\(first), \(second)"
        } else {
            place = ""
        }
        return result(place: place, age: age)
    }

    static func accessibilityResult(descriptions: [String], person: String) -> [String: String]? {
        let matches = descriptions.compactMap { accessibilityFields(in: $0, person: person) }
        guard matches.count == 1, let fields = matches.first else { return nil }
        return accessibilityResult(fields: fields)
    }

    static func isValidAccessibilityResult(_ value: [String: String]) -> Bool {
        switch value["status"] {
        case "paused", "unavailable":
            return value.count == 1
        case "reported", "place_withheld":
            guard let age = value["lastSeen"], isFreshness(age) else { return false }
            return result(place: value["place"] ?? "", age: age) == value
        default:
            return false
        }
    }

    private static func result(place: String, age: String) -> [String: String]? {
        // Find My can keep the previous place on the row while sharing is paused.
        if age == "Paused" {
            return ["status": "paused"]
        }
        guard isFreshness(age) else { return nil }

        if coarseLabels.contains(place) || isCityAndRegion(place) {
            return ["status": "reported", "place": place, "lastSeen": age]
        }
        return ["status": "place_withheld", "lastSeen": age]
    }

    private static func isFreshness(_ age: String) -> Bool {
        let pattern =
            #"\A[0-9]{1,4} (?:sec\.?|secs\.?|seconds?|min\.?|mins\.?|minutes?|hr\.?|hrs\.?|hours?|days?|weeks?) ago\z"#
        return ["Now", "Live"].contains(age) || age.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isDistance(_ value: String) -> Bool {
        value.range(
            of: #"\A[0-9]+(?:\.[0-9]+)?\s+(?:mi|km|m|ft|yd)\.?\z"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func isCityAndRegion(_ place: String) -> Bool {
        let parts = place.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, usRegions.contains(parts[1]),
            parts[0].range(of: #"\A\p{L}[\p{L}\p{M} .’'-]{0,59}\z"#, options: .regularExpression) != nil
        else { return false }
        let words = parts[0].lowercased().split { !$0.isLetter }
        return words.allSatisfy { !streetWords.contains(String($0)) }
    }
}
