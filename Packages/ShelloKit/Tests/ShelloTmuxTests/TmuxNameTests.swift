import Testing

@testable import ShelloTmux

/// The names tmux lists and the names they stand for (`TmuxName`): tmux from 3.2 on lists a name
/// with what it would not print escaped as `vis(3)` writes it, and reads a name it is given as a
/// format, so a name goes back to it unescaped, each `#` doubled, and never with a control character.
struct TmuxNameTests {
    @Test(arguments: [
        ("main", "main"), (#"a\\b c"#, #"a\b c"#), (#"tab\there"#, "tab\there"), (#"line\nbreak"#, "line\nbreak"),
        (#"esc\033[0m"#, "esc\u{1B}[0m"), (#"\001\177"#, "\u{01}\u{7F}"), (#"z\303\274rich"#, "zürich"),
        ("it's \"q\"; $(id)", "it's \"q\"; $(id)"), (#"\s\a\b\v\f\r"#, " \u{07}\u{08}\u{0B}\u{0C}\r"), ("", ""),
        // tmux 3.4 lists `$HOME` as `\\$HOME`: it reads back as `\$HOME` (TmuxName).
        (#"\\$HOME"#, #"\$HOME"#),
    ])
    func unescapesWhatVisWrote(_ listed: String, name: String) {
        #expect(TmuxName.unescaped(listed) == Array(name.utf8))
    }

    /// A backslash that `vis(3)` would never write alone: at the end, or before a letter that is no
    /// escape of its, or before octal digits for a number above 255.
    @Test(arguments: [#"end\"#, #"\q"#, #"\8"#, #"\400"#, #"a\x41"#])
    func refusesAnEscapeVisWouldNotWrite(_ listed: String) {
        #expect(TmuxName.unescaped(listed) == nil)
        #expect(TmuxName.argument(forListed: listed) == nil)
    }

    /// tmux reads a name as a format from 2.7 on: `#(…)` would run a command, `#{…}` would be
    /// replaced, so every `#` is doubled. Quotes, `;` and `$()` go as they are: the shell quoting
    /// keeps them from the shell (`Tmux.shellQuoted(_:)`).
    @Test(arguments: [
        ("main", "main"), ("x#(touch /tmp/pwned)y", "x##(touch /tmp/pwned)y"), ("#{session_id}", "##{session_id}"),
        ("##", "####"), (#"a\\b c"#, #"a\b c"#), ("it's \"q\"; $(id) zürich", "it's \"q\"; $(id) zürich"),
        // A `#` that a combining mark follows is one character of Swift's, and still a `#` to tmux.
        ("#\u{301}(id)", "##\u{301}(id)"),
    ])
    func argumentDoublesEachHash(_ listed: String, argument: String) {
        #expect(TmuxName.argument(forListed: listed) == argument)
    }

    /// A control character, such as a line break, never goes to a shell, nor text that is not UTF-8.
    @Test(arguments: [#"tab\there"#, #"line\nbreak"#, #"esc\033"#, #"del\177"#, #"c1\302\233"#, #"bad\377utf8"#])
    func refusesANameWithAControlCharacterOrThatIsNotUTF8(_ listed: String) {
        #expect(TmuxName.unescaped(listed) != nil)
        #expect(TmuxName.argument(forListed: listed) == nil)
    }

    /// tmux ends a command at an argument that ends in `;`, and keeps a `;` that a backslash comes
    /// before, dropping the backslash: a name ending in `;` goes with a backslash before it, which
    /// the test servers' tmux 3.4 and 3.7c read back as the name (TmuxActionIntegrationTests).
    @Test(arguments: [
        ("x;", #"x\;"#), (";", #"\;"#), (#"a\;"#, #"a\\;"#), ("x;y", "x;y"), ("#;", #"##\;"#),
        ("x;;", #"x;\;"#),
    ])
    func semicolonAtTheEndKeepsTheCommandWhole(_ name: String, argument: String) {
        #expect(TmuxName.argument(for: name) == argument)
    }

    @Test func emptyNameIsNoArgument() {
        #expect(TmuxName.argument(for: "") == nil)
        #expect(TmuxName.argument(forListed: "") == nil)
    }
}
