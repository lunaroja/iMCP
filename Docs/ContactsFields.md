# Apple Contacts fields

`contacts_read_fields` reads only the fields you request from one exact source
card. Use the identifier from Contacts search or creation. For linked contacts,
pass the search identifier to `contacts_source_cards` and choose the intended
account and source identifier before reading or editing the card. If macOS or the
account denies access or rejects a write, iMCP returns a Contacts-specific error.

Use `contacts_update` with `identifier` and `fieldEdits` for targeted edits.
The response contains the edited fields read back from the store. Labeled
fields return entry IDs, display labels, exact labels, values, and revisions.
Supply only the fields you intend to edit. Send legacy top-level properties
separately if you depend on their existing whole-field replacement format.

## Spouse and other related names

Send the following patch to one card, then repeat on the other card with the
first person's name. Apple stores related names as labeled text, so each card
has its own entry.

```json
{
  "identifier": "<exact-card-id>",
  "fieldEdits": {
    "contactRelations": [
      {"op": "add", "label": "spouse", "value": "Synthetic Second"}
    ]
  }
}
```

An identical label and value is an idempotent add. For `set` and `remove`, pass
the entry's `id` and its latest `revision` as `expectedRevision`. A stale edit
requires a fresh read. Use `set` with a new `value` to change a name. Omit both
label properties to retain the current label. Supply `label` for a familiar
alias like `spouse`. Supply `rawLabel` for a literal label or to round-trip the
exact label from readback. A null label clears it. Entry IDs and revisions are
specific to a source card and field.

The same entry operations work for phones, email, postal addresses, web URLs,
other dates, social profiles, and instant message addresses. To change a
structured entry, read its current object and supply the intended complete
value. Other entries on that card stay in place.

## Field coverage

The framework column uses the public SDK's [CNContact] and [CNMutableContact]
properties. The baseline column describes the previously installed iMCP
Contacts catalog. The targeted path requires the existing iMCP Contacts service
and client access, plus an account that supports the field and allows writes.

| Fields | Contacts.framework | Baseline MCP | Targeted MCP |
| --- | --- | --- | --- |
| Given and family names, organization name, job title | Read/write | Read, set and clear strings | Read, set, clear |
| Prefix, middle name, previous family name, suffix, nickname, department, phonetic given/middle/family/organization names | Read/write | No targeted read or edit | Read, set, clear |
| Card type | Read/write | Used to interpret results, no edit | Read and set `person` or `organization` |
| Gregorian birthday | Read/write with optional year | Read and set | Read, set, clear |
| Alternate birthday | Read/write with a supported lunisolar calendar | No targeted read or edit | Read, set, clear with `chinese`, `hebrew`, or `islamic` |
| Phones and email addresses | Read/write labeled arrays | Read values and replace the supplied array | Read and add, set, or remove one labeled entry |
| Postal addresses | Read/write labeled arrays | Read and replace the supplied array with basic address components | Read and add, set, or remove one entry, including sublocality, subadministrative area, and ISO country code |
| Related names, URLs, instant messaging, and social profiles | Read/write labeled arrays | Some values in existing contact results, no targeted edit | Read and add, set, or remove one entry |
| Other dates, including anniversaries | Read/write labeled array of Gregorian dates | No targeted read or edit | Read and add, set, or remove one entry |
| Notes | Read/write requires Apple's Contacts notes entitlement | Unavailable | Unavailable under the app's current entitlements |
| Full image data | Read/write on accessible, writable cards | Opt-in replacement of the configured card with native file selection and approval | Existing approved replacement can add or replace the photo. General image read and removal are outside that grant |
| Thumbnail and image availability | Derived read-only properties | No general raw photo read | Read-only in the SDK, not exposed by these field tools |
| Identifiers, links, groups, and account/container | Identifiers are read-only. Groups and containers use separate framework APIs | Identifiers on lookup results | Identifier selects the source card. Group membership, account moves, and linking are separate operations |
| Device or app-managed fields outside `CNMutableContact` | No public card setter in the SDK | Unavailable | Unavailable |

A writable card and a public setter establish a possible write. Account
providers can still reject a field, make a card read-only, or normalize a
saved value. Check the field-specific readback when testing a provider.
Contact changes are saved on the Mac. Each spouse relationship is saved in a
separate request, so check both cards before treating a reciprocal edit as
complete.

[CNContact]: https://developer.apple.com/documentation/contacts/cncontact
[CNMutableContact]: https://developer.apple.com/documentation/contacts/cnmutablecontact
