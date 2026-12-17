import AppKit

enum VMPhase { case off, starting, running, stopping }

/// Starts, watches and stops the machines. State comes from QEMU's control socket, so a machine
/// that is still running when the app is reopened is picked up again.
@MainActor
final class VMRunner: ObservableObject {
    struct Problem: Identifiable { let id = UUID(); let title: String; let message: String; var log: URL? }

    @Published private(set) var phases: [String: VMPhase] = [:]
    @Published private(set) var previews: [String: NSImage] = [:]
    /// MoltenVM Tools is running inside Windows, so Windows is installed and set up.
    @Published private(set) var toolsReady: Set<String> = []
    /// What those tools say about their version.
    @Published private var toolsVersion: [String: Int] = [:]
    @Published var problem: Problem?
    private var runningSince: [String: Date] = [:]
    private var previewDates: [String: Date] = [:]
    private var processes: [String: Process] = [:]
    private var stoppingSince: [String: Date] = [:]
    /// Machines to start again once they are off.
    private var restarting: [String: VMConfig] = [:]
    /// This Mac is short on memory, so it squeezes Windows' memory and Windows stalls.
    @Published private(set) var isMacLowOnMemory = false
    private var lowMemoryUntil = Date.distantPast

    func phase(_ vm: VMConfig) -> VMPhase { phases[vm.id] ?? .off }
    func isOn(_ vm: VMConfig) -> Bool { phase(vm) != .off }
    func isRestarting(_ vm: VMConfig) -> Bool { restarting[vm.id] != nil }
    /// Windows was asked to shut down a while ago and is still on.
    func isSlowToStop(_ vm: VMConfig) -> Bool {
        phase(vm) == .stopping && (stoppingSince[vm.id].map { Date().timeIntervalSince($0) > 25 } ?? false)
    }

    /// Windows has been on long enough for the tools to have started, and they haven't.
    func isMissingTools(_ vm: VMConfig) -> Bool {
        phase(vm) == .running && !toolsReady.contains(vm.id)
            && (runningSince[vm.id].map { Date().timeIntervalSince($0) > 180 } ?? false)
    }

    /// The tools in Windows are older than the ones on the disc in this app.
    func hasOldTools(_ vm: VMConfig) -> Bool {
        toolsReady.contains(vm.id) && (toolsVersion[vm.id].map { $0 < Runtime.toolsVersion } ?? false)
    }

    func start(_ vm: VMConfig) {
        guard !isOn(vm) else { return }
        do { try prepare(vm) } catch {
            problem = Problem(title: "\u{201c}\(vm.name)\u{201d} can\u{2019}t start", message: error.localizedDescription)
            return
        }
        phases[vm.id] = .starting

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let log = vm.logDir.appendingPathComponent(stamp + (vm.enablePerfLog ? "-perf" : "") + ".log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let out = try? FileHandle(forWritingTo: log)

        if vm.tpm {
            let t = Process()
            t.executableURL = URL(fileURLWithPath: Runtime.swtpm)
            t.arguments = QEMUCommand.tpmArguments(for: vm)
            t.standardOutput = out
            t.standardError = out
            do { try t.run() } catch { fail(vm, "The security chip (TPM) couldn\u{2019}t start.", log); return }
        }

        Task {
            // QEMU needs the TPM's socket to exist before it starts.
            for _ in 0..<40 where vm.tpm && !FileManager.default.fileExists(atPath: vm.tpmSocket) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: vm.effectiveQemu)
            p.arguments = QEMUCommand.arguments(for: vm)
            p.environment = QEMUCommand.environment(for: vm)
            p.currentDirectoryURL = vm.folder
            p.standardOutput = out
            p.standardError = out
            p.terminationHandler = { proc in
                Task { @MainActor in self.ended(vm, status: proc.terminationStatus, log: log) }
            }
            do { try p.run() } catch { fail(vm, error.localizedDescription, log); return }
            processes[vm.id] = p
            if vm.usesInstaller && vm.isInstalling { await pressAnyKey(vm) }
        }
    }

    /// Answers the installer's "Press any key to boot from CD or DVD" so nobody has to catch it.
    private func pressAnyKey(_ vm: VMConfig) async {
        let qmp = QMP(socket: vm.qmpSocket)
        for _ in 0..<24 where processes[vm.id]?.isRunning == true {
            await qmp.press("spc")
            try? await Task.sleep(for: .milliseconds(450))
        }
    }

    private func prepare(_ vm: VMConfig) throws {
        struct Failure: LocalizedError { let errorDescription: String? }
        let fm = FileManager.default
        guard fm.fileExists(atPath: vm.effectiveQemu) else { throw Failure(errorDescription: "Part of MoltenVM is missing. Please reinstall the app.") }
        guard fm.fileExists(atPath: vm.diskPath) else { throw Failure(errorDescription: "Its disk is missing. It should be at \(vm.diskPath).") }
        if vm.usesInstaller, !fm.fileExists(atPath: vm.isoPath) {
            throw Failure(errorDescription: "The Windows file has moved or been deleted. Choose it again under \u{201c}Windows file\u{201d}.")
        }
        if vm.usesInstaller, vm.isBlank, vm.diskCapacity > 0, vm.diskCapacity < Int64(VMConfig.minimumDiskGB) << 30 {
            let (status, output) = Runtime.run(Runtime.qemuImg, ["resize", "-q", vm.diskPath, "\(VMConfig.minimumDiskGB)G"])
            guard status == 0 else { throw Failure(errorDescription: "Its disk is too small for Windows and couldn\u{2019}t be made bigger. \(output)") }
        }
        let free = Host.freeBytes(at: vm.diskPath)
        if free < 5_000_000_000 {
            throw Failure(errorDescription: "Your Mac only has \(formatBytes(free)) free. Windows needs at least 5 GB to run safely.")
        }
        if !fm.fileExists(atPath: vm.varsPath) {
            try fm.copyItem(atPath: Runtime.varsTemplate(secureBoot: vm.secureBoot), toPath: vm.varsPath)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: vm.varsPath)
        }
        try fm.createDirectory(at: vm.logDir, withIntermediateDirectories: true)
        if vm.tpm { try fm.createDirectory(at: vm.tpmDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        for s in [vm.qmpSocket, vm.tpmSocket, vm.toolsSocket, vm.toolsVersionFile] { try? fm.removeItem(atPath: s) }
    }

    private func fail(_ vm: VMConfig, _ message: String, _ log: URL) {
        phases[vm.id] = .off
        problem = Problem(title: "\u{201c}\(vm.name)\u{201d} couldn\u{2019}t start", message: message, log: log)
    }

    private func ended(_ vm: VMConfig, status: Int32, log: URL) {
        processes[vm.id] = nil
        stoppingSince[vm.id] = nil
        forget(vm)
        guard status != 0 else { return }
        restarting[vm.id] = nil
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let last = text.split(separator: "\n").filter { !$0.contains("[perf]") }.suffix(3).joined(separator: "\n")
        problem = Problem(title: "\u{201c}\(vm.name)\u{201d} stopped unexpectedly",
                          message: last.isEmpty ? "It closed without saying why." : last, log: log)
    }

    private func forget(_ vm: VMConfig) {
        phases[vm.id] = .off
        runningSince[vm.id] = nil
        toolsReady.remove(vm.id)
        toolsVersion[vm.id] = nil
        if restarting[vm.id] != nil {
            Task {
                // The security chip's process ends a moment after the machine.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let again = restarting.removeValue(forKey: vm.id) { start(again) }
            }
        }
    }

    func shutDown(_ vm: VMConfig) {
        restarting[vm.id] = nil
        askToShutDown(vm)
    }

    private func askToShutDown(_ vm: VMConfig) {
        phases[vm.id] = .stopping
        stoppingSince[vm.id] = Date()
        Task { _ = await QMP(socket: vm.qmpSocket).send("system_powerdown") }
    }

    /// A reset would cut Windows off while it is writing files, so this shuts it down properly and
    /// starts it again. Only Setup, which ignores the power button, is reset.
    func restart(_ vm: VMConfig) {
        if vm.isInstalling {
            Task { _ = await QMP(socket: vm.qmpSocket).send("system_reset") }
        } else {
            restarting[vm.id] = vm
            askToShutDown(vm)
        }
    }

    func turnOff(_ vm: VMConfig) {
        restarting[vm.id] = nil
        let proc = processes[vm.id]
        Task {
            let ok = await QMP(socket: vm.qmpSocket).send("quit") != nil
            if !ok {
                proc?.terminate()
            }
        }
    }

    /// Called every couple of seconds while the window is open.
    func refresh(_ vms: [VMConfig]) async {
        // macOS's own verdict: 1 is normal, 2 a warning, 4 critical. Don't let the notice flicker.
        var level: Int32 = 1, size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        if level > 1 { lowMemoryUntil = Date().addingTimeInterval(60) }
        if isMacLowOnMemory != (Date() < lowMemoryUntil) { isMacLowOnMemory.toggle() }
        for vm in vms {
            let qmp = QMP(socket: vm.qmpSocket)
            let alive = FileManager.default.fileExists(atPath: vm.qmpSocket) ? await qmp.send("query-status") != nil : false
            let now = phase(vm)
            if alive {
                if now == .off || now == .starting { phases[vm.id] = .running }
                if runningSince[vm.id] == nil { runningSince[vm.id] = Date() }
                // The port is open only while MoltenVM Tools runs inside Windows.
                let ports = await qmp.send("query-chardev")?["return"] as? [[String: Any]] ?? []
                let ready = ports.contains { $0["label"] as? String == QEMUCommand.toolsChannel && $0["frontend-open"] as? Bool == true }
                if ready != toolsReady.contains(vm.id) {
                    if ready { toolsReady.insert(vm.id) } else { toolsReady.remove(vm.id) }
                }
                let text = try? String(contentsOfFile: vm.toolsVersionFile, encoding: .utf8)
                let version = text.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if version != toolsVersion[vm.id] { toolsVersion[vm.id] = version }
            } else if processes[vm.id] == nil, now == .running || now == .stopping {
                forget(vm)
            }
            // The Windows window saves this picture itself. Asking QEMU for one would pause Windows.
            let date = (try? FileManager.default.attributesOfItem(atPath: vm.previewURL.path))?[.modificationDate] as? Date
            if let date, date != previewDates[vm.id], let data = try? Data(contentsOf: vm.previewURL), let img = NSImage(data: data) {
                previews[vm.id] = img
                previewDates[vm.id] = date
            }
        }
    }

    // MARK: Performance log (Advanced)

    func newestLog(for vm: VMConfig) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: vm.logDir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.lastPathComponent.hasSuffix("-perf.log") }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    func parse(log: URL) -> String { Runtime.run("/usr/bin/python3", [Runtime.perfParser, log.path]).1 }
}
