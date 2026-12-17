import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: VMStore
    @EnvironmentObject var runner: VMRunner
    @State private var selection: String?
    @State private var showNew = false
    @State private var renaming: VMConfig?
    @State private var newName = ""
    @State private var removing: VMConfig?

    private var current: VMConfig? { store.vms.first { $0.id == selection } ?? store.vms.first }

    var body: some View {
        HStack(spacing: 0) {
            if !store.vms.isEmpty {
                sidebar
                Rectangle().fill(Theme.line).frame(width: 1)
            }
            if let vm = current {
                // A renamed machine gets a fresh page so the page's copy can't overwrite the new name.
                HomeView(vm: vm).id(vm.id + vm.name)
            } else {
                welcome
            }
        }
        .background(Theme.background)
        .ignoresSafeArea()
        .sheet(isPresented: $showNew) { NewVMView { selection = $0.id } }
        .alert(item: $runner.problem) { p in
            p.log.map { log in
                Alert(title: Text(p.title), message: Text(p.message), primaryButton: .default(Text("OK")),
                      secondaryButton: .default(Text("Show Log")) { NSWorkspace.shared.open(log) })
            } ?? Alert(title: Text(p.title), message: Text(p.message))
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { vm in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty { var v = vm; v.name = n; store.update(v) }
            }
        }
        .confirmationDialog("Remove \u{201c}\(removing?.name ?? "")\u{201d}?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { vm in
            Button("Remove from List") { store.remove(vm, trashFiles: false) }
            if store.ownsFolder(vm) { Button("Move to Trash", role: .destructive) { store.remove(vm, trashFiles: true) } }
        } message: { vm in
            Text("Remove from List keeps Windows and its files in \(vm.folder.path)."
                 + (store.ownsFolder(vm) ? " Move to Trash also moves that whole folder to the Trash." : ""))
        }
        .task {
            while !Task.isCancelled {
                await runner.refresh(store.vms)
                for var vm in store.vms where runner.toolsReady.contains(vm.id) && !(vm.setupDone && vm.toolsDone) {
                    vm.setupDone = true
                    vm.toolsDone = true
                    store.update(vm)
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(systemName: "desktopcomputer").font(.system(size: 64, weight: .light)).foregroundStyle(Theme.accent)
            Text("Run Windows on your Mac").font(.system(size: 30, weight: .bold))
            Text("Pick a Windows file and MoltenVM sets up the rest.").font(.title3).foregroundStyle(Theme.secondary)
            Button { showNew = true } label: { Label("New Windows PC", systemImage: "plus") }.buttonStyle(PrimaryButton())
            if let err = store.lastError { Text(err).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 420) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("My PCs").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.secondary)
                .padding(.top, 44).padding(.bottom, 6).padding(.horizontal, 16)
            ForEach(store.vms) { vm in
                Button { selection = vm.id } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer").foregroundStyle(runner.isOn(vm) ? Color.green : Theme.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(vm.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Text(runner.isOn(vm) ? "On" : "Off").font(.caption).foregroundStyle(Theme.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(current?.id == vm.id ? Color(white: 0.15) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .contextMenu {
                    Button("Rename\u{2026}") { newName = vm.name; renaming = vm }.disabled(runner.isOn(vm))
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: vm.diskPath)]) }
                    Divider()
                    Button("Remove\u{2026}", role: .destructive) { removing = vm }.disabled(runner.isOn(vm))
                }
            }
            Spacer()
            if let err = store.lastError { Text(err).font(.callout).foregroundStyle(.red).padding(14) }
            Button { showNew = true } label: {
                Label("New Windows PC", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 8).padding(.bottom, 12)
        }
        .frame(width: 220)
    }
}
