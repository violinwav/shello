// The names tmux lists, and the names they stand for (docs/spec/STACK.md section 7.6). They come
// from a server that Shello does not control, so these functions read any text without trapping, in
// time proportional to it. Fuzz/TmuxOutput fuzzes them.
//
// This file uses the standard library only, so that the fuzz target builds it with the swift.org
// toolchain on Linux as it is (Fuzz/README.md).

/// A session's or a window's name as tmux lists it, and what it stands for.
///
/// From 3.2 on, tmux keeps a session's name, as it has long kept a window's, with what it would not
/// print escaped, as `vis(3)` writes it with `VIS_OCTAL | VIS_CSTYLE | VIS_TAB | VIS_NL`: a backslash
/// as `\\`, a tab as `\t`, a line break as `\n`, other control characters, and from 3.7 other
/// invisible ones too, in octal, as `\033`. A name given to `new-session -s` is escaped again, so
/// naming a session that tmux lists needs the name it stands for, unescaped. tmux also reads that
/// name as a format, from 2.7 on: each `#` has to be written twice, or `#(…)` in it would run a
/// command and `#{…}` would be replaced.
///
/// Not every version escapes this way: tmux 3.4 also writes a `$` before a letter or a `{` as
/// `\\$`, so that `$HOME` is listed as `\\$HOME`, and its name reads back as `\$HOME`. Whoever
/// names a session from a listed name checks what tmux lists for it then.
public enum TmuxName {
    /// The bytes that the listed name `listed` stands for, or nil if it has an escape that `vis(3)`
    /// would not write, such as a lone backslash at its end.
    public static func unescaped(_ listed: String) -> [UInt8]? {
        let bytes = Array(listed.utf8)
        var name: [UInt8] = []
        name.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            guard byte == UInt8(ascii: "\\") else {
                name.append(byte)
                index += 1
                continue
            }
            guard index + 1 < bytes.count else { return nil }
            let next = bytes[index + 1]
            if index + 3 < bytes.count, let octal = octalByte(bytes[(index + 1)...(index + 3)]) {
                name.append(octal)
                index += 4
                continue
            }
            switch next {
            case UInt8(ascii: "\\"): name.append(next)
            case UInt8(ascii: "n"): name.append(0x0A)
            case UInt8(ascii: "t"): name.append(0x09)
            case UInt8(ascii: "r"): name.append(0x0D)
            case UInt8(ascii: "a"): name.append(0x07)
            case UInt8(ascii: "b"): name.append(0x08)
            case UInt8(ascii: "v"): name.append(0x0B)
            case UInt8(ascii: "f"): name.append(0x0C)
            case UInt8(ascii: "s"): name.append(UInt8(ascii: " "))
            case UInt8(ascii: "0"): name.append(0x00)
            default: return nil
            }
            index += 2
        }
        return name
    }

    /// The text that `new-session -s` and `rename-session` take for the name `listed` stands for,
    /// so that tmux names a session exactly that: unescaped, then as `argument(for:)` writes it. Nil
    /// when the name cannot be passed on safely: an escape `vis(3)` would not write, text that is not
    /// UTF-8, or a control character, such as a line break, which some shells do not take between
    /// quotes.
    public static func argument(forListed listed: String) -> String? {
        guard let bytes = unescaped(listed), let name = String(validating: bytes, as: UTF8.self) else { return nil }
        return argument(for: name)
    }

    /// The text that tmux takes as one argument for the name `name`, as the user typed it or a listed
    /// name stands for, so that tmux names a session or a window exactly that: each `#` written twice,
    /// as tmux reads the text as a format, and a `;` at its end written `\;`. tmux ends a command at
    /// an argument that ends in `;`, and keeps the rest of it, unless a backslash comes before the
    /// `;`, which it then drops: `x;` would name a window `x` and start another command. Nil for an
    /// empty name, and for one with a control character, such as a line break, which some shells do
    /// not take between quotes, and which tmux 3.7 refuses in a session's name.
    public static func argument(for name: String) -> String? {
        guard !name.isEmpty, !name.unicodeScalars.contains(where: isControl) else { return nil }
        var argument = ""
        for scalar in name.unicodeScalars {
            // By Unicode scalar, as tmux reads bytes: a `#` that a combining mark follows is one
            // character of Swift's.
            if scalar == "#" { argument.unicodeScalars.append("#") }
            argument.unicodeScalars.append(scalar)
        }
        if argument.unicodeScalars.last == ";" {
            let last = argument.unicodeScalars.index(before: argument.unicodeScalars.endIndex)
            argument.unicodeScalars.insert("\\", at: last)
        }
        return argument
    }

    /// A C0 or C1 control character, or DEL.
    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// The byte three octal digits write, as `vis(3)` writes one: `\033`. Nil for other text, and
    /// for a number above 255.
    private static func octalByte(_ digits: ArraySlice<UInt8>) -> UInt8? {
        var value = 0
        for digit in digits {
            guard (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(digit) else { return nil }
            value = value * 8 + Int(digit - UInt8(ascii: "0"))
        }
        return value <= 255 ? UInt8(value) : nil
    }
}
