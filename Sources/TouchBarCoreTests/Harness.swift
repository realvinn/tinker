import Foundation

var testFailures = 0

func expect(_ condition: Bool, _ name: String, _ detail: String = "") {
    if condition {
        print("  ok   - \(name)")
    } else {
        testFailures += 1
        let suffix = detail.isEmpty ? "" : " (\(detail))"
        print("  FAIL - \(name)\(suffix)")
    }
}

func suite(_ name: String) {
    print("\n\(name)")
}

func testSummaryAndExit() -> Never {
    if testFailures == 0 {
        print("\nAll tests passed")
        exit(0)
    }
    print("\n\(testFailures) test(s) failed")
    exit(1)
}
