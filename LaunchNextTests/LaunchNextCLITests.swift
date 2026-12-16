import XCTest

@MainActor
final class LaunchNextCLITests: XCTestCase {
    private let paths = ["--path", "A.app", "--path", "B.app"]

    func testQuotedEmptyNamesKeepDryRun() {
        for name in ["\"\"", "''"] {
            let line = "create-folder --path A.app --path B.app --name \(name) --dry-run"
            guard case let .success(tokens) = LaunchNextCLI.tokenizeCommandLine(line),
                  case let .success(arguments) = LaunchNextCLI.parseCreateFolderArguments(Array(tokens.dropFirst())) else {
                return XCTFail("Expected a valid dry run")
            }
            XCTAssertEqual(arguments["folderName"], "")
            XCTAssertEqual(arguments["dryRun"], "true")
        }
    }

    func testMissingFolderValuesCannotConsumeDryRun() {
        for option in ["--name", "--path", "--index"] {
            guard case let .failure(message) = LaunchNextCLI.parseCreateFolderArguments(paths + [option, "--dry-run"]) else {
                return XCTFail("Unexpectedly accepted a missing value for \(option)")
            }
            XCTAssertTrue(message.contains(option))
        }
    }

    func testMissingMovePathAndSearchQueryCannotConsumeFlags() {
        let move = ["--source", "normal-app", "--to", "normal-index", "--index", "0", "--path", "--dry-run"]
        guard case .failure = LaunchNextCLI.parseMoveArguments(move) else {
            return XCTFail("Missing path consumed --dry-run")
        }
        guard case .failure = LaunchNextCLI.parseSearchArguments(["--query", "--json"]) else {
            return XCTFail("Missing query consumed --json")
        }
    }

    func testHistoryRoundTripPreservesArgumentsAndDryRun() throws {
        for name in ["", "Work Tools", "John's", "A\"B", "A\\B", "C\\", "a\tb", "组 \"A\"\\", "a\\\"b", "--Work"] {
            let input = paths + ["--name", name, "--dry-run"]
            let entry = try XCTUnwrap(LaunchNextCLI.historyEntry(command: "create-folder", commandArguments: input))
            guard case let .success(tokens) = LaunchNextCLI.tokenizeCommandLine(entry),
                  case let .success(arguments) = LaunchNextCLI.parseCreateFolderArguments(Array(tokens.dropFirst())) else {
                return XCTFail("Failed to parse history entry for \(name.debugDescription)")
            }
            XCTAssertEqual(tokens, ["create-folder"] + input)
            XCTAssertEqual(arguments["folderName"], name)
            XCTAssertEqual(arguments["dryRun"], "true")
        }
    }

    func testMultilineInputCannotCreateExtraHistoryEntries() {
        for separator in ["\n", "\r", "\r\n"] {
            XCTAssertNil(LaunchNextCLI.historyEntry(command: "search", commandArguments: ["a\(separator)list"]))
        }
    }
}
