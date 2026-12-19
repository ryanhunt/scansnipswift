import Foundation
@testable import ScanSnipTesting

/// How long a test lets the client wait for something `SimulatedScanner` will do: a sheet that is in the feeder, a
/// reply, an event. Generous, because only a wait that runs out costs its whole length. On GitHub's macOS runners
/// (three cores, every suite running at once) a few simulated round trips took over 300 ms, so a sheet the
/// simulator was about to load was reported as no sheet.
let patience: Duration = .seconds(10)

/// How long a scan waits for a sheet after the last one, where the wait running out is how the scan ends. Short
/// because it always runs out. Safe only where no sheet is still to come: `SimulatedScanner` (an iX100) shows each
/// sheet only after a few polls, so a test with more than one sheet gives `patience` and stops the scan itself once
/// the last page is in.
let endOfScanWait: Duration = .milliseconds(100)

/// How long a scan waits for a sheet in tests where none comes and the wait running out is the point.
let emptyFeederWait: Duration = .milliseconds(300)

/// How long `ScannerDiscovery.locate` tries a remembered address that never answers, where that wait running out is
/// the point (the search that follows is what is tested). Shorter than a real wait, safe because nothing is expected
/// to arrive in it. Where the simulator does answer, a test gives `patience`.
let silentAddressWait: Duration = .milliseconds(200)

/// Polls `condition` until it holds (true) or `patience` passes (false). Waits for an event, not for a fixed time.
func eventually(within limit: Duration = patience, _ condition: () async -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + limit
    while true {
        if await condition() { return true }
        if ContinuousClock.now >= deadline { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
}
