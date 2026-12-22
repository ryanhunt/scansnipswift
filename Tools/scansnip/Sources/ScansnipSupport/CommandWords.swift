/// The options of `scansnip` that take a value, the word after them. Any other `--option` is a switch.
public let valueOptions: Set<String> = [
    "--backup", "--bytes", "--certificate", "--color", "--dpi", "--dump", "--fixed", "--gateway", "--icon", "--identity",
    "--join", "--location", "--model", "--name", "--netmask", "--next-sheet", "--out", "--pair", "--paired", "--paper",
    "--password", "--port", "--profile", "--resolution", "--set", "--sheets", "--tile-color", "--tile-mode", "--tile-name",
    "--tile-quality", "--tile-sides", "--transport",
]

/// The words in `arguments` that are neither an option nor an option's value, such as a scanner's address given after the
/// options: `power-off --set 4h 192.0.2.50`. No command reads one there, and ignoring an address means using another
/// scanner than the one the user named. `readsFirst`: the command reads the first word itself, when that is no option.
public func strayWords(in arguments: [String], readsFirst: Bool = false) -> [String] {
    var strays: [String] = []
    var rest = arguments[...]
    if readsFirst, rest.first?.hasPrefix("--") == false { rest.removeFirst() }
    while let word = rest.popFirst() {
        if valueOptions.contains(word) {
            _ = rest.popFirst()
        } else if !word.hasPrefix("--") {
            strays.append(word)
        }
    }
    return strays
}
