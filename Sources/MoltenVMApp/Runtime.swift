import AppKit
import Foundation

/// Everything that ships inside the app: QEMU, the TPM emulator, firmware and the Windows tools disc.
enum Runtime {
    private static var helper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MoltenVM Display.app/Contents")
    }
    static var qemu: String { helper.appendingPathComponent("MacOS/qemu-system-aarch64").path }
    static var qemuImg: String { helper.appendingPathComponent("MacOS/qemu-img").path }
    static var swtpm: String { helper.appendingPathComponent("MacOS/swtpm").path }
    static var virglRenderServer: String { helper.appendingPathComponent("MacOS/virgl_render_server").path }
    static var frameworks: String { helper.appendingPathComponent("Frameworks").path }
    static var dxmtLibrary: String { helper.appendingPathComponent("Frameworks/libdxmt-native.dylib").path }
    static var has3DGPU: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: virglRenderServer)
            && fm.fileExists(atPath: dxmtLibrary)
            && fm.fileExists(atPath: frameworks + "/EGL.framework/Versions/Current/EGL")
    }
    static var share: String { helper.appendingPathComponent("Resources/qemu").path }
    static var toolsDisc: String { resource("moltenvm-tools.iso") }
    /// The same number as Program.Version in guest/agent/MoltenVMTools.cs.
    static let toolsVersion = 5
    static var perfParser: String { resource("parse_perf.py") }

    static func firmware(secureBoot: Bool) -> String {
        share + (secureBoot ? "/edk2-aarch64-secure-code.qcow2" : "/edk2-aarch64-code.qcow2")
    }
    static func varsTemplate(secureBoot: Bool) -> String {
        share + (secureBoot ? "/edk2-arm-secure-vars.qcow2" : "/edk2-arm-vars.qcow2")
    }
    private static func resource(_ name: String) -> String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/\(name)").path
    }

    /// qcow2 images start with "QFI\u{fb}"; anything else is treated as raw.
    static func imageFormat(_ path: String) -> String {
        guard let fh = FileHandle(forReadingAtPath: path) else { return "raw" }
        defer { try? fh.close() }
        return (try? fh.read(upToCount: 4)) == Data([0x51, 0x46, 0x49, 0xfb]) ? "qcow2" : "raw"
    }

    /// Runs a tool to completion; returns (status, combined output).
    static func run(_ tool: String, _ args: [String]) -> (Int32, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

/// What this Mac has, used to suggest sensible settings.
enum Host {
    static let cores = ProcessInfo.processInfo.processorCount
    static let memoryGB = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
    static var refreshRateHz: Int {
        let hz = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        return max(60, hz)
    }

    static func freeBytes(at path: String) -> Int64 {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

enum Performance: String, CaseIterable, Identifiable {
    case light = "Light", balanced = "Balanced", fast = "Fast"
    var id: String { rawValue }

    var cpu: Int {
        switch self {
        case .light: return max(2, min(4, Host.cores / 3))
        case .balanced: return max(2, min(6, Host.cores * 6 / 10))
        case .fast: return max(2, min(8, Host.cores - 2))
        }
    }
    var memoryGB: Int {
        switch self {
        case .light: return 4
        case .balanced: return max(4, min(8, Host.memoryGB / 2))
        case .fast: return max(4, min(16, Host.memoryGB / 2))
        }
    }
    var blurb: String {
        switch self {
        case .light: return "Leaves the most room for your Mac"
        case .balanced: return "Good for everyday use"
        case .fast: return "For heavier apps"
        }
    }
}

func formatBytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
