import SQLite3
import XCTest
import iMessage

final class MessagesTests: XCTestCase {
    func testFetchReportsEachMessagesStoredTransport() async throws {
        let fetch = try fixtureFetch()
        let rows = try await fetch(["chatId": .string(Self.chatID)])
        XCTAssertEqual(rows.map { $0["@id"]?.stringValue }, (1 ... 8).reversed().map(Self.messageID))
        XCTAssertEqual(
            rows.map { $0["transport"]?.stringValue },
            ["iMessage", nil, nil, nil, "MMS", "SMS/MMS", "RCS", "iMessage"]
        )
        XCTAssertEqual(rows.first?["isPartOf"]?.objectValue?["name"]?.stringValue, "Mixed transports")
        for row in rows.dropFirst() {
            XCTAssertEqual(row["isPartOf"]?.objectValue, ["@id": .string(Self.chatID)])
        }
        XCTAssertTrue(rows.allSatisfy { $0["threadRoot"] == nil })
    }

    func testFetchPreservesFiltersAndLimit() async throws {
        let fetch = try fixtureFetch()
        let rows = try await fetch([
            "chatId": .string(Self.chatID),
            "participants": ["fixture@example.invalid"],
            "start": "2001-01-01T00:00:02Z",
            "end": "2001-01-01T00:00:04Z",
            "query": "MATCH",
            "isRead": false,
            "limit": 1,
        ])
        XCTAssertEqual(rows.map { $0["@id"]?.stringValue }, [Self.messageID(2)])
        XCTAssertEqual(rows.first?["transport"]?.stringValue, "RCS")

        let limitedRows = try await fetch(["query": "match", "limit": 1])
        XCTAssertEqual(limitedRows.map { $0["@id"]?.stringValue }, [Self.messageID(9)])

        let wrongParticipant = try await fetch([
            "chatId": .string(Self.chatID),
            "participants": ["other@example.invalid"],
        ])
        XCTAssertTrue(wrongParticipant.isEmpty)
    }

    func testAttachmentDoesNotDisambiguateCarrierTransport() async throws {
        let fetch = try fixtureFetch()
        let rows = try await fetch([
            "chatId": .string(Self.chatID),
            "attachments": true,
            "isRead": true,
        ])
        XCTAssertEqual(rows.map { $0["@id"]?.stringValue }, [Self.messageID(3)])
        XCTAssertEqual(rows.first?["transport"]?.stringValue, "SMS/MMS")
        XCTAssertEqual(
            rows.first?["attachment"]?.arrayValue?.first?.objectValue?["@id"]?.stringValue,
            "synthetic-attachment"
        )
    }

    func testThreadFetchPreservesRootAndReplyRestrictions() async throws {
        let fetch = try fixtureFetch()
        let root = Self.messageID(1)
        let rows = try await fetch(["chatId": .string(Self.chatID), "threadRootId": .string(root)])
        XCTAssertEqual(rows.map { $0["@id"]?.stringValue }, [Self.messageID(8)])
        XCTAssertEqual(rows.first?["threadRoot"]?.objectValue, ["@id": .string(root)])
        XCTAssertEqual(rows.first?["transport"]?.stringValue, "iMessage")
    }

    private static let chatID = "any;-;fixture@example.invalid"

    private static func messageID(_ number: Int) -> String {
        "00000000-0000-4000-8000-00000000000\(number)"
    }

    private func fixtureFetch() throws -> ([String: Value]) async throws -> [[String: Value]] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("chat.db").path

        var database: OpaquePointer?
        let openResult = sqlite3_open(path, &database)
        defer { sqlite3_close(database) }
        guard openResult == SQLITE_OK, let database else { throw FixtureError.couldNotOpen }
        let sql = """
            CREATE TABLE handle (id TEXT, uncanonicalized_id TEXT);
            CREATE TABLE chat (guid TEXT, display_name TEXT, service_name TEXT);
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
            CREATE TABLE attachment (
                guid TEXT, filename TEXT, transfer_name TEXT, mime_type TEXT,
                total_bytes INTEGER, is_sticker INTEGER, hide_attachment INTEGER
            );
            CREATE TABLE message (
                guid TEXT UNIQUE, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER,
                handle_id INTEGER, service TEXT, date_read INTEGER, thread_originator_guid TEXT,
                associated_message_type INTEGER, date_edited INTEGER, date_retracted INTEGER
            );
            INSERT INTO handle (id) VALUES ('fixture@example.invalid'), ('other@example.invalid');
            INSERT INTO chat VALUES ('\(Self.chatID)', 'Mixed transports', 'iMessage'),
                                    ('any;-;other@example.invalid', NULL, 'iMessage');
            INSERT INTO chat_handle_join VALUES (1, 1), (2, 2);
            INSERT INTO message
                (guid, text, date, is_from_me, handle_id, service, date_read, thread_originator_guid)
            VALUES
                ('\(Self.messageID(1))', 'Synthetic root', 1000000000, 0, 1, 'iMessage', 0, NULL),
                ('\(Self.messageID(2))', 'Synthetic match', 2000000000, 0, 1, 'rCs', 0, '\(Self.messageID(1))'),
                ('\(Self.messageID(3))', 'Synthetic match', 3000000000, 0, 1, 'SMS', 3100000000, NULL),
                ('\(Self.messageID(4))', 'Synthetic match', 4000000000, 0, 1, 'MMS', 0, NULL),
                ('\(Self.messageID(5))', 'Synthetic blank service', 5000000000, 0, 1, '', 0, NULL),
                ('\(Self.messageID(6))', 'Synthetic unfamiliar service', 6000000000, 0, 1, 'Future', 0, NULL),
                ('\(Self.messageID(7))', 'Synthetic missing service', 7000000000, 0, 1, NULL, 0, NULL),
                ('\(Self.messageID(8))', 'Synthetic reply', 8000000000, 1, 0, 'iMessage', 0, '\(Self.messageID(1))'),
                ('\(Self.messageID(9))', 'Other chat match', 9000000000, 0, 2, 'iMessage', 0, '\(Self.messageID(1))');
            INSERT INTO chat_message_join SELECT 1, ROWID FROM message WHERE ROWID < 9;
            INSERT INTO chat_message_join VALUES (2, 9);
            INSERT INTO attachment VALUES ('synthetic-attachment', NULL, 'fixture.png', 'image/png', 1, 0, 0);
            INSERT INTO message_attachment_join VALUES (3, 1);
            """
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw FixtureError.invalidSchema(String(cString: sqlite3_errmsg(database)))
        }

        let tool = MessageService.shared.makeFetchTool {
            MessageService.DatabaseAccess(
                database: try iMessage.Database(path: path, mode: .live),
                path: path,
                scopedURL: nil
            )
        }
        XCTAssertEqual(tool.name, "messages_fetch")
        return { arguments in
            let result = try await tool(arguments)
            let parts = try XCTUnwrap(result.objectValue?["hasPart"]?.arrayValue)
            return try parts.map { try XCTUnwrap($0.objectValue) }
        }
    }

    private enum FixtureError: Error {
        case couldNotOpen
        case invalidSchema(String)
    }
}
