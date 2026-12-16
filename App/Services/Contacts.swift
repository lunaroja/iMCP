import Contacts
import Foundation
import JSONSchema
import OSLog
import Ontology
import OrderedCollections

private let log = Logger.service("contacts")

private let contactKeys =
    [
        CNContactTypeKey,
        CNContactGivenNameKey,
        CNContactFamilyNameKey,
        CNContactBirthdayKey,
        CNContactOrganizationNameKey,
        CNContactJobTitleKey,
        CNContactPhoneNumbersKey,
        CNContactEmailAddressesKey,
        CNContactInstantMessageAddressesKey,
        CNContactSocialProfilesKey,
        CNContactUrlAddressesKey,
        CNContactPostalAddressesKey,
        CNContactRelationsKey,
    ] as [CNKeyDescriptor]

private let contactProperties: OrderedDictionary<String, JSONSchema> = [
    "givenName": .string(),
    "familyName": .string(),
    "organizationName": .string(),
    "jobTitle": .string(),
    "phoneNumbers": .object(
        properties: [
            "mobile": .string(),
            "work": .string(),
            "home": .string(),
        ],
        additionalProperties: true
    ),
    "emailAddresses": .object(
        properties: [
            "work": .string(),
            "home": .string(),
        ],
        additionalProperties: true
    ),
    "postalAddresses": .object(
        properties: [
            "work": .object(
                properties: [
                    "street": .string(),
                    "city": .string(),
                    "state": .string(),
                    "postalCode": .string(),
                    "country": .string(),
                ]
            ),
            "home": .object(
                properties: [
                    "street": .string(),
                    "city": .string(),
                    "state": .string(),
                    "postalCode": .string(),
                    "country": .string(),
                ]
            ),
        ],
        additionalProperties: true
    ),
    "birthday": .object(
        properties: [
            "day": .integer(minimum: 1, maximum: 31),
            "month": .integer(minimum: 1, maximum: 12),
            "year": .integer(),
        ],
        required: ["day", "month"]
    ),
]

final class ContactsService: Service {
    private let contactStore = CNContactStore()
    private let contactStoreQueue = DispatchQueue(label: "iMCP.contacts", qos: .utility)
    private let photoEditor = ContactPhotoEditor()

    static let shared = ContactsService()

    private func runContactStore<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            contactStoreQueue.async {
                continuation.resume(with: Result { try operation() })
            }
        }
    }

    /// The filters of `contacts_search`, without a name or an email address that is blank.
    static func searchFilters(
        from arguments: [String: Value]
    ) throws -> (name: String?, phone: String?, email: String?) {
        let name = try arguments.string("name")?.trimmingCharacters(in: .whitespaces)
        let phone = try arguments.string("phone")
        let email = try arguments.string("email")?.trimmingCharacters(in: .whitespaces).lowercased()
        return (
            name: name?.isEmpty == true ? nil : name,
            phone: phone,
            email: email?.isEmpty == true ? nil : email
        )
    }

    var isActivated: Bool {
        get async {
            let status = CNContactStore.authorizationStatus(for: .contacts)
            return status == .authorized
        }
    }

    func activate() async throws {
        log.debug("Activating contacts service")
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            log.debug("Contacts access authorized")
            return
        case .denied:
            log.error("Contacts access denied")
            throw NSError(
                domain: "ContactsService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Contacts access denied"]
            )
        case .restricted:
            log.error("Contacts access restricted")
            throw NSError(
                domain: "ContactsService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Contacts access restricted"]
            )
        case .notDetermined:
            log.debug("Requesting contacts access")
            _ = try await contactStore.requestAccess(for: .contacts)
        @unknown default:
            log.error("Unknown contacts authorization status")
            throw NSError(
                domain: "ContactsService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Unknown contacts authorization status"]
            )
        }
    }

    var tools: [Tool] {
        photoEditor.lookupTool
        photoEditor.replaceTool

        Tool(
            name: "contacts_me",
            description:
                "Get contact information about the user, including name, phone number, email, birthday, relations, address, online presence, and occupation. Always run this tool when the user asks a question that requires personal information about themselves.",
            inputSchema: .object(
                properties: [:],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Who Am I?",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { _ in
            let contact = try await self.runContactStore {
                try self.contactStore.unifiedMeContactWithKeys(toFetch: contactKeys)
            }
            return listedPerson(from: contact)
        }

        Tool(
            name: "contacts_search",
            description:
                "Search contacts by name, phone number, and/or email",
            inputSchema: .object(
                properties: [
                    "name": .string(
                        description: "Name to search for"
                    ),
                    "phone": .string(
                        description: "Phone number to search for"
                    ),
                    "email": .string(
                        description: "Email address to search for"
                    ),
                    "limit": .integer(
                        description: "Maximum number of contacts to return. Returns every match by default.",
                        minimum: 1
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Search Contacts",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let filters = try Self.searchFilters(from: arguments)
            var predicates: [NSPredicate] = []

            if let name = filters.name {
                predicates.append(CNContact.predicateForContacts(matchingName: name))
            }

            if let phone = filters.phone {
                let phoneNumber = CNPhoneNumber(stringValue: phone)
                predicates.append(CNContact.predicateForContacts(matching: phoneNumber))
            }

            if let email = filters.email {
                predicates.append(CNContact.predicateForContacts(matchingEmailAddress: email))
            }

            guard !predicates.isEmpty else {
                throw NSError(
                    domain: "ContactsService",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: "At least one valid search parameter is required"
                    ]
                )
            }

            let finalPredicate =
                predicates.count == 1
                ? predicates[0]
                : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)

            let contacts = try await self.runContactStore {
                try self.contactStore.unifiedContacts(
                    matching: finalPredicate,
                    keysToFetch: contactKeys
                )
            }

            let limit = arguments["limit"]?.intValue.map { max($0, 1) } ?? Int.max
            let people = contacts.compactMap { listedPerson(from: $0) }
            return JSONLDGraph(Array(people.prefix(limit)))
        }

        Tool(
            name: "contacts_list",
            description:
                "List contacts in a stable order. Returns every contact by default; use limit and offset to page through large address books.",
            inputSchema: .object(
                properties: [
                    "limit": .integer(
                        description: "Maximum number of contacts to return",
                        minimum: 1
                    ),
                    "offset": .integer(
                        description: "Number of contacts to skip, in the same stable order",
                        default: .int(0),
                        minimum: 0
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "List Contacts",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            var limit = Int.max
            if case .int(let value) = arguments["limit"], value > 0 {
                limit = value
            }
            var offset = 0
            if case .int(let value) = arguments["offset"], value > 0 {
                offset = value
            }

            let contacts = try await self.runContactStore {
                var results: [CNContact] = []
                let request = CNContactFetchRequest(keysToFetch: contactKeys)
                request.unifyResults = true
                request.sortOrder = .userDefault
                try self.contactStore.enumerateContacts(with: request) { contact, _ in
                    results.append(contact)
                }
                return results
            }

            // Filter before paging so skipped organizations do not shorten pages.
            let people = contacts.compactMap { listedPerson(from: $0) }
            return JSONLDGraph(Array(people.dropFirst(offset).prefix(limit)))
        }

        Tool(
            name: "contacts_source_cards",
            description:
                "List the source cards and account names for one contact identifier from Contacts search. Select the intended source identifier before requesting a targeted edit on a linked contact.",
            inputSchema: .object(
                properties: ["identifier": .string(description: "Contact identifier from Contacts search or creation")],
                required: ["identifier"],
                additionalProperties: false
            ),
            annotations: .init(title: "Find Contact Source Cards", readOnlyHint: true, openWorldHint: false)
        ) { arguments in
            let identifier = try Self.identifier(arguments)
            guard arguments.count == 1 else { throw ContactEditError.invalidSourceLookup }
            return try await self.runContactStore {
                try self.sourceCards(for: identifier)
            }
        }

        Tool(
            name: "contacts_read_fields",
            description:
                "Read only the requested fields on one exact Contacts card. Use each labeled entry ID and revision to edit or remove that value. For linked contacts, choose a source with contacts_source_cards.",
            inputSchema: .object(
                properties: [
                    "identifier": .string(description: "Exact card identifier from Contacts search or creation"),
                    "fields": .array(
                        items: .string(enum: ContactField.fields.keys.map { .string($0) }),
                        minItems: 1,
                        uniqueItems: true
                    ),
                ],
                required: ["identifier", "fields"],
                additionalProperties: false
            ),
            annotations: .init(title: "Read Contact Fields", readOnlyHint: true, openWorldHint: false)
        ) { arguments in
            let identifier = try Self.identifier(arguments)
            guard arguments.count == 2, let values = arguments["fields"]?.arrayValue else {
                throw ContactField.Failure.missingFields
            }
            let names = values.compactMap(\.stringValue)
            guard names.count == values.count else { throw ContactField.Failure.unsupportedField }
            let fields = try ContactField.selected(names)
            return try await self.runContactStore {
                let contact = try self.exactContact(identifier: identifier, fields: fields)
                return self.readback(contact, fields: fields)
            }
        }

        Tool(
            name: "contacts_update",
            description:
                "Update an existing contact. Use fieldEdits for targeted changes, including Spouse (contactRelations). Read labeled entry IDs via contacts_read_fields. Existing top-level properties still use their original update format.",
            inputSchema: .object(
                properties: ([
                    "identifier": .string(
                        description: "Unique identifier of the contact to update"
                    ),
                    "fieldEdits": ContactField.patchSchema,
                ] as OrderedDictionary).merging(
                    contactProperties,
                    uniquingKeysWith: { new, _ in new }
                ),
                required: ["identifier"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Update Contact",
                readOnlyHint: false,
                destructiveHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let identifier = try Self.identifier(arguments)
            if let edit = arguments["fieldEdits"] {
                guard arguments.count == 2, let patch = edit.objectValue else {
                    throw ContactEditError.patchOnly
                }
                let fields = try ContactField.selected(Array(patch.keys))
                return try await self.runContactStore {
                    let contact = try self.exactContact(identifier: identifier, fields: fields)
                    let before = self.readback(contact, fields: fields)
                    try ContactField.applyPatch(patch, fields: fields, to: contact)
                    if self.readback(contact, fields: fields) != before {
                        let request = CNSaveRequest()
                        request.update(contact)
                        do { try self.contactStore.execute(request) } catch { throw ContactEditError.store(error) }
                    }
                    let saved = try self.exactContact(identifier: identifier, fields: fields)
                    return UpdateResult.fields(self.readback(saved, fields: fields))
                }
            }
            guard Set(arguments.keys).isSubset(of: Set(contactProperties.keys).union(["identifier"])) else {
                throw ContactField.Failure.unsupportedField
            }

            // Serialize the fetch, edit, and save together
            // so later updates use the latest contact.
            return try await self.runContactStore {
                // Preserve the stored identity and leave unfetched fields untouched.
                let request = CNContactFetchRequest(keysToFetch: contactKeys)
                request.predicate = CNContact.predicateForContacts(withIdentifiers: [identifier])
                request.mutableObjects = true
                request.unifyResults = true

                var contact: CNMutableContact?
                try self.contactStore.enumerateContacts(with: request) { fetchedContact, stop in
                    contact = fetchedContact as? CNMutableContact
                    stop.pointee = true
                }

                guard let updatedContact = contact else {
                    throw NSError(
                        domain: "ContactsService",
                        code: 2,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Contact not found with identifier: \(identifier)"
                        ]
                    )
                }

                updatedContact.populate(from: arguments)

                let saveRequest = CNSaveRequest()
                saveRequest.update(updatedContact)

                try self.contactStore.execute(saveRequest)
                return UpdateResult.legacy(Person(updatedContact))
            }
        }

        Tool(
            name: "contacts_create",
            description:
                "Create a new contact with the specified information.",
            inputSchema: .object(
                properties: contactProperties,
                required: ["givenName"]
            ),
            annotations: .init(
                title: "Create Contact",
                readOnlyHint: false,
                openWorldHint: false
            )
        ) { arguments in
            return try await self.runContactStore {
                let newContact = CNMutableContact()
                newContact.populate(from: arguments)

                if newContact.givenName.isEmpty {
                    throw NSError(
                        domain: "ContactsService",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Given name is required"]
                    )
                }

                let saveRequest = CNSaveRequest()
                saveRequest.add(newContact, toContainerWithIdentifier: nil)

                try self.contactStore.execute(saveRequest)
                return Person(newContact)
            }
        }
    }

    private static func identifier(_ arguments: [String: Value]) throws -> String {
        guard let identifier = arguments["identifier"]?.stringValue,
            !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ContactEditError.missingIdentifier }
        return identifier
    }

    private struct SourceCard: Encodable {
        let identifier: String
        let containerIdentifier: String
        let account: String
    }

    private func sourceCards(for identifier: String) throws -> [SourceCard] {
        let keys = [CNContactIdentifierKey as CNKeyDescriptor]
        var sources: [SourceCard] = []
        do {
            let unified = try contactStore.unifiedContact(withIdentifier: identifier, keysToFetch: keys)
            for container in try contactStore.containers(matching: nil) {
                let request = CNContactFetchRequest(keysToFetch: keys)
                request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
                request.unifyResults = false
                try contactStore.enumerateContacts(with: request) { source, _ in
                    // Only return the identifiers and account of cards linked to
                    // the requested contact. No names or contact fields are fetched.
                    guard
                        source.identifier == unified.identifier
                            || unified.isUnifiedWithContact(withIdentifier: source.identifier)
                    else { return }
                    sources.append(
                        SourceCard(
                            identifier: source.identifier,
                            containerIdentifier: container.identifier,
                            account: container.name
                        )
                    )
                }
            }
        } catch {
            throw ContactEditError.store(error)
        }
        guard !sources.isEmpty else { throw ContactEditError.noExactCard }
        return sources.sorted { ($0.account, $0.identifier) < ($1.account, $1.identifier) }
    }

    private func exactContact(identifier: String, fields: [String: ContactField]) throws -> CNMutableContact {
        let keys = ([CNContactIdentifierKey] + fields.values.map(\.key)) as [CNKeyDescriptor]
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.predicate = CNContact.predicateForContacts(withIdentifiers: [identifier])
        request.unifyResults = false
        request.mutableObjects = true
        var matches: [CNContact] = []
        do {
            try contactStore.enumerateContacts(with: request) { card, stop in
                matches.append(card)
                stop.pointee = ObjCBool(matches.count > 1)
            }
        } catch {
            throw ContactEditError.store(error)
        }
        guard matches.count == 1, let card = matches.first as? CNMutableContact, card.identifier == identifier else {
            throw ContactEditError.noExactCard
        }
        return card
    }

    private func readback(_ card: CNMutableContact, fields: [String: ContactField]) -> [String: Value] {
        fields.mapValues { $0.read(card) }
    }

    private enum UpdateResult: Encodable {
        case legacy(Person?)
        case fields([String: Value])

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .legacy(let person): try container.encode(person)
            case .fields(let fields): try container.encode(fields)
            }
        }
    }

    private enum ContactEditError: LocalizedError {
        case missingIdentifier, invalidSourceLookup, noExactCard, patchOnly, unauthorized, readOnly, accountRejected,
            unavailable

        static func store(_ error: Error) -> ContactEditError {
            guard let contacts = error as? CNError else { return .unavailable }
            switch contacts.code {
            case .authorizationDenied, .unauthorizedKeys, .featureDisabledByUser: return .unauthorized
            case .recordNotWritable, .parentContainerNotWritable, .noAccessableWritableContainers: return .readOnly
            case .recordDoesNotExist, .recordIdentifierInvalid: return .noExactCard
            case .validationMultipleErrors, .validationTypeMismatch, .validationConfigurationError, .policyViolation:
                return .accountRejected
            default: return .unavailable
            }
        }

        var errorDescription: String? {
            switch self {
            case .missingIdentifier: "Provide the exact Contacts card identifier."
            case .invalidSourceLookup: "Provide only the identifier for source-card lookup."
            case .noExactCard:
                "The identifier did not match exactly one source card. Use contacts_source_cards to select the intended card and account."
            case .patchOnly: "Send fieldEdits with the identifier and omit the legacy top-level fields."
            case .unauthorized: "Contacts access or access to a requested field is denied for iMCP."
            case .readOnly: "The card or its account is read-only. Select a writable card."
            case .accountRejected:
                "The Contacts account rejected a requested value or field. Check the field format and account capabilities."
            case .unavailable:
                "Contacts could not complete the operation. Read the selected fields before retrying a write."
            }
        }
    }

}

/// Includes people marked as companies in Contacts.
/// Excludes organization cards without a given or family name.
private func listedPerson(from contact: CNContact) -> Person? {
    if let person = Person(contact) {
        return person
    }
    guard contact.contactType == .organization,
        !contact.givenName.isEmpty || !contact.familyName.isEmpty,
        let copy = contact.mutableCopy() as? CNMutableContact
    else { return nil }

    copy.contactType = .person
    return Person(copy)
}
