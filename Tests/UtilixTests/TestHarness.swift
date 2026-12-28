import Foundation

// MARK: - Minimal Test Harness
// XCTest is unavailable without a full Xcode install, so the suite runs as a
// plain executable (`swift run utilix-tests`) using this tiny assertion API.
// Semantics mirror XCTest: a failed expectation marks the test failed but
// execution continues; `unwrap` aborts the current test like XCTUnwrap.

enum T {
    private(set) static var passed = 0
    private(set) static var failed = 0
    private(set) static var failures: [String] = []
    private static var currentTest = ""
    private static var currentTestFailed = false

    struct UnwrapError: Error {}

    static func run(_ name: String, _ body: () throws -> Void) {
        currentTest = name
        currentTestFailed = false
        do {
            try body()
        } catch is UnwrapError {
            // failure already recorded by unwrap()
        } catch {
            record("unexpected error: \(error)")
        }
        if currentTestFailed {
            failed += 1
            print("✗ \(name)")
        } else {
            passed += 1
            print("✓ \(name)")
        }
    }

    private static func record(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        currentTestFailed = true
        failures.append("\(currentTest): \(message)  [\(URL(fileURLWithPath: "\(file)").lastPathComponent):\(line)]")
    }

    static func expect(_ condition: Bool, _ message: String = "expected condition to be true",
                       file: StaticString = #filePath, line: UInt = #line) {
        if !condition { record(message, file: file, line: line) }
    }

    static func expectFalse(_ condition: Bool, _ message: String = "expected condition to be false",
                            file: StaticString = #filePath, line: UInt = #line) {
        if condition { record(message, file: file, line: line) }
    }

    static func expectEqual<V: Equatable>(_ actual: V, _ expected: V, _ message: String = "",
                                          file: StaticString = #filePath, line: UInt = #line) {
        if actual != expected {
            record("\(message.isEmpty ? "" : message + ", ")\"\(actual)\" != \"\(expected)\"", file: file, line: line)
        }
    }

    static func expectNotEqual<V: Equatable>(_ actual: V, _ notExpected: V, _ message: String = "",
                                             file: StaticString = #filePath, line: UInt = #line) {
        if actual == notExpected {
            record("\(message.isEmpty ? "" : message + ", ")both were \"\(actual)\"", file: file, line: line)
        }
    }

    static func expectClose(_ actual: Double, _ expected: Double, accuracy: Double, _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
        if abs(actual - expected) > accuracy {
            record("\(message.isEmpty ? "" : message + ", ")\(actual) not within \(accuracy) of \(expected)", file: file, line: line)
        }
    }

    static func expectNil<V>(_ value: V?, _ message: String = "expected nil",
                             file: StaticString = #filePath, line: UInt = #line) {
        if let value { record("\(message), got \(value)", file: file, line: line) }
    }

    static func unwrap<V>(_ value: V?, _ message: String = "unexpected nil",
                          file: StaticString = #filePath, line: UInt = #line) throws -> V {
        guard let value else {
            record(message, file: file, line: line)
            throw UnwrapError()
        }
        return value
    }

    static func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        record(message, file: file, line: line)
    }

    static func summarizeAndExit() -> Never {
        print("")
        if failures.isEmpty {
            print("All \(passed) tests passed.")
            exit(0)
        } else {
            print("FAILURES (\(failed) of \(passed + failed)):")
            for failure in failures {
                print("  • \(failure)")
            }
            exit(1)
        }
    }
}
