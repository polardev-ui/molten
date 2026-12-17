import AppKit
import SwiftUI

/// Technical settings most people never need.
struct AdvancedView: View {
    @EnvironmentObject var runner: VMRunner
    @Binding var vm: VMConfig
    @State private var parsed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Group {
                Card(title: "Hardware") {
                    Toggle("Windows install disc connected", isOn: Binding(get: { !vm.setupDone }, set: { vm.setupDone = !$0 }))
                    Toggle("TPM 2.0 security chip", isOn: $vm.tpm).disabled(!vm.isBlank)
                    Toggle("VirtIO keyboard and mouse (needs the vioinput driver in Windows)", isOn: $vm.useVirtioInput)
                    Toggle("VirtIO GPU only (tools installed — uncheck for Windows Recovery)", isOn: $vm.toolsDone)
                    if !vm.isBlank {
                        Text("The security chip can\u{2019}t be changed after Windows is installed, because Windows may lock its disk to it.")
                            .font(.callout).foregroundStyle(Theme.secondary)
                    }
                }
                Card(title: "Files") {
                    path("Disk", $vm.diskPath, editable: false)
                    path("Firmware settings", $vm.varsPath, editable: false)
                    path("Windows file", $vm.isoPath)
                    path("Tools disc", $vm.virtioIsoPath, placeholder: "Built in")
                    path("QEMU", $vm.qemuPath, placeholder: "Built in")
                    path("Firmware", $vm.firmwarePath, placeholder: "Built in")
                }
            }
            .disabled(runner.isOn(vm))
            Card(title: "Performance log") {
                Toggle("Record display and CPU timing (QEMU_COCOA_PERF_LOG=1)", isOn: $vm.enablePerfLog).disabled(runner.isOn(vm))
                HStack {
                    Button("Summarize newest log") {
                        parsed = runner.newestLog(for: vm).map { runner.parse(log: $0) } ?? "No performance logs yet."
                    }
                    Button("Show logs in Finder") {
                        try? FileManager.default.createDirectory(at: vm.logDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(vm.logDir)
                    }
                }
                if !parsed.isEmpty { code(parsed) }
            }
            Card(title: "Command") {
                let text = QEMUCommand.shellPreview(for: vm)
                code(text)
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
            }
        }
        .toggleStyle(.checkbox)
    }

    private func code(_ s: String) -> some View {
        Text(s).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(white: 0.8))
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func path(_ label: String, _ value: Binding<String>, placeholder: String = "None", editable: Bool = true) -> some View {
        let missing = !value.wrappedValue.isEmpty && !FileManager.default.fileExists(atPath: value.wrappedValue) && editable
        return HStack(spacing: 8) {
            Text(label).frame(width: 120, alignment: .leading).foregroundStyle(Theme.secondary)
            Text(value.wrappedValue.isEmpty ? placeholder : value.wrappedValue)
                .font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(missing ? .red : .white).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if editable {
                if !value.wrappedValue.isEmpty { Button("Clear") { value.wrappedValue = "" } }
                Button("Choose\u{2026}") {
                    let panel = NSOpenPanel()
                    if panel.runModal() == .OK, let url = panel.url { value.wrappedValue = url.path }
                }
            }
        }
    }
}
