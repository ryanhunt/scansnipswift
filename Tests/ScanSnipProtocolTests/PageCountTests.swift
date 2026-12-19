import Testing
@testable import ScanSnipProtocol

/// `READ COUNT` over USB: the request ScanSnap Home sends, and its answer (a little-endian u32 total, then the roller
/// set as two little-endian 24-bit counts).
struct PageCountTests {
    @Test func requestIsHomesSixteenBytes() {
        // "READ COUNT" is 10 characters, padded with six spaces.
        #expect(FujitsuUSB.PageCount.request == [0x52, 0x45, 0x41, 0x44, 0x20, 0x43, 0x4F, 0x55, 0x4E, 0x54,
                                                  0x20, 0x20, 0x20, 0x20, 0x20, 0x20])
        #expect(FujitsuUSB.PageCount.replyLength == 16)
    }

    /// The iX500's answer to ScanSnap Home (2026-12-03): `5b 0d 00 00`, `5b 0d 00`, `5b 0d 00`, then bytes left from an
    /// earlier reply. 0x0D5B is 3419, the same as `D9` over Wi-Fi.
    @Test func readsTheIX500sAnswer() throws {
        let count = try #require(FujitsuUSB.PageCount(data: [0x5B, 0x0D, 0x00, 0x00, 0x5B, 0x0D, 0x00, 0x5B, 0x0D, 0x00,
                                                            0x4A, 0x49, 0x54, 0x53, 0x55, 0x20]))
        #expect(count.total == 3419)
        #expect(count.rollerSet == [3419, 3419])
    }

    /// The roller counts are 24 bits each and read little-endian; the total keeps all four bytes. Here a total of
    /// 0x01020304 = 16909060 after a roller reset: 0x000102 = 258 and 0x030201 = 197121.
    @Test func readsEachFieldLittleEndian() throws {
        let count = try #require(FujitsuUSB.PageCount(data: [0x04, 0x03, 0x02, 0x01, 0x02, 0x01, 0x00, 0x01, 0x02, 0x03]))
        #expect(count.total == 16_909_060)
        #expect(count.rollerSet == [258, 197_121])
    }

    @Test func aShortAnswerIsNotACount() {
        #expect(FujitsuUSB.PageCount(data: [0x5B, 0x0D, 0x00, 0x00, 0x5B, 0x0D, 0x00, 0x5B, 0x0D]) == nil)
        #expect(FujitsuUSB.PageCount(data: []) == nil)
    }
}
