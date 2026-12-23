/// X11 key names, which is how VNC describes keys.
public enum Keysym {
    public static let backspace: UInt32 = 0xFF08, tab: UInt32 = 0xFF09, returnKey: UInt32 = 0xFF0D, escape: UInt32 = 0xFF1B
    public static let home: UInt32 = 0xFF50, left: UInt32 = 0xFF51, up: UInt32 = 0xFF52, right: UInt32 = 0xFF53, down: UInt32 = 0xFF54
    public static let pageUp: UInt32 = 0xFF55, pageDown: UInt32 = 0xFF56, end: UInt32 = 0xFF57, forwardDelete: UInt32 = 0xFFFF
    public static let capsLock: UInt32 = 0xFFE5, shift: UInt32 = 0xFFE1, control: UInt32 = 0xFFE3
    /// Screen Sharing reads Alt as Command and Meta as Option.
    public static let command: UInt32 = 0xFFE9, option: UInt32 = 0xFFE7

    public static func function(_ number: Int) -> UInt32 { 0xFFBE + UInt32(number - 1) }

    public static func character(_ scalar: Unicode.Scalar) -> UInt32 {
        switch scalar.value {
        case 0x0A, 0x0D: returnKey
        case 0x09: tab
        case 0x08, 0x7F: backspace
        case 0x20...0x7E, 0xA0...0xFF: scalar.value
        default: 0x0100_0000 | scalar.value
        }
    }
}
