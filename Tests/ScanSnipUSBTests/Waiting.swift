import Foundation

/// How long a test lets the client wait for something the simulator will do: a sheet it is about to load, a held
/// reply, an event. Generous, because only a wait that runs out costs its whole length. On GitHub's macOS runners
/// (three cores, every suite running at once) simulated round trips took over 300 ms. The same as
/// `ScanSnipScannerTests/Waiting.swift`, which this target cannot import.
let patience: Duration = .seconds(10)

/// How long a scan waits for a sheet in tests where none comes and the wait running out is the point (an empty
/// feeder, a scan that must end because the feeder is empty). Short because the wait always runs out; safe because
/// nothing is expected to arrive in it.
let emptyFeederWait: Duration = .milliseconds(300)

/// How long a scan waits for a sheet after the last one, where the wait running out is how the scan ends. Short
/// because it always runs out. Safe only where no sheet is still to come: a test with more sheets than one on a
/// simulator that loads each after a few polls gives `patience` and stops the scan itself.
let endOfScanWait: Duration = .milliseconds(50)

/// Polls `condition` until it holds (true) or `limit` passes (false). Waits for an event, not for a fixed time.
func eventually(within limit: Duration = patience, _ condition: () async -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + limit
    while true {
        if await condition() { return true }
        if ContinuousClock.now >= deadline { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
}
