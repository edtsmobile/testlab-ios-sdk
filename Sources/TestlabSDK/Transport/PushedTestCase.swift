import Foundation

/// A test case the **desktop** started, pushed to this device for an explicit Accept or Decline
/// (FR-012a).
///
/// Not a `Model/` entity: `data-model.md` fixes the five device entities the SDK *records*, and
/// this is none of them — it is a transport payload the SDK receives, holds while a case is
/// running, and never stores. It lives beside `PairingPayload` for the same reason.
struct PushedTestCase: Equatable {

    /// The desktop's id for the case. Echoed back in `test_case_response` so a reply can be matched
    /// to its push even if two arrive close together.
    let testCaseId: String
    /// The desktop's session this case belongs to. Carried but unused here — attributing records to
    /// a session is ios-016's, and the desktop already knows which case it pushed.
    let sessionId: String?
    /// What the tester is being asked to run, e.g. `TC-042: Checkout Flow`.
    let title: String
    /// What the case is watching, shown under the title and again in the expanded banner
    /// (FR-012b). May be empty — a case with no listed constraints is still a case.
    let constraints: [String]

    init(testCaseId: String, sessionId: String? = nil, title: String, constraints: [String] = []) {
        self.testCaseId = testCaseId
        self.sessionId = sessionId
        self.title = title
        self.constraints = constraints
    }

    /// Parses a `test_case_push` frame's fields.
    ///
    /// Returns `nil` when the frame cannot be acted on — no id to reply about, or no title to show.
    /// An unusable push is **ignored, never surfaced**: a prompt reading "Accept?" with nothing
    /// named is worse than no prompt, and the contract's rule for anything unreadable is discard
    /// rather than error (FR-000d).
    static func parse(_ object: [String: Any]) -> PushedTestCase? {
        guard let testCaseId = object["test_case_id"] as? String, !testCaseId.isEmpty,
              let title = object["title"] as? String, !title.isEmpty
        else { return nil }

        return PushedTestCase(
            testCaseId: testCaseId,
            sessionId: object["session_id"] as? String,
            title: title,
            // Non-string entries are dropped rather than rendered as "1" or "<null>" — the list is
            // read by a human deciding whether to accept.
            constraints: (object["constraints"] as? [Any] ?? []).compactMap { $0 as? String }
        )
    }
}
