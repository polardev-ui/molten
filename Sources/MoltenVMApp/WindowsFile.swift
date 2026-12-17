import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Finding and checking the Windows installer the user downloaded.
enum WindowsFile {
    static let downloadPage = URL(string: "https://www.microsoft.com/software-download/windows11arm64")!

    /// The newest Windows-for-ARM installer in Downloads or on the Desktop.
    static func find() -> String? {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        return ["Downloads", "Desktop"].flatMap { dir -> [URL] in
            (try? fm.contentsOfDirectory(at: home.appendingPathComponent(dir), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        .filter { $0.pathExtension.lowercased() == "iso" && problem($0.path) == nil && $0.lastPathComponent.lowercased().contains("win") }
        .max { date($0) < date($1) }?.path
    }

    /// A reason this file won't work, or nil if it looks right.
    static func problem(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent.lowercased()
        guard name.hasSuffix(".iso") else { return "Choose the Windows file you downloaded. Its name ends in \u{201c}.iso\u{201d}." }
        if name.contains("arm64") || name.contains("aarch64") { return nil }
        if ["x64", "x86", "amd64", "i386"].contains(where: name.contains) {
            return "This version of Windows is for Intel PCs. Your Mac needs Windows 11 for Arm."
        }
        return nil
    }

    @MainActor static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.message = "Choose the Windows 11 for Arm file you downloaded"
        panel.prompt = "Choose"
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private static func date(_ u: URL) -> Date {
        (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}

/// Drop target and button for the Windows file.
struct WindowsFilePicker: View {
    @Binding var path: String
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: path.isEmpty ? "arrow.down.doc" : "opticaldisc.fill")
                    .font(.system(size: 24)).foregroundStyle(path.isEmpty ? Theme.secondary : Theme.accent).frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(path.isEmpty ? "Drop your Windows file here" : (path as NSString).lastPathComponent)
                        .font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text(path.isEmpty ? "Or choose it from your Mac" : "Ready to use").font(.callout).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button(path.isEmpty ? "Choose\u{2026}" : "Change\u{2026}") { if let p = WindowsFile.choose() { path = p } }
            }
            .padding(16)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(targeted ? Theme.accent : Theme.line, style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: path.isEmpty ? [6, 4] : [])))
            .dropDestination(for: URL.self) { urls, _ in
                guard let u = urls.first(where: { $0.isFileURL }) else { return false }
                path = u.path
                return true
            } isTargeted: { targeted = $0 }

            if !path.isEmpty, let issue = WindowsFile.problem(path) {
                Label(issue, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.yellow)
            }
            if path.isEmpty || WindowsFile.problem(path) != nil {
                Link("Get Windows 11 for Arm from Microsoft (free download)", destination: WindowsFile.downloadPage)
                    .font(.callout).tint(Theme.accent)
            }
        }
    }
}
