import Foundation

/// Supplies the User Action a record should be attributed to.
///
/// FR-039a: a record is attributed to the action current **at the moment the record starts**,
/// not the most recent action when it completes. `quickstart.md` Scenario 3 step 5 calls this
/// "the attribution rule most likely to be implemented backwards", and `data-model.md` agrees:
/// attributing at completion time misfiles every response that outlives the next tap.
///
/// The seam exists so that rule is enforced by *when this is called* — once, at start — rather
/// than by every capture path remembering to. ios-006 provides the real implementation; until
/// then `currentActionId` is `nil`, which is a legitimate value meaning "Unattributed"
/// (FR-039c), never a dropped record.
protocol ActionAttributionSource: AnyObject {

    /// The action in effect right now. Read exactly once per record, at its start.
    var currentActionId: UUID? { get }
}
