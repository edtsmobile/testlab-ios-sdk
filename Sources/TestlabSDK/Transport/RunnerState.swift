import Foundation

/// What the desktop's test plan runner is doing, from its `runner_state` frame (ios-128, Android
/// `fc80076`).
///
/// Pushed when a run starts, stops or advances, and on pairing if one is running. It is what lets
/// the New Bug Report link a bug to the plan and one of its cases. Only the desktop runs tests;
/// this is a read-only mirror of its runner, and the device never changes it.
struct RunnerState: Equatable {

    struct TestPlan: Equatable {
        let id: String
        let name: String
    }

    struct TestCase: Equatable {
        let id: String
        let title: String
    }

    let isRunning: Bool
    let testPlan: TestPlan?
    let testCases: [TestCase]
    let activeTestCaseId: String?

    init(isRunning: Bool, testPlan: TestPlan? = nil, testCases: [TestCase] = [], activeTestCaseId: String? = nil) {
        self.isRunning = isRunning
        self.testPlan = testPlan
        self.testCases = testCases
        self.activeTestCaseId = activeTestCaseId
    }

    static let idle = RunnerState(isRunning: false)

    /// Read leniently, as Android's decoder is: every field has a default, and a test case without
    /// an id is dropped rather than failing the frame.
    static func parse(_ object: [String: Any]) -> RunnerState {
        let plan = (object["test_plan"] as? [String: Any]).flatMap { plan -> TestPlan? in
            guard let id = plan["id"] as? String else { return nil }
            return TestPlan(id: id, name: plan["name"] as? String ?? id)
        }
        let cases = (object["test_cases"] as? [[String: Any]] ?? []).compactMap { entry -> TestCase? in
            guard let id = entry["id"] as? String else { return nil }
            return TestCase(id: id, title: entry["title"] as? String ?? id)
        }
        return RunnerState(
            isRunning: object["is_running"] as? Bool ?? false,
            testPlan: plan,
            testCases: cases,
            activeTestCaseId: object["active_test_case_id"] as? String
        )
    }
}
