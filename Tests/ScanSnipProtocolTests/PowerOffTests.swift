import Testing
@testable import ScanSnipProtocol

/// Bytes from a capture of ScanSnap Home 4.2.0 setting an iX500's automatic power-off over Wi-Fi (2026-12-03).
@Suite struct PowerOffTests {
    @Test func commandsAreTheOnesHomeSent() {
        #expect(VENS.Command.getPowerOff == [0xE6, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x04])
        #expect(VENS.Command.setPowerOff == [0xE6, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00])
    }

    @Test func readsEachValueHomeWrote() {
        let seen: [([UInt8], Int?, VENS.PowerOff.Choice)] = [
            ([0x04, 0x1E, 0, 0], 60, .oneHour),
            ([0x08, 0x1E, 0, 0], 120, .twoHours),
            ([0x10, 0x1E, 0, 0], 240, .fourHours),
            ([0x20, 0x1E, 0, 0], 480, .eightHours),
            ([0xA0, 0x1E, 0, 0], nil, .never),
        ]
        for (bytes, minutes, choice) in seen {
            let value = VENS.PowerOff(data: bytes)
            #expect(value?.minutes == minutes)
            #expect(value?.isNever == (minutes == nil))
            #expect(value?.choice == choice)
        }
    }

    @Test func writesHomesBytesAndKeepsTheRest() {
        let fourHours = VENS.PowerOff(data: [0x10, 0x1E, 0, 0])
        #expect(fourHours?.writing(.oneHour) == [0x04, 0x1E, 0, 0])
        #expect(VENS.PowerOff(data: [0x20, 0x1E, 0, 0])?.writing(.never) == [0xA0, 0x1E, 0, 0])
        #expect(VENS.PowerOff(data: [0xA0, 0x1E, 0, 0])?.writing(.fourHours) == [0x10, 0x1E, 0, 0])
    }

    @Test func usbsTwoBytesReadTheSameWay() {
        let value = VENS.PowerOff(data: [0x10, 0x1E])
        #expect(value?.minutes == 240)
        #expect(value?.writing(.twoHours) == [0x08, 0x1E, 0, 0])
    }

    @Test func otherValuesHaveNoChoice() {
        #expect(VENS.PowerOff(data: [0x01, 0x1E, 0, 0])?.choice == nil)
        #expect(VENS.PowerOff(data: [0x01, 0x1E, 0, 0])?.minutes == 15)
        #expect(VENS.PowerOff(data: [0x10]) == nil)
    }
}
