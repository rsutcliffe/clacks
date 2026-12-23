/// Mac key codes for the key positions an iPad reports (USB HID usages).
public enum MacKey {
    public static func code(hid: Int) -> UInt16? { table[hid] }

    public static let returnKey: UInt16 = 36, tab: UInt16 = 48, delete: UInt16 = 51, escape: UInt16 = 53, forwardDelete: UInt16 = 117
    public static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    public static let home: UInt16 = 115, end: UInt16 = 119, pageUp: UInt16 = 116, pageDown: UInt16 = 121
    public static let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    private static let table: [Int: UInt16] = {
        var t: [Int: UInt16] = [:]
        let letters: [UInt16] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (i, code) in letters.enumerated() { t[0x04 + i] = code }
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        for (i, code) in digits.enumerated() { t[0x1E + i] = code }
        // Return, Escape, Delete, Tab, Space, - = [ ] \ (and its non-US twin) ; ' ` , . / Caps Lock
        let middle: [UInt16] = [36, 53, 51, 48, 49, 27, 24, 33, 30, 42, 42, 41, 39, 50, 43, 47, 44, 57]
        for (i, code) in middle.enumerated() { t[0x28 + i] = code }
        for (i, code) in functionKeys.enumerated() { t[0x3A + i] = code }
        // Help/Insert, Home, Page Up, Forward Delete, End, Page Down, Right, Left, Down, Up
        for (i, code) in ([114, 115, 116, 117, 119, 121, 124, 123, 125, 126] as [UInt16]).enumerated() { t[0x49 + i] = code }
        // Keypad: Clear / * - + Enter 1-9 0 .
        for (i, code) in ([71, 75, 67, 78, 69, 76, 83, 84, 85, 86, 87, 88, 89, 91, 92, 82, 65] as [UInt16]).enumerated() { t[0x53 + i] = code }
        t[0x64] = 10            // the key beside left Shift on ISO keyboards
        for (i, code) in ([59, 56, 58, 55, 62, 60, 61, 54] as [UInt16]).enumerated() { t[0xE0 + i] = code }
        return t
    }()
}
