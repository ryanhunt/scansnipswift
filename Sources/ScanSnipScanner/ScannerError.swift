import ScanSnipProtocol

/// Why talking to a scanner failed.
public enum ScannerError: Error, Sendable, Equatable {
    /// No answer within the time allowed (the operation is named).
    case timedOut(String)
    /// The scanner closed the connection. It does so, without an answer, to a command sent too long after
    /// its greeting and to control commands sent before registering.
    case connectionClosed(String)
    /// The network refused or dropped the connection. On iOS a refused local-network permission shows up here.
    case network(String)
    /// Discovery got no answer.
    case noAnswer
    /// The scanner the user chose did not answer (`ScannerDiscovery.locateSelected`). Others may have: none was used.
    /// Ask the user to turn it on or bring it back to this network, or to choose another scanner.
    case selectedScannerNotFound
    /// The saved record has no identity (`RememberedScanner.identity`), so no scanner can be matched to it for certain
    /// and nothing was contacted. Ask the user to choose the scanner again.
    case selectionUnverified
    /// The scanner is not a model this client can scan with yet (the announced model is given), or a saved one is of a
    /// model that is driven in none of the dialects asked for (`ScannerDiscovery.locateSelected`; its name is given).
    case unsupportedModel(String)
    /// No password was given and none can be derived from the scanner's name.
    case passwordRequired
    /// The scanner refused the registration.
    case registrationRefused(VENS.RegistrationStatus)
    /// A scan is already running on this `WiFiScanner`.
    case alreadyScanning
    /// Another client took the scanner while this one held it (notice `0x11`): its registration is gone. Standing
    /// by ends with this; register again (stand by again) once the other client has let go.
    case taken(by: VENS.Notice.Event.Taker)
    /// The iX1500's panel is not free (the state it showed: another host connected or pairing, a Scan-button client,
    /// or something else, such as `.other(0xD0)` while its user list or settings are open). Nothing was registered or
    /// scanned. `IX1500Scanner.scan(onPage:)` throws it; `standby()` reports `.waitingForPanel` and tries again instead.
    case panelBusy(SSNR.PanelState)
    /// No sheet was put in before the first-sheet timeout.
    case noSheet
    /// A jam, cover open, double feed or other paper problem.
    case paper(SCSISense)
    /// A scan-channel command failed (the command is named; the sense data, if it could be read).
    case commandFailed(String, SCSISense?)
    /// A scan-channel command answered with a status other than GOOD or CHECK CONDITION.
    case unexpectedStatus(String, UInt32)
    /// The scanner's bytes do not follow the wire format.
    case protocolError(VENSError)
    /// A USB diagnostic command or a Wi-Fi setup read answered with something other than what its layout allows
    /// (the command is named).
    case unexpectedReply(String)
    /// A Wi-Fi setup change was not made, before anything was written (the reason is given).
    case setupRefused(String)
    /// The scanner could not join the network it was given: `result` is the join's result code
    /// (`FujitsuUSB.NetworkSetup.joinFailedResult` for a wrong passphrase). The scanner saves the key it was given
    /// even so; `restored` says whether the network it had before was joined again.
    case networkJoinFailed(result: UInt32, restored: Bool)
}

/// Runs a wire-format call, turning its `VENSError` into `ScannerError.protocolError`.
func wire<T>(_ body: () throws(VENSError) -> T) throws -> T {
    do {
        return try body()
    } catch {
        throw ScannerError.protocolError(error)
    }
}
