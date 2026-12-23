import Foundation

public enum RFBError: Error, Equatable, LocalizedError {
    case closed
    case notVNC
    case unreachable(String)
    case timedOut
    case loginRefused(String?)
    case needsUsername
    case unsupportedLogin([UInt8])
    case credentialTooLong
    case badData(String)

    public var errorDescription: String? {
        switch self {
        case .closed: "The Mac closed the connection."
        case .notVNC: "Something answered at that address, but it is not Screen Sharing."
        case .unreachable(let why): "The Mac could not be reached. \(why)"
        case .timedOut: "The Mac did not answer in time."
        case .loginRefused(let why?) where !why.isEmpty: "The Mac refused the sign-in: \(why)"
        case .loginRefused: "The Mac refused the sign-in. Check the user name and password."
        case .needsUsername: "This Mac asks for a user name as well as a password."
        case .unsupportedLogin: "This computer only offers sign-in methods that the app does not support."
        case .credentialTooLong: "The user name or password is longer than Screen Sharing allows (63 bytes)."
        case .badData(let what): "The Mac sent something the app could not read (\(what))."
        }
    }

    /// Asking again with other details could help. Anything else is worth retrying as it is.
    public var isSignInProblem: Bool {
        switch self {
        case .loginRefused, .needsUsername, .credentialTooLong: true
        default: false
        }
    }
}
