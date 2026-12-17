import SwiftUI

struct NewVMView: View {
    @EnvironmentObject var store: VMStore
    @Environment(\.dismiss) private var dismiss
    var created: (VMConfig) -> Void

    @State private var name = "Windows 11"
    @State private var iso = WindowsFile.find() ?? ""
    @State private var performance = Performance.balanced
    @State private var diskGB = VMConfig.minimumDiskGB
    @State private var error: String?
    private let sizes = [64, 128, 256, 512]

    private var ready: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !iso.isEmpty && WindowsFile.problem(iso) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Windows PC").font(.system(size: 24, weight: .bold))
                Text("Security, internet, sound and drivers are set up for you.").foregroundStyle(Theme.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Windows file").font(.headline)
                WindowsFilePicker(path: $iso)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Name").font(.headline)
                TextField("Windows 11", text: $name).textFieldStyle(.plain).font(.system(size: 14))
                    .padding(10).background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Speed").font(.headline)
                PerformancePicker(selected: performance) { performance = $0 }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Storage").font(.headline)
                    Spacer()
                    Picker("Storage", selection: $diskGB) { ForEach(sizes, id: \.self) { Text("\($0) GB").tag($0) } }
                        .labelsHidden().fixedSize()
                }
                let free = Host.freeBytes(at: VMStore.vmRoot.path)
                Text("Only uses space on your Mac as Windows fills up. Your Mac has \(formatBytes(free)) free.")
                    .font(.callout).foregroundStyle(Theme.secondary)
                if Int64(diskGB) * 1_000_000_000 > free {
                    Label("This is more than your Mac has free, so Windows could fill your Mac.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.yellow)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button("Create") {
                    do { created(try store.create(name: name.trimmingCharacters(in: .whitespaces), iso: iso, diskGB: diskGB, performance: performance)); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .padding(28)
        .frame(width: 580)
        .background(Theme.background)
    }
}
