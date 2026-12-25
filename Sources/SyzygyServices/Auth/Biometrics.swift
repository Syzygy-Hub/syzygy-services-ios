import Foundation
#if os(iOS) || os(macOS) || os(visionOS)
import LocalAuthentication
#endif

/// The biometric prompt used by `SyzygyAuthProvider`.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public protocol BiometricAuthenticator: Sendable {
    /// Whether biometrics are available and enrolled.
    func isAvailable() -> Bool
    /// Shows the prompt. Returns `false` on cancellation, failure or error.
    func authenticate(reason: String) async -> Bool
}

/// Face ID / Touch ID through `LAContext`. Always unavailable on tvOS and watchOS.
///
/// Face ID needs `NSFaceIDUsageDescription` in the app's Info.plist. Without it `isAvailable()`
/// is `false` on a Face ID device, because showing the prompt would terminate the app.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public struct LocalBiometricAuthenticator: BiometricAuthenticator {

    public init() {}

    public func isAvailable() -> Bool {
#if os(iOS) || os(macOS) || os(visionOS)
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return false
        }
#if os(iOS)
        if context.biometryType == .faceID,
           Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") == nil {
            return false
        }
#endif
        return true
#else
        return false
#endif
    }

    public func authenticate(reason: String) async -> Bool {
#if os(iOS) || os(macOS) || os(visionOS)
        // An empty reason raises an exception in LocalAuthentication.
        guard !reason.isEmpty, isAvailable() else { return false }
        // Used for this one evaluation only; the callback keeps it alive until then.
        nonisolated(unsafe) let context = LAContext()
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
                context.invalidate()
            }
        }
#else
        return false
#endif
    }
}
