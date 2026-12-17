import AppKit

@main
@MainActor
struct DockRecoveryTests {
    typealias Failure = AXWindowAccess.ReadFailure

    static func main() throws {
        for status: AXError in [.cannotComplete, .failure] {
            let transient = Failure(attribute: "AXWindows", status: status)
            precondition(transient.retry(finalPass: false))
            precondition(!transient.retry(finalPass: true))
        }
        for status: AXError in [.apiDisabled, .invalidUIElement, .attributeUnsupported, .noValue] {
            let permanent = Failure(attribute: "AXWindows", status: status)
            precondition(!permanent.retry(finalPass: false))
        }
        func lookup(_ ids: [Int], numbered: Bool) throws -> Int? {
            try AXWindowAccess.uniqueMatch(in: ids, id: 7, hasWindowNumbers: numbered) { id, expected in
                expected == nil || expected == id
            }
        }
        let exact = try lookup([6, 7], numbered: true)
        let gone = try lookup([6], numbered: true)
        let empty = try lookup([], numbered: false)
        let ambiguous = try lookup([6, 7], numbered: false)
        let unique = try lookup([7], numbered: false)
        precondition(exact == 7 && gone == nil && empty == nil && ambiguous == nil && unique == 7)
        func uncertain(_ id: Int, _: Int?) throws(Failure) -> Bool {
            if id == 7 { throw Failure(attribute: "AXSize", status: .cannotComplete) }
            return true
        }
        do {
            _ = try AXWindowAccess.uniqueMatch(in: [6, 7], id: 7, hasWindowNumbers: false, matches: uncertain)
            preconditionFailure("a failed read must not turn a partial match into a unique one")
        } catch {
            precondition(error.retry(finalPass: false) && error.attribute == "AXSize")
        }
    }
}
