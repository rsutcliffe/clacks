import LocalAuthentication

/// Is this the device's owner? Face ID, Touch ID or the passcode.
enum Owner {
    static func confirm(_ reason: String) async -> Bool {
        do { return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) }
        catch LAError.passcodeNotSet { return true }        // nothing to check against
        catch { return false }
    }
}
