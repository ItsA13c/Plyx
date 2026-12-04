/// Maps typed characters to Linux evdev key codes on a US keyboard layout.
enum CellWarpKeymap {
    /// `(keycode, needsShift)` for `ch`, or nil when a US keyboard can't type it.
    static func usKey(for ch: Character) -> (UInt16, Bool)? {
        if let lower = letters[ch] { return (lower, false) }
        if let lowerChar = ch.lowercased().first, ch.isUppercase, let code = letters[lowerChar] {
            return (code, true)
        }
        if let code = unshifted[ch] { return (code, false) }
        if let code = shifted[ch] { return (code, true) }
        return nil
    }

    private static let letters: [Character: UInt16] = [
        "q": 16, "w": 17, "e": 18, "r": 19, "t": 20, "y": 21, "u": 22, "i": 23, "o": 24, "p": 25,
        "a": 30, "s": 31, "d": 32, "f": 33, "g": 34, "h": 35, "j": 36, "k": 37, "l": 38,
        "z": 44, "x": 45, "c": 46, "v": 47, "b": 48, "n": 49, "m": 50,
    ]

    private static let unshifted: [Character: UInt16] = [
        "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
        "-": 12, "=": 13, "[": 26, "]": 27, ";": 39, "'": 40, "`": 41, "\\": 43,
        ",": 51, ".": 52, "/": 53, " ": 57,
    ]

    private static let shifted: [Character: UInt16] = [
        "!": 2, "@": 3, "#": 4, "$": 5, "%": 6, "^": 7, "&": 8, "*": 9, "(": 10, ")": 11,
        "_": 12, "+": 13, "{": 26, "}": 27, ":": 39, "\"": 40, "~": 41, "|": 43,
        "<": 51, ">": 52, "?": 53,
    ]
}
