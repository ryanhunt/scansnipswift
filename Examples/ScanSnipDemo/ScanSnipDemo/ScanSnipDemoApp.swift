import ScanSnipProtocol
import SwiftUI

@main
struct ScanSnipDemoApp: App {
    @StateObject private var model = ScanModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .task {
                    if model.autoScan { model.scan() }
                    if model.autoStandby { model.standBy() }
                    if model.autoOwner { model.checkOwner() }
                    switch model.autoUSB {
                    case "info": model.usbInfo()
                    case "scan": model.usbScan()
                    case "standby": model.usbStandBy()
                    case "addPanelUser": model.usbAddPanelUser()
                    case "removePanelUser": model.usbRemovePanelUser()
                    default: break
                    }
                }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Scanner") {
                    TextField(model.addressPrompt, text: $model.host)
                        .keyboardType(.decimalPad)
                        .textContentType(.none)
                        .autocorrectionDisabled()
                    SecureField("Password (blank for the factory one)", text: $model.password)
                        .textContentType(.none)
                    Picker("Colour", selection: $model.colorMode) {
                        Text("Automatic").tag(VENS.IX100ScanParameters.ColorMode.automatic)
                        Text("Colour").tag(VENS.IX100ScanParameters.ColorMode.color)
                        Text("Grey").tag(VENS.IX100ScanParameters.ColorMode.gray)
                        Text("Black and white").tag(VENS.IX100ScanParameters.ColorMode.blackAndWhite)
                    }
                    Picker("iX500 resolution (the iX1500 uses 300)", selection: $model.wiFiResolution) {
                        ForEach([150, 200, 300, 600], id: \.self) { Text("\($0) dpi").tag($0) }
                    }
                    Toggle("Remove blank pages", isOn: $model.removeBlankPages)
                    if model.standingBy {
                        Button("Stop waiting for the button", role: .destructive) { model.stop() }
                    } else if model.busy {
                        Button("Stop", role: .destructive) { model.stop() }
                    } else {
                        Button("Scan") { model.scan() }
                        Button("Scan with the scanner's button") { model.standBy() }
                        Button("Search the network") { model.search() }
                        Button("Scanner info") { model.readInfo() }
                        Button("Who has the scanner?") { model.checkOwner() }
                        if model.saved != .missing {
                            Button("Forget the saved scanner", role: .destructive) { model.forgetScanner() }
                        }
                    }
                }
                if model.hasUSBDriver {
                    Section {
                        Picker("Colour", selection: $model.usbColorMode) {
                            ForEach(ScanModel.USBColorMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Picker("Resolution", selection: $model.usbResolution) {
                            ForEach([150, 200, 300, 600], id: \.self) { Text("\($0) dpi").tag($0) }
                        }
                        if model.standingBy {
                            Button("Stop standing by", role: .destructive) { model.stop() }
                        } else if model.busy {
                            Button("Stop after this sheet") { model.usbStop() }
                        } else {
                            Button("Scan over USB") { model.usbScan() }
                            Button("Scan with the Scan button or panel over USB") { model.usbStandBy() }
                            Button("Scanner info over USB") { model.usbInfo() }
                            Button("Add this device to the iX1500's panel") { model.usbAddPanelUser() }
                            Button("Remove this device from the iX1500's panel", role: .destructive) {
                                model.usbRemovePanelUser()
                            }
                        }
                    } header: {
                        Text("USB")
                    } footer: {
                        Text("Connect the scanner with a USB cable and turn on the driver in Settings > General > Drivers. "
                             + "On an iX1500, add this device to the panel once, choose it there, then stand by and tap "
                             + "Scan on its tile.")
                    }
                }
                if !model.pages.isEmpty {
                    Section("Pages") {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(model.pages) { page in
                                    VStack {
                                        if let image = page.image {
                                            Image(uiImage: image).resizable().scaledToFit().frame(height: 160)
                                        }
                                        Text("\(page.index + 1): \(page.byteCount / 1024) KB").font(.caption)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("Log") {
                    ForEach(Array(model.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("ScanSnip Demo")
        }
    }
}
