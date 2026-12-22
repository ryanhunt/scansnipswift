import Testing
@testable import ScansnipSupport

@Suite struct CommandWordsTests {
    @Test func anAddressAfterTheOptionsIsFound() {
        #expect(strayWords(in: ["--set", "4h", "192.0.2.50"]) == ["192.0.2.50"])
        #expect(strayWords(in: ["192.0.2.50"]) == ["192.0.2.50"])  // a second address
        #expect(strayWords(in: ["--trace", "192.0.2.50", "--out", "scans"]) == ["192.0.2.50"])
        #expect(strayWords(in: ["--out", "scans", "192.0.2.50", "192.0.2.51"]) == ["192.0.2.50", "192.0.2.51"])
    }

    @Test func theWordACommandReadsItselfIsNotAStray() {
        // `ix1500 scan <address>` and `usb rename <name>`: the word comes first or not at all.
        #expect(strayWords(in: ["192.0.2.50", "--out", "scans"], readsFirst: true).isEmpty)
        #expect(strayWords(in: ["192.0.2.50", "192.0.2.51"], readsFirst: true) == ["192.0.2.51"])
        #expect(strayWords(in: ["--out", "scans", "192.0.2.50"], readsFirst: true) == ["192.0.2.50"])
        #expect(strayWords(in: [], readsFirst: true).isEmpty)
    }

    @Test func optionsAndTheirValuesAreNot() {
        #expect(strayWords(in: []).isEmpty)
        #expect(strayWords(in: ["--out", "scans", "--trace", "--set", "4h", "--scan", "--port", "55265"]).isEmpty)
        // Values that could be taken for an address, for USB's Wi-Fi setup.
        #expect(strayWords(in: ["--fixed", "192.0.2.50", "--netmask", "255.255.255.0", "--gateway", "192.0.2.1",
                                "--other-subnet"]).isEmpty)
        #expect(strayWords(in: ["--out"]).isEmpty)  // the option itself reports the missing value
    }
}
