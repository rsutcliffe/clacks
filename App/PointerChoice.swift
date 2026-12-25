import GameController
import UIKit

/// Touch or trackpad. Automatic follows the keyboard: a Magic Keyboard brings a trackpad with it.
enum PointerChoice: String, CaseIterable {
    case automatic, touch, trackpad

    /// The key of the older Touch or trackpad switch, so a choice already made stays. Nothing saved is automatic.
    private static let key = "usesTrackpad"

    static var saved: PointerChoice {
        (UserDefaults.standard.object(forKey: key) as? Bool).map { $0 ? .trackpad : .touch } ?? .automatic
    }

    static func save(_ choice: PointerChoice) {
        if choice == .automatic { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(choice == .trackpad, forKey: key) }
    }

    @MainActor func usesTrackpad(keyboard: Bool = GCKeyboard.coalesced != nil,
                                 phone: Bool = UIDevice.current.userInterfaceIdiom == .phone) -> Bool {
        switch self {
        case .automatic: keyboard || phone
        case .touch: false
        case .trackpad: true
        }
    }
}
