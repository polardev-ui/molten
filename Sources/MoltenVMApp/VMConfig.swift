import Foundation

/// One virtual machine, persisted in ~/Library/Application Support/MoltenVM/vms.json.
struct VMConfig: Codable, Identifiable, Hashable {
    var id: String { diskPath }

    var name: String
    var diskPath: String
    var varsPath: String
    var isoPath: String = ""
    /// Extra driver disc; empty uses the tools disc built into the app.
    var virtioIsoPath: String = ""
    var cpuCores: Int = 6
    var memoryGB: Int = 8
    /// false: usb-kbd + usb-tablet (works everywhere, including Windows Setup)
    /// true:  virtio-keyboard-pci + virtio-tablet-pci (needs the vioinput driver)
    var useVirtioInput: Bool = false
    /// Sets QEMU_COCOA_PERF_LOG=1 for the QEMU process.
    var enablePerfLog: Bool = false

    var internet: Bool = true
    var sound: Bool = true
    var tpm: Bool = true
    var secureBoot: Bool = true
    /// Give Windows every Retina pixel instead of scaling its picture up.
    var sharpText: Bool = Runtime.has3DGPU
    /// Enable Metal-backed 3D GPU (Neptune + DXMT) and 120 Hz VSync via viogpu3d.
    var gpu3D: Bool = Runtime.has3DGPU
    var startFullScreen: Bool = false
    /// Copy on one side, paste on the other (needs MoltenVM Tools in Windows).
    var clipboard: Bool = true
    /// Show the Mac's own pointer, in the shape Windows wants (needs MoltenVM Tools in Windows).
    var macPointer: Bool = true
    /// Windows is installed, so the install disc no longer needs to be connected.
    var setupDone: Bool = false
    /// The user finished (or dismissed) the "install tools" step inside Windows.
    var toolsDone: Bool = false
    /// Empty uses the copies built into the app.
    var qemuPath: String = ""
    var firmwarePath: String = ""

    var folder: URL { URL(fileURLWithPath: diskPath).deletingLastPathComponent() }
    var tpmDir: URL { folder.appendingPathComponent("tpm", isDirectory: true) }
    var logDir: URL { folder.appendingPathComponent("logs", isDirectory: true) }
    var previewURL: URL { folder.appendingPathComponent("preview.png") }
    var toolsDisc: String { virtioIsoPath.isEmpty ? Runtime.toolsDisc : virtioIsoPath }
    var effectiveQemu: String { qemuPath.isEmpty ? Runtime.qemu : qemuPath }
    var effectiveFirmware: String { firmwarePath.isEmpty ? Runtime.firmware(secureBoot: secureBoot) : firmwarePath }

    /// Short, stable name for this VM's sockets (Unix socket paths are limited to ~100 characters).
    var socketStem: String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in diskPath.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return NSTemporaryDirectory() + "mvm-" + String(h, radix: 36)
    }
    var qmpSocket: String { socketStem + ".qmp" }
    var tpmSocket: String { socketStem + ".tpm" }
    var toolsSocket: String { socketStem + ".tools" }
    /// The version of MoltenVM Tools running in Windows, written by the Windows window.
    var toolsVersionFile: String { socketStem + ".tools-version" }

    /// Space the disk really uses on the Mac.
    var diskUsed: Int64 {
        let v = try? URL(fileURLWithPath: diskPath).resourceValues(forKeys: [.totalFileAllocatedSizeKey])
        return Int64(v?.totalFileAllocatedSize ?? 0)
    }
    /// Full size of a qcow2 disk, read from its header.
    var diskCapacity: Int64 {
        guard let fh = FileHandle(forReadingAtPath: diskPath), let d = try? fh.read(upToCount: 32), d.count == 32,
              Runtime.imageFormat(diskPath) == "qcow2" else { return 0 }
        return Int64(d[24..<32].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }
    /// Nothing has been written to the disk yet.
    var isBlank: Bool { diskUsed < 50_000_000 }
    /// Windows 11 Setup refuses a system disk under 52 GB; Microsoft's stated minimum is 64 GB.
    static let minimumDiskGB = 64
    /// Windows Setup is still copying files, so it can't respond to a normal shutdown.
    var isInstalling: Bool { !setupDone && diskUsed < 10_000_000_000 }
    var usesInstaller: Bool { !setupDone && !isoPath.isEmpty }

    var performance: Performance? {
        Performance.allCases.first { $0.cpu == cpuCores && $0.memoryGB == memoryGB }
    }

    enum CodingKeys: String, CodingKey {
        case name, diskPath, varsPath, isoPath, virtioIsoPath, cpuCores, memoryGB, useVirtioInput, enablePerfLog,
             internet, sound, tpm, secureBoot, sharpText, gpu3D, startFullScreen, clipboard, macPointer, setupDone, toolsDone, qemuPath, firmwarePath
    }

    init(name: String, diskPath: String, varsPath: String) {
        self.name = name
        self.diskPath = diskPath
        self.varsPath = varsPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? d }
        name = try c.decode(String.self, forKey: .name)
        diskPath = try c.decode(String.self, forKey: .diskPath)
        varsPath = try c.decode(String.self, forKey: .varsPath)
        isoPath = try get(.isoPath, "")
        virtioIsoPath = try get(.virtioIsoPath, "")
        cpuCores = try get(.cpuCores, 6)
        memoryGB = try get(.memoryGB, 8)
        useVirtioInput = try get(.useVirtioInput, false)
        enablePerfLog = try get(.enablePerfLog, false)
        internet = try get(.internet, true)
        sound = try get(.sound, true)
        // Entries written before TPM support existed have no key: leave those machines' hardware alone.
        tpm = try get(.tpm, false)
        secureBoot = try get(.secureBoot, false)
        sharpText = try get(.sharpText, false)
        gpu3D = try get(.gpu3D, Runtime.has3DGPU)
        startFullScreen = try get(.startFullScreen, false)
        clipboard = try get(.clipboard, true)
        macPointer = try get(.macPointer, true)
        setupDone = try get(.setupDone, false)
        toolsDone = try get(.toolsDone, false)
        qemuPath = try get(.qemuPath, "")
        firmwarePath = try get(.firmwarePath, "")
    }
}

@MainActor
final class VMStore: ObservableObject {
    @Published var vms: [VMConfig] = []
    @Published var lastError: String?

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MoltenVM", isDirectory: true)
    }
    static var fileURL: URL { supportDir.appendingPathComponent("vms.json") }
    static var vmRoot: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VMs", isDirectory: true) }

    init() { load() }

    func load() {
        do {
            try FileManager.default.createDirectory(at: Self.supportDir, withIntermediateDirectories: true)
            guard FileManager.default.fileExists(atPath: Self.fileURL.path) else { return }
            vms = try JSONDecoder().decode([VMConfig].self, from: Data(contentsOf: Self.fileURL))
            let migrated = vms.map(Self.migrate)
            if migrated != vms {
                let backup = Self.supportDir.appendingPathComponent("vms.backup.json")
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try? FileManager.default.copyItem(at: Self.fileURL, to: backup)
                }
                vms = migrated
                save()
            }
        } catch {
            lastError = "Your list of virtual machines couldn\u{2019}t be read. (\(error.localizedDescription))"
        }
    }

    /// Moves machines made by the first version of the app onto the built-in engine.
    static func migrate(_ old: VMConfig) -> VMConfig {
        var vm = old
        if vm.qemuPath.contains("/.gemini/") { vm.qemuPath = "" }
        guard vm.qemuPath.isEmpty else { return vm }
        if vm.firmwarePath.hasSuffix("/edk2-aarch64-code.fd") { vm.firmwarePath = "" }
        if vm.virtioIsoPath.hasSuffix("/virtio-win.iso") { vm.virtioIsoPath = "" }
        // Only an empty machine can switch to TPM + Secure Boot without Windows noticing.
        if !vm.tpm, !vm.secureBoot, vm.isBlank, vm.diskCapacity > 0, vm.firmwarePath.isEmpty {
            vm.tpm = true
            vm.secureBoot = true
            vm.varsPath = vm.folder.appendingPathComponent("secure-vars.qcow2").path
        }
        return vm
    }

    func save() {
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try enc.encode(vms).write(to: Self.fileURL, options: .atomic)
            lastError = nil
        } catch {
            lastError = "Your changes couldn\u{2019}t be saved. (\(error.localizedDescription))"
        }
    }

    func update(_ vm: VMConfig) {
        if let i = vms.firstIndex(where: { $0.id == vm.id }) {
            guard vms[i] != vm else { return }
            vms[i] = vm
        } else {
            vms.append(vm)
        }
        save()
    }

    /// Only a folder that belongs to this machine alone (directly inside ~/VMs) may be moved to the Trash.
    func ownsFolder(_ vm: VMConfig) -> Bool {
        vm.folder.deletingLastPathComponent().standardizedFileURL.path == Self.vmRoot.standardizedFileURL.path
            && !vms.contains { $0.id != vm.id && $0.diskPath.hasPrefix(vm.folder.path + "/") }
    }

    func remove(_ vm: VMConfig, trashFiles: Bool) {
        if trashFiles, ownsFolder(vm) {
            do { try FileManager.default.trashItem(at: vm.folder, resultingItemURL: nil) } catch {
                lastError = "The files couldn\u{2019}t be moved to the Trash. (\(error.localizedDescription))"
                return
            }
        }
        vms.removeAll { $0.id == vm.id }
        save()
    }

    /// Creates the folder, disk and firmware settings for a new machine.
    func create(name: String, iso: String, diskGB: Int, performance: Performance) throws -> VMConfig {
        struct Failure: LocalizedError { let errorDescription: String? }
        let fm = FileManager.default
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\\",\n")).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var folder = Self.vmRoot.appendingPathComponent(safe.isEmpty ? "Windows" : safe, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = Self.vmRoot.appendingPathComponent("\(safe) \(n)", isDirectory: true); n += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let disk = folder.appendingPathComponent("disk.qcow2").path
        let (status, output) = Runtime.run(Runtime.qemuImg, ["create", "-q", "-f", "qcow2", disk, "\(diskGB)G"])
        guard status == 0 else {
            try? fm.removeItem(at: folder)
            throw Failure(errorDescription: "The virtual disk couldn\u{2019}t be created. \(output)")
        }
        var vm = VMConfig(name: name, diskPath: disk, varsPath: folder.appendingPathComponent("secure-vars.qcow2").path)
        vm.isoPath = iso
        vm.cpuCores = performance.cpu
        vm.memoryGB = performance.memoryGB
        update(vm)
        return vm
    }
}
