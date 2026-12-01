import Foundation
import XCTest
import os

/// These scripts send no Apple events to other apps.
final class AppleScriptTests: XCTestCase {
    @MainActor
    func testScriptsRunOffTheMainThread() async throws {
        // Hold the serial queue. A script that ran on the main actor
        // would finish anyway; a script on the queue waits.
        let release = DispatchSemaphore(value: 0)
        NSAppleScript.executionQueue.async { release.wait() }

        let finished = OSAllocatedUnfairLock(initialState: false)
        let script = Task { @MainActor in
            defer { finished.withLock { $0 = true } }
            return try await NSAppleScript.execute("return 1 + 1").int32Value
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(finished.withLock { $0 }, "the script did not wait for the queue")

        release.signal()
        let sum = try await script.value
        XCTAssertEqual(sum, 2)
    }

    func testCancelledTasksRunNoScript() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NSAppleScript.execute("return 2").int32Value
        }
        do {
            _ = try await task.value
            XCTFail("expected a cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testCancellingAQueuedScriptStopsItBeforeItRuns() async throws {
        // Hold the serial queue, so that the script waits until after it is cancelled.
        let release = DispatchSemaphore(value: 0)
        NSAppleScript.executionQueue.async { release.wait() }

        let queued = Task { try await NSAppleScript.execute("return 2").int32Value }
        try await Task.sleep(for: .milliseconds(50))
        queued.cancel()
        release.signal()

        do {
            let result = try await queued.value
            XCTFail("the queued script ran and returned \(result)")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testHandlerReceivesInputAsData() async throws {
        let text = "quotes: \" and \\ and emoji 📝\nreturn false"
        let result = try await NSAppleScript.execute(
            "on echoText(theText)\nreturn theText\nend echoText",
            calling: .init("echoText", [.string(text)])
        )
        XCTAssertEqual(result.stringValue, text)
    }

    func testCancellingDuringAuthorizationPreventsExecution() async {
        let entered = expectation(description: "The script reached its pre-execution check")
        let release = DispatchSemaphore(value: 0)
        let script = Task {
            try await NSAppleScript.execute(
                "return true",
                beforeSending: {
                    entered.fulfill()
                    release.wait()
                }
            ).booleanValue
        }
        await fulfillment(of: [entered], timeout: 5)
        script.cancel()
        release.signal()

        do {
            _ = try await script.value
            XCTFail("the cancelled script ran")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testScriptErrorsKeepTheirNumberAndMessage() async {
        do {
            _ = try await NSAppleScript.execute("error \"Not allowed.\" number -1743")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(
                error as? NSAppleScript.ExecutionError,
                NSAppleScript.ExecutionError(number: -1743, message: "Not allowed.")
            )
        }

        do {
            _ = try await NSAppleScript.execute("return (")
            XCTFail("expected a compile error")
        } catch {
            XCTAssertNotNil((error as? NSAppleScript.ExecutionError)?.number)
        }
    }

    func testAuthorizationCanRejectQueuedScript() async throws {
        struct Rejected: Error {}
        do {
            _ = try await NSAppleScript.execute("return true", beforeSending: { throw Rejected() })
            XCTFail("expected authorization failure")
        } catch {
            XCTAssertTrue(error is Rejected)
        }
    }

    func testNotesBodyEscapesCallerText() {
        XCTAssertEqual(
            NotesCreation.noteBody(title: "A < B", text: "hello & goodbye\r\n<img src=x> 📝"),
            "<div>A &lt; B</div><div>hello &amp; goodbye<br>&lt;img src=x&gt; 📝</div>"
        )
    }

    func testNotesCreationToolsDefaultToDisabled() async throws {
        let inputs: [(Tool, [String: Value])] = [
            (
                NotesCreation.noteTool,
                [
                    "account": "Synthetic Account",
                    "folderPath": ["Synthetic Folder"],
                    "title": "Synthetic Note",
                    "text": "Synthetic text",
                ]
            ),
            (NotesCreation.folderTool, ["account": "Synthetic Account", "name": "Synthetic Folder"]),
        ]
        for (tool, arguments) in inputs {
            do {
                _ = try await tool(arguments)
                XCTFail("expected the Notes creation tool to be disabled")
            } catch {
                XCTAssertEqual(error.localizedDescription, "This Notes creation tool is off in iMCP settings.")
            }
        }
    }

    func testNotesDestinationComparisonIsExact() async throws {
        let match = try await NSAppleScript.execute(
            NotesCreation.script,
            calling: .init("exactName", ["Café - [test]", "Café - [test]"].map { .string($0) })
        )
        XCTAssertTrue(match.booleanValue)
        for different in ["café - [test]", "Cafe - [test]", "Café -[test]", "Café – [test]"] {
            let mismatch = try await NSAppleScript.execute(
                NotesCreation.script,
                calling: .init("exactName", ["Café - [test]", different].map { .string($0) })
            )
            XCTAssertFalse(mismatch.booleanValue)
        }
    }

    /// A handler receives hostile text as a value: the script that would run it never does.
    func testHandlerParametersAreValuesNotScriptSource() async throws {
        let hostile = "\" & (do shell script \"touch /tmp/imcp-should-not-exist\") & \"\\"
        let echoed = try await NSAppleScript.execute(
            """
            on echo(valueOne, valueTwo)
                return valueOne & "|" & valueTwo
            end echo
            """,
            calling: NSAppleScript.Subroutine("echo", [.string(hostile), .string("a\nb")])
        )
        XCTAssertEqual(echoed.stringValue, hostile + "|a\nb")
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/imcp-should-not-exist"))
    }

    func testSubroutineEventEncodesTypedParameters() throws {
        let code: FourCharCode = 0x694D_7367  // 'iMsg'
        let event = NSAppleScript.Subroutine(
            "SendItem",
            [.string("hello"), .boolean(true), .strings(["a", "b"]), .enumCode(code)]
        ).event()

        XCTAssertEqual(event.paramDescriptor(forKeyword: 0x736E_616D)?.stringValue, "senditem")
        let args = try XCTUnwrap(event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)))
        XCTAssertEqual(args.numberOfItems, 4)
        XCTAssertEqual(args.atIndex(1)?.stringValue, "hello")
        XCTAssertEqual(args.atIndex(2)?.booleanValue, true)
        XCTAssertEqual(args.atIndex(3)?.numberOfItems, 2)
        XCTAssertEqual(args.atIndex(3)?.atIndex(1)?.stringValue, "a")
        XCTAssertEqual(args.atIndex(3)?.atIndex(2)?.stringValue, "b")
        XCTAssertEqual(args.atIndex(4)?.enumCodeValue, code)
    }

    func testBeforeSendingRunsImmediatelyBeforeTheScript() async throws {
        let marker = OSAllocatedUnfairLock(initialState: 0)
        let result = try await NSAppleScript.execute("return 7") {
            marker.withLock { $0 = 1 }
        }
        XCTAssertEqual(result.int32Value, 7)
        XCTAssertEqual(marker.withLock { $0 }, 1)

        struct Stop: Error {}
        do {
            _ = try await NSAppleScript.execute("error \"ran\" number 1") { throw Stop() }
            XCTFail("expected the hook's error")
        } catch {
            XCTAssertTrue(error is Stop, "\(error)")
        }
    }

    func testCancelledTasksSkipTheHook() async {
        let called = OSAllocatedUnfairLock(initialState: false)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NSAppleScript.execute("return 2") { called.withLock { $0 = true } }
                .int32Value
        }
        _ = try? await task.value
        XCTAssertFalse(called.withLock { $0 })
    }

    /// A task cancelled while the hook is running must not start the script.
    func testCancellingDuringTheHookStopsTheScript() async throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let task = Task {
            try await NSAppleScript.execute("return 3") {
                entered.signal()
                release.wait()
            }.int32Value
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "the hook never ran")
        task.cancel()
        release.signal()
        do {
            _ = try await task.value
            XCTFail("the script ran after the task was cancelled during the hook")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}
