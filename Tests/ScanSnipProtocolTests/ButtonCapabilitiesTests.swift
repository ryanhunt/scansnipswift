import Testing
import ScanSnipProtocol

@Test(arguments: ScanSnapModel.all)
func exactButtonPaths(_ model: ScanSnapModel) {
    for transport in ScanSnapModel.ScanTransport.allCases {
        let paths = model.buttonCapabilities(over: transport)
        let physical: [ScanSnapModel] = [.iX100, .iX110, .iX500]
        let panels: [ScanSnapModel] = [.iX1500, .iX1600]
        let mobile = transport == .ssnr && panels.contains(model)
        let button = transport == .vens && physical.contains(model)
        let direct = transport == .usb || mobile || button || (transport == .ix2500HTTPS && model == .iX2500)
        #expect((paths.directScan != .unsupported) == direct)
        #expect((paths.temporaryMobileScreen != .unsupported) == mobile)
        #expect((paths.savedPanelUser != .unsupported) == (mobile || (transport == .usb && panels.contains(model))))
        #expect(paths.existingPanelTile == (model == .iX1500 && transport == .usb ? .verified : .unsupported))
        let usbButton = transport == .usb && !panels.contains(model) && model != .iX2500
        #expect((paths.physicalButton != .unsupported) == (button || usbButton))
        if !ScanSnapModel.checked.contains(model) {
            #expect(![paths.directScan, paths.temporaryMobileScreen, paths.physicalButton, paths.savedPanelUser].contains(.verified))
        }
    }
    if model == .iX100 { #expect(model.buttonCapabilities(over: .usb).physicalButton == .experimental) }
}
