# Photos write capability audit

iMCP exposes a default-off action to favorite explicit photos, and it can
discover assets and albums through existing read tools. Keep those as building
blocks for workflows such as curating Featured Photos or organizing trip photos.
Use PhotoKit for writes, check whether the target supports each edit, and
verify the resulting state. These are design recommendations, with macOS API
availability checked against the SDK. Only the favorite action is implemented
here.

| Priority | Capability | Boundary |
| --- | --- | --- |
| Next | Add existing items to an album | Take explicit album and asset IDs. Start with editable regular albums. Skip assets already in the album and verify membership. |
| Next | Create albums | Create in a specified location. Return the album ID. Handle duplicate names explicitly so a retry cannot create duplicates. |
| Next | Remove items from an album | Target explicit membership. Preserve the assets in the library. Give this its own control because it removes an existing association. |
| After albums | Edit captions and add or remove keywords | PhotoKit exposes these writes on macOS 27. Separate caption replacement from keyword additions and removals. Show existing text before overwriting or clearing. |
| As requested | Remove favorites, rename or move albums, import assets | Require explicit targets. Import from a user-selected or already authorized local file and design retries before supporting batches. |
| Defer | Correct capture date, time zone, or location | These changes affect chronology, map placement and potentially synced libraries. Require a concrete workflow and before/after review. Check OS support per field. |
| Defer | Hide, trash, share, change library membership, or edit pixels | Give visibility, destructive operations, external sharing, and content edits separate designs and controls. |

Apple's [PhotoKit album sample](https://developer.apple.com/documentation/photokit/browsing-and-modifying-photo-albums)
shows the split between album membership and library deletion. The
[asset change request API](https://developer.apple.com/documentation/photos/phassetchangerequest)
covers metadata and content edits. The [collection change request API](https://developer.apple.com/documentation/photos/phassetcollectionchangerequest)
covers album operations.
