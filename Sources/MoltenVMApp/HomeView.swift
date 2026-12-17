import SwiftUI

/// The main page for one machine: what it looks like, one big button, and everyday settings.
struct HomeView: View {
    @EnvironmentObject var store: VMStore
    @EnvironmentObject var runner: VMRunner
    @State var vm: VMConfig
    @State private var confirmOff = false
    @State private var customize = false
    @State private var advanced = false

    private var phase: VMPhase { runner.phase(vm) }
    private var on: Bool { phase != .off }
    private var needsFile: Bool { !vm.setupDone && vm.isBlank && (vm.isoPath.isEmpty || !FileManager.default.fileExists(atPath: vm.isoPath)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero
                if needsFile || (!vm.setupDone && vm.isBlank && !on) {
                    Card(title: "Windows file") { WindowsFilePicker(path: $vm.isoPath) }
                }
                guidance
                if phase == .running && runner.isMacLowOnMemory {
                    Card(title: "Your Mac is low on memory") {
                        Text("Windows can stop for a moment whenever your Mac has to make room. Quit apps you aren\u{2019}t using"
                             + (vm.memoryGB > 8 ? ", or shut Windows down and choose Balanced below: 8 GB is plenty for everyday use." : "."))
                            .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                settings
                DisclosureGroup(isExpanded: $advanced) {
                    AdvancedView(vm: $vm).padding(.top, 10)
                } label: {
                    Text("Advanced").font(.headline).foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .onTapGesture { withAnimation { advanced.toggle() } }
                }
                .padding(.horizontal, 4)
            }
            .frame(maxWidth: 860)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .onChange(of: vm) { _, new in store.update(new) }
        .onChange(of: store.vms) { _, all in
            // The app marks setup as finished by itself; keep this page's copy in step.
            guard let saved = all.first(where: { $0.id == vm.id }), saved.setupDone != vm.setupDone || saved.toolsDone != vm.toolsDone else { return }
            vm.setupDone = saved.setupDone
            vm.toolsDone = saved.toolsDone
        }
        .confirmationDialog(vm.isInstalling ? "Stop installing Windows?" : "Turn off \u{201c}\(vm.name)\u{201d} now?", isPresented: $confirmOff) {
            Button(vm.isInstalling ? "Stop Setup" : "Turn Off Now", role: .destructive) { runner.turnOff(vm) }
        } message: {
            Text(vm.isInstalling ? "If Windows is already copying files, you may have to start the installation again."
                 : "This is like pulling the plug. Anything you haven\u{2019}t saved in Windows will be lost.")
        }
    }

    // MARK: Top

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(LinearGradient(colors: [Color(white: 0.14), Color(white: 0.06)], startPoint: .top, endPoint: .bottom))
                if let img = runner.previews[vm.id], on || vm.setupDone {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit().opacity(on ? 1 : 0.45)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "desktopcomputer").font(.system(size: 52, weight: .light))
                        Text(vm.isBlank ? "Windows isn\u{2019}t installed yet" : "Turned off")
                    }
                    .foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .accessibilityLabel(on ? "Live picture of \(vm.name)" : "\(vm.name) is off")

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(vm.name).font(.system(size: 26, weight: .bold)).lineLimit(1)
                    HStack(spacing: 7) {
                        Circle().fill(on ? .green : Color(white: 0.4)).frame(width: 8, height: 8)
                        Text(statusText).foregroundStyle(Theme.secondary)
                    }
                }
                Spacer()
                buttons
            }
        }
    }

    private var statusText: String {
        switch phase {
        case .starting: return "Starting\u{2026}"
        case .running: return "On. Windows is open in its own window"
        case .stopping where runner.isRestarting(vm) && !runner.isSlowToStop(vm): return "Restarting\u{2026}"
        case .stopping: return runner.isSlowToStop(vm) ? "Still shutting down. Windows may be waiting for you" : "Shutting down\u{2026}"
        case .off:
            if needsFile { return "Add a Windows file to begin" }
            return vm.setupDone ? "Off" : (vm.isBlank ? "Ready to install Windows" : "Setup in progress")
        }
    }

    @ViewBuilder private var buttons: some View {
        if on {
            if vm.isInstalling {
                Button("Stop Setup\u{2026}") { confirmOff = true }.buttonStyle(QuietButton())
            } else if phase == .stopping {
                Button("Turn Off Now\u{2026}", role: .destructive) { confirmOff = true }.buttonStyle(QuietButton())
            } else {
                Button("Shut Down") { runner.shutDown(vm) }.buttonStyle(QuietButton()).disabled(phase != .running)
            }
            Menu {
                Button("Restart") { runner.restart(vm) }
                Button("Turn Off Now\u{2026}", role: .destructive) { confirmOff = true }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).buttonStyle(QuietButton()).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More options")
        } else {
            Button {
                if vm.diskUsed > 10_000_000_000 { vm.setupDone = true }
                runner.start(vm)
            } label: {
                Label(vm.isBlank ? "Install Windows" : "Start", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryButton()).keyboardShortcut(.return, modifiers: .command).disabled(needsFile)
        }
    }

    // MARK: Guidance

    @ViewBuilder private var guidance: some View {
        if on && !vm.setupDone {
            Card(title: "Installing Windows") {
                step(1, "Follow the steps in the Windows window. It takes about 15 to 30 minutes.")
                step(2, "No product key? Choose \u{201c}I don\u{2019}t have a product key\u{201d}. You can add one later.")
                step(3, "Windows restarts a few times and installs its own drivers. Just leave it running.")
            }
        } else if vm.diskUsed > 10_000_000_000 && (runner.isMissingTools(vm) || runner.hasOldTools(vm)) {
            Card(title: "Update MoltenVM Tools in Windows") {
                step(1, "In Windows, open File Explorer and click the drive called MOLTENVM.")
                step(2, "Double-click \u{201c}Install MoltenVM Tools\u{201d} and choose Yes.")
                step(3, "Restart Windows. This message goes away by itself.")
                Text(runner.hasOldTools(vm) ? "This fixes a second mouse pointer that sometimes stayed behind in Windows."
                     : "This adds an instant mouse pointer, copy and paste with your Mac, smooth graphics and comfortable text size.").foregroundStyle(Theme.secondary)
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
                .frame(width: 20, height: 20).background(Theme.accent, in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Settings

    private var settings: some View {
        VStack(spacing: 14) {
            if on {
                Label("Shut Windows down to change these settings.", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Group {
                Card(title: "Speed") {
                    PerformancePicker(selected: vm.performance) { vm.cpuCores = $0.cpu; vm.memoryGB = $0.memoryGB }
                    DisclosureGroup(vm.performance == nil ? "Custom: \(vm.cpuCores) cores, \(vm.memoryGB) GB memory" : "Customize", isExpanded: $customize) {
                        VStack(spacing: 8) {
                            slider("Processor cores", value: $vm.cpuCores, in: 2...max(2, min(8, Host.cores)), unit: "")
                            slider("Memory", value: $vm.memoryGB, in: 4...max(4, Host.memoryGB * 3 / 4), unit: " GB")
                        }
                        .padding(.top, 8)
                    }
                    .foregroundStyle(Theme.secondary)
                }
                Card(title: "Options") {
                    SwitchRow(title: "Internet", detail: "Windows shares your Mac\u{2019}s connection", icon: "wifi", isOn: $vm.internet)
                    SwitchRow(title: "Sound", detail: "Play Windows audio through your Mac", icon: "speaker.wave.2.fill", isOn: $vm.sound)
                    SwitchRow(title: "Share clipboard", detail: "Copy text or a picture on one side and paste it on the other", icon: "doc.on.clipboard", isOn: $vm.clipboard)
                    SwitchRow(title: "Instant pointer", detail: "Your Mac draws the mouse pointer, so it never trails behind your hand", icon: "cursorarrow.motionlines", isOn: $vm.macPointer)
                    SwitchRow(title: "3D graphics", detail: "Uses your Mac\u{2019}s graphics chip for a smooth desktop and DirectX 11 apps", icon: "cube.transparent", isOn: $vm.gpu3D)
                    SwitchRow(title: "Sharper text", detail: "Uses your Mac\u{2019}s full screen detail", icon: "textformat.size", isOn: $vm.sharpText)
                    SwitchRow(title: "Open in full screen", detail: "Or press the green button on the Windows window any time", icon: "arrow.up.left.and.arrow.down.right", isOn: $vm.startFullScreen)
                }
            }
            .disabled(on)
            .opacity(on ? 0.5 : 1)
            Card(title: "Storage") { StorageBar(vm: vm) }
        }
    }

    private func slider(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, unit: String) -> some View {
        HStack {
            Text(title).frame(width: 120, alignment: .leading)
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound))
                .tint(Theme.accent)
            Text("\(value.wrappedValue)\(unit)").monospacedDigit().frame(width: 56, alignment: .trailing)
        }
        .foregroundStyle(.white)
    }
}

struct StorageBar: View {
    let vm: VMConfig
    var body: some View {
        let used = vm.diskUsed, total = max(vm.diskCapacity, 1)
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.field)
                    Capsule().fill(Theme.accent).frame(width: max(6, g.size.width * min(1, Double(used) / Double(total))))
                }
            }
            .frame(height: 8)
            Text("\(formatBytes(used)) used, can grow to \(formatBytes(total)). Your Mac has \(formatBytes(Host.freeBytes(at: vm.diskPath))) free.")
                .font(.callout).foregroundStyle(Theme.secondary)
        }
    }
}
