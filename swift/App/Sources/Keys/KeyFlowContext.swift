import Foundation
import LocalAuthentication

/// One LocalAuthentication context for a whole key flow, so a flow that uses a
/// Touch ID key more than once asks once. The flow uses it from one task at a
/// time.
final class KeyFlowContext: @unchecked Sendable {
    private let context = LAContext()

    init(reason: String) {
        context.localizedReason = reason
    }

    func run<T: Sendable>(_ body: @Sendable (LAContext) async throws -> T) async throws -> T {
        try await body(context)
    }

    func invalidate() {
        context.invalidate()
    }
}
