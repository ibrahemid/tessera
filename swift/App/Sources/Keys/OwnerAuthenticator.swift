import Foundation
import LocalAuthentication

/// Asks for the Mac's owner with Touch ID or the login password, with a new
/// context for every request. A Mac with no login password has no owner to
/// ask, so the request passes.
struct LAOwnerAuthenticator: OwnerAuthenticating {
    func authenticate(reason: String) async throws {
        let context = LAContext()
        do {
            _ = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            guard let la = error as? LAError, la.code == .passcodeNotSet else { throw error }
        }
    }
}
