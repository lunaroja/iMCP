import Contacts
import CryptoKit
import Foundation
import JSONSchema
import OrderedCollections

/// Field names, input schemas, and Contacts keys share one registry so a newly
/// advertised field is also available for targeted fetch and readback.
struct ContactField {
    let key: String
    let input: JSONSchema
    let read: (CNMutableContact) -> Value
    let apply: (CNMutableContact, Value) throws -> Void

    static let fields: OrderedDictionary<String, ContactField> = [
        "contactType": ContactField(
            key: CNContactTypeKey,
            input: .string(description: "person or organization"),
            read: { .string($0.contactType == .organization ? "organization" : "person") },
            apply: { contact, value in
                switch value.stringValue {
                case "person": contact.contactType = .person
                case "organization": contact.contactType = .organization
                default: throw Failure.invalidValue
                }
            }
        ),
        "namePrefix": string(CNContactNamePrefixKey, \.namePrefix),
        "givenName": string(CNContactGivenNameKey, \.givenName),
        "middleName": string(CNContactMiddleNameKey, \.middleName),
        "familyName": string(CNContactFamilyNameKey, \.familyName),
        "previousFamilyName": string(CNContactPreviousFamilyNameKey, \.previousFamilyName),
        "nameSuffix": string(CNContactNameSuffixKey, \.nameSuffix),
        "nickname": string(CNContactNicknameKey, \.nickname),
        "organizationName": string(CNContactOrganizationNameKey, \.organizationName),
        "departmentName": string(CNContactDepartmentNameKey, \.departmentName),
        "jobTitle": string(CNContactJobTitleKey, \.jobTitle),
        "phoneticGivenName": string(CNContactPhoneticGivenNameKey, \.phoneticGivenName),
        "phoneticMiddleName": string(CNContactPhoneticMiddleNameKey, \.phoneticMiddleName),
        "phoneticFamilyName": string(CNContactPhoneticFamilyNameKey, \.phoneticFamilyName),
        "phoneticOrganizationName": string(CNContactPhoneticOrganizationNameKey, \.phoneticOrganizationName),
        "birthday": birthday(CNContactBirthdayKey, \.birthday, alternate: false),
        "nonGregorianBirthday": birthday(CNContactNonGregorianBirthdayKey, \.nonGregorianBirthday, alternate: true),
        "contactRelations": labeled(
            CNContactRelationsKey,
            \.contactRelations,
            valueSchema: .string(description: "Related person's name"),
            decode: { CNContactRelation(name: try nonempty($0)) },
            encode: { .string($0.name) }
        ),
        "phoneNumbers": labeled(
            CNContactPhoneNumbersKey,
            \.phoneNumbers,
            valueSchema: .string(),
            decode: { CNPhoneNumber(stringValue: try nonempty($0)) },
            encode: { .string($0.stringValue) }
        ),
        "emailAddresses": labeled(
            CNContactEmailAddressesKey,
            \.emailAddresses,
            valueSchema: .string(),
            decode: { try nonempty($0) as NSString },
            encode: { .string($0 as String) }
        ),
        "urlAddresses": labeled(
            CNContactUrlAddressesKey,
            \.urlAddresses,
            valueSchema: .string(),
            decode: { try nonempty($0) as NSString },
            encode: { .string($0 as String) }
        ),
        "postalAddresses": labeled(
            CNContactPostalAddressesKey,
            \.postalAddresses,
            valueSchema: textObject(Array(postalParts.keys)),
            decode: { value in
                let parts = try textParts(value, keys: Set(postalParts.keys))
                let address = CNMutablePostalAddress()
                for (name, path) in postalParts { address[keyPath: path] = parts[name] ?? "" }
                return address as CNPostalAddress
            },
            encode: { address in
                let mutable = address.mutableCopy() as! CNMutablePostalAddress
                return .object(
                    Dictionary(uniqueKeysWithValues: postalParts.map { ($0, .string(mutable[keyPath: $1])) })
                )
            }
        ),
        "instantMessageAddresses": labeled(
            CNContactInstantMessageAddressesKey,
            \.instantMessageAddresses,
            valueSchema: textObject(["username", "service"], required: ["username", "service"]),
            decode: { value in
                let parts = try textParts(value, keys: ["username", "service"])
                guard let username = parts["username"], !username.isEmpty,
                    let service = parts["service"], !service.isEmpty
                else { throw Failure.invalidValue }
                return CNInstantMessageAddress(username: username, service: service)
            },
            encode: { .object(["username": .string($0.username), "service": .string($0.service)]) }
        ),
        "socialProfiles": labeled(
            CNContactSocialProfilesKey,
            \.socialProfiles,
            valueSchema: textObject(["url", "username", "userIdentifier", "service"]),
            decode: { value in
                let parts = try textParts(value, keys: ["url", "username", "userIdentifier", "service"])
                guard ["url", "username", "userIdentifier"].contains(where: { !(parts[$0] ?? "").isEmpty })
                else { throw Failure.invalidValue }
                return CNSocialProfile(
                    urlString: parts["url"] ?? "",
                    username: parts["username"] ?? "",
                    userIdentifier: parts["userIdentifier"] ?? "",
                    service: parts["service"] ?? ""
                )
            },
            encode: {
                .object([
                    "url": .string($0.urlString), "username": .string($0.username),
                    "userIdentifier": .string($0.userIdentifier), "service": .string($0.service),
                ])
            }
        ),
        "dates": labeled(
            CNContactDatesKey,
            \.dates,
            valueSchema: dateSchema(alternate: false),
            decode: { try date($0, alternate: false) as NSDateComponents },
            encode: { encodeDate($0 as DateComponents, alternate: false) }
        ),
    ]

    static var patchSchema: JSONSchema {
        .object(
            description: "Only the fields to change. Labeled fields use add, set, or remove operations.",
            properties: fields.mapValues(\.input),
            additionalProperties: false
        )
    }

    /// Resolve field names without echoing arbitrary caller-supplied text.
    static func selected(_ names: [String]) throws -> [String: ContactField] {
        guard !names.isEmpty, names.count == Set(names).count else { throw Failure.missingFields }
        return try Dictionary(
            uniqueKeysWithValues: names.map { name in
                guard let field = fields[name] else { throw Failure.unsupportedField }
                return (name, field)
            }
        )
    }

    static func applyPatch(_ patch: [String: Value], fields: [String: ContactField], to contact: CNMutableContact)
        throws
    {
        for (name, field) in fields {
            guard let value = patch[name] else { throw Failure.missingFields }
            do {
                try field.apply(contact, value)
            } catch let failure as Failure {
                throw FieldError(field: name, failure: failure)
            }
        }
    }

    private static func string(_ key: String, _ path: ReferenceWritableKeyPath<CNMutableContact, String>)
        -> ContactField
    {
        ContactField(
            key: key,
            input: .string(description: "Use an empty string to clear this field"),
            read: { .string($0[keyPath: path]) },
            apply: { contact, value in
                guard let text = value.stringValue else { throw Failure.invalidValue }
                contact[keyPath: path] = text
            }
        )
    }

    private static func birthday(
        _ key: String,
        _ path: ReferenceWritableKeyPath<CNMutableContact, DateComponents?>,
        alternate: Bool
    ) -> ContactField {
        ContactField(
            key: key,
            input: .anyOf([dateSchema(alternate: alternate), .null]),
            read: { encodeDate($0[keyPath: path], alternate: alternate) },
            apply: { contact, value in
                contact[keyPath: path] = try value.isNull ? nil : date(value, alternate: alternate)
            }
        )
    }

    private static func labeled<T: NSCopying & NSSecureCoding>(
        _ key: String,
        _ path: ReferenceWritableKeyPath<CNMutableContact, [CNLabeledValue<T>]>,
        valueSchema: JSONSchema,
        decode: @escaping (Value) throws -> T,
        encode: @escaping (T) -> Value
    ) -> ContactField {
        ContactField(
            key: key,
            input: .array(
                items: .object(
                    properties: [
                        "op": .string(description: "add, set, or remove"),
                        "id": .string(description: "Existing entry ID, required for set and remove"),
                        "label": .anyOf([.string(description: "Friendly label, such as spouse"), .null]),
                        "rawLabel": .anyOf([
                            .string(description: "Exact label from readback, or literal custom label"), .null,
                        ]),
                        "expectedRevision": .string(
                            description: "Current entry revision from readback, required for set and remove"
                        ),
                        "value": valueSchema,
                    ],
                    required: ["op"],
                    additionalProperties: false
                )
            ),
            read: { contact in
                .array(
                    contact[keyPath: path].map { entry in
                        .object([
                            "id": .string(entry.identifier),
                            "label": entry.label.map { .string(labelNames[$0] ?? $0) } ?? .null,
                            "rawLabel": entry.label.map(Value.string) ?? .null,
                            "revision": .string(revision(of: entry, value: encode(entry.value))),
                            "value": encode(entry.value),
                        ])
                    }
                )
            },
            apply: { contact, value in
                guard let operations = value.arrayValue, !operations.isEmpty else { throw Failure.invalidValue }
                let original = contact[keyPath: path]
                var entries = original
                for operation in operations {
                    try edit(operation, entries: &entries, decode: decode, encode: encode)
                }
                if entries != original { contact[keyPath: path] = entries }
            }
        )
    }

    private static func edit<T: NSCopying & NSSecureCoding>(
        _ operation: Value,
        entries: inout [CNLabeledValue<T>],
        decode: (Value) throws -> T,
        encode: (T) -> Value
    ) throws {
        guard let args = operation.objectValue, let verb = args["op"]?.stringValue,
            Set(args.keys).isSubset(of: ["op", "id", "label", "rawLabel", "expectedRevision", "value"]),
            args["label"] == nil || args["rawLabel"] == nil
        else { throw Failure.invalidOperation }

        if verb == "add" {
            guard args["id"] == nil, args["expectedRevision"] == nil, let value = args["value"]
            else { throw Failure.invalidOperation }
            let label = try parseLabel(args)
            let decoded = try decode(value)
            let matches = entries.filter { matchesEntry($0, label, encode(decoded), encode: encode) }
            guard matches.count <= 1 else { throw Failure.conflict }
            if matches.isEmpty { entries.append(CNLabeledValue(label: label, value: decoded)) }
            return
        }
        guard verb == "set" || verb == "remove", let id = args["id"]?.stringValue, !id.isEmpty,
            let expected = args["expectedRevision"]?.stringValue, !expected.isEmpty
        else { throw Failure.invalidOperation }
        let matches = entries.indices.filter { entries[$0].identifier == id }
        guard matches.count <= 1 else { throw Failure.conflict }
        guard let index = matches.first else { throw Failure.missingEntry }
        let entry = entries[index]
        guard revision(of: entry, value: encode(entry.value)) == expected else { throw Failure.staleEntry }
        let changesLabel = args["label"] != nil || args["rawLabel"] != nil

        if verb == "remove" {
            guard !changesLabel, args["value"] == nil else { throw Failure.invalidOperation }
            entries.remove(at: index)
            return
        }
        guard changesLabel || args["value"] != nil else { throw Failure.invalidOperation }
        let label = try changesLabel ? parseLabel(args) : entry.label
        let decoded = try args["value"].map(decode) ?? entry.value
        let desired = encode(decoded)
        if matchesEntry(entry, label, desired, encode: encode) { return }
        guard
            !entries.indices.contains(where: {
                $0 != index && matchesEntry(entries[$0], label, desired, encode: encode)
            })
        else { throw Failure.conflict }
        entries[index] = entry.settingLabel(label, value: decoded)
    }

    private static func matchesEntry<T: NSCopying & NSSecureCoding>(
        _ entry: CNLabeledValue<T>,
        _ label: String?,
        _ value: Value,
        encode: (T) -> Value
    ) -> Bool {
        entry.label == label && encode(entry.value) == value
    }

    private static let labels: [String: String] = [
        "home": CNLabelHome, "work": CNLabelWork, "school": CNLabelSchool, "other": CNLabelOther,
        "mobile": CNLabelPhoneNumberMobile, "iphone": CNLabelPhoneNumberiPhone,
        "main": CNLabelPhoneNumberMain, "homefax": CNLabelPhoneNumberHomeFax, "workfax": CNLabelPhoneNumberWorkFax,
        "otherfax": CNLabelPhoneNumberOtherFax, "pager": CNLabelPhoneNumberPager,
        "icloud": CNLabelEmailiCloud, "homepage": CNLabelURLAddressHomePage, "anniversary": CNLabelDateAnniversary,
        "spouse": CNLabelContactRelationSpouse, "partner": CNLabelContactRelationPartner,
        "friend": CNLabelContactRelationFriend, "parent": CNLabelContactRelationParent,
        "mother": CNLabelContactRelationMother, "father": CNLabelContactRelationFather,
        "child": CNLabelContactRelationChild, "son": CNLabelContactRelationSon,
        "daughter": CNLabelContactRelationDaughter,
        "brother": CNLabelContactRelationBrother, "sister": CNLabelContactRelationSister,
        "assistant": CNLabelContactRelationAssistant, "manager": CNLabelContactRelationManager,
    ]
    private static let labelNames = Dictionary(uniqueKeysWithValues: labels.map { ($0.value, $0.key) })

    private static func parseLabel(_ args: [String: Value]) throws -> String? {
        guard let value = args["rawLabel"] ?? args["label"], !value.isNull else { return nil }
        let label = try nonempty(value)
        return args["rawLabel"] != nil ? label : (labels[label.lowercased()] ?? label)
    }

    private static func revision<T: NSCopying & NSSecureCoding>(of entry: CNLabeledValue<T>, value: Value) -> String {
        let snapshot: [Value] = [.string(entry.identifier), entry.label.map(Value.string) ?? .null, value]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // The field codecs emit only JSON primitives and containers.
        guard let data = try? encoder.encode(snapshot) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static let postalParts:
        OrderedDictionary<String, ReferenceWritableKeyPath<CNMutablePostalAddress, String>> = [
            "street": \.street, "subLocality": \.subLocality, "city": \.city,
            "subAdministrativeArea": \.subAdministrativeArea, "state": \.state,
            "postalCode": \.postalCode, "country": \.country, "isoCountryCode": \.isoCountryCode,
        ]

    private static func textObject(_ keys: [String], required: [String] = []) -> JSONSchema {
        .object(
            properties: OrderedDictionary(uniqueKeysWithValues: keys.map { ($0, .string()) }),
            required: required,
            additionalProperties: false
        )
    }

    private static func textParts(_ value: Value, keys: Set<String>) throws -> [String: String] {
        guard let object = value.objectValue, !object.isEmpty, Set(object.keys).isSubset(of: keys)
        else { throw Failure.invalidValue }
        return try object.mapValues {
            guard let part = $0.stringValue else { throw Failure.invalidValue }
            return part
        }
    }

    private static func nonempty(_ value: Value) throws -> String {
        guard let string = value.stringValue, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure.invalidValue }
        return string
    }

    private static let calendars: [String: Calendar.Identifier] = [
        "chinese": .chinese, "hebrew": .hebrew, "islamic": .islamic,
    ]

    private static func dateSchema(alternate: Bool) -> JSONSchema {
        var properties: OrderedDictionary<String, JSONSchema> = [
            "month": .integer(minimum: 1, maximum: alternate ? 13 : 12),
            "day": .integer(minimum: 1, maximum: 31), "year": .integer(minimum: 1),
        ]
        if alternate { properties["calendar"] = .string(description: "chinese, hebrew, or islamic") }
        return .object(
            properties: properties,
            required: alternate ? ["day", "month", "calendar"] : ["day", "month"],
            additionalProperties: false
        )
    }

    private static func date(_ value: Value, alternate: Bool) throws -> DateComponents {
        let keys: Set<String> = alternate ? ["day", "month", "year", "calendar"] : ["day", "month", "year"]
        guard let args = value.objectValue, Set(args.keys).isSubset(of: keys),
            let month = args["month"]?.intValue, (1 ... (alternate ? 13 : 12)).contains(month),
            let day = args["day"]?.intValue, (1 ... 31).contains(day),
            args["year"] == nil || (args["year"]?.intValue ?? 0) > 0
        else { throw Failure.invalidValue }
        var components = DateComponents(year: args["year"]?.intValue, month: month, day: day)
        if alternate {
            guard let name = args["calendar"]?.stringValue, let identifier = calendars[name]
            else { throw Failure.invalidValue }
            let calendar = Calendar(identifier: identifier)
            components.calendar = calendar
            if components.year != nil {
                guard components.isValidDate(in: calendar) else { throw Failure.invalidValue }
            } else {
                // Try a cycle of representative years so yearless dates can still
                // name a valid leap-month/day combination.
                let years: ClosedRange<Int>
                switch identifier {
                case .hebrew: years = 5784 ... 5802
                case .chinese: years = 1 ... 60
                default: years = 1440 ... 1469
                }
                guard
                    years.contains(where: { year in
                        var candidate = components
                        candidate.year = year
                        return candidate.isValidDate(in: calendar)
                    })
                else { throw Failure.invalidValue }
            }
        } else {
            var validation = components
            validation.year = components.year ?? 2000
            guard validation.isValidDate(in: Calendar(identifier: .gregorian)) else { throw Failure.invalidValue }
        }
        return components
    }

    private static func encodeDate(_ date: DateComponents?, alternate: Bool) -> Value {
        guard let date, let day = date.day, let month = date.month else { return .null }
        var result: [String: Value] = ["day": .int(day), "month": .int(month)]
        if let year = date.year { result["year"] = .int(year) }
        if alternate, let calendar = date.calendar,
            let name = calendars.first(where: { $0.value == calendar.identifier })?.key
        {
            result["calendar"] = .string(name)
        }
        return .object(result)
    }

    enum Failure: LocalizedError {
        case missingFields, unsupportedField, invalidValue, invalidOperation, missingEntry, staleEntry, conflict

        var errorDescription: String? {
            switch self {
            case .missingFields: "Specify at least one field and list each field only once."
            case .unsupportedField:
                "A requested Contacts field is unsupported. See the tool schema for supported fields."
            case .invalidValue: "Supply a value that matches the field schema."
            case .invalidOperation:
                "Use add with a value, or use set or remove with the entry ID and expectedRevision from readback."
            case .missingEntry:
                "The entry no longer exists on this card. Read the field again to get its current entries."
            case .staleEntry: "The entry changed after it was read. Read the field again before editing it."
            case .conflict:
                "The edit matches or would create duplicate entries. Read the field and select the exact entry."
            }
        }
    }

    struct FieldError: LocalizedError {
        let field: String
        let failure: Failure
        var errorDescription: String? { "\(field): \(failure.localizedDescription)" }
    }
}
