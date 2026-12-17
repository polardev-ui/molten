import Foundation

/// Builds the QEMU and TPM command lines for a VMConfig.
enum QEMUCommand {
    static let toolsChannel = "tools"

    static func arguments(for vm: VMConfig) -> [String] {
        // QEMU splits option values on commas; a literal comma is written twice.
        func f(_ path: String) -> String { path.replacingOccurrences(of: ",", with: ",,") }
        let use3D = vm.gpu3D && Runtime.has3DGPU
        let refreshMilliHz = Host.refreshRateHz * 1000
        let display = "cocoa\(use3D ? ",gl=es" : ""),zoom-to-fit=on,zoom-interpolation=on,hidpi=" + (vm.sharpText ? "on" : "off")
        let gpuDevice: String
        if use3D {
            let hostMemGB = max(4, min(8, Host.memoryGB / 4))
            // viogpu3d claims the boot ramfb display via DxgkCbAcquirePostDisplayOwnership
            // (unlike 2D viogpudo), keeping boot/recovery visible and matching UTM's Neptune setup.
            gpuDevice = "virtio-ramfb-gl,blob=true,hostmem=\(hostMemGB)G,neptune=true,xres=1920,yres=1200,refresh_rate=\(refreshMilliHz)"
        } else {
            let base = vm.toolsDone ? "virtio-gpu-pci" : "virtio-ramfb"
            gpuDevice = "\(base),xres=1440,yres=900,refresh_rate=\(refreshMilliHz)"
        }

        var a: [String] = [
            "-L", Runtime.share,
            "-name", f(vm.name),
            "-M", "virt,highmem=on,gic-version=3",
            "-accel", use3D ? "hvf,ipa-granule-size=0x1000" : "hvf",
            "-cpu", "host",
            "-smp", String(max(1, vm.cpuCores)),
            "-m", "\(max(1, vm.memoryGB))G",
            "-rtc", "base=localtime",
            "-qmp", "unix:\(vm.qmpSocket),server=on,wait=off",
            "-drive", "if=pflash,format=\(Runtime.imageFormat(vm.effectiveFirmware)),readonly=on,file=\(f(vm.effectiveFirmware))",
            "-drive", "if=pflash,format=\(Runtime.imageFormat(vm.varsPath)),file=\(f(vm.varsPath))",
            // Before guest tools are installed, Windows Setup needs virtio-ramfb's linear
            // framebuffer. Once installed, virtio-gpu(-gl)-pci avoids the phantom Display 1.
            "-device", gpuDevice,
            "-display", display,
            // The disk always starts first. An empty disk falls through to the Windows file, and once
            // Windows is on the disk no restart can land back in Setup.
            "-device", "virtio-blk-pci,drive=hd0,bootindex=0",
            "-drive", "id=hd0,if=none,format=\(Runtime.imageFormat(vm.diskPath)),discard=unmap,file=\(f(vm.diskPath))",
            "-device", "qemu-xhci,id=xhci",
            "-device", "virtio-serial-pci",
            // MoltenVM Tools in Windows opens this port; see guest/agent/MoltenVMTools.cs.
            "-chardev", "socket,id=\(toolsChannel),path=\(vm.toolsSocket),server=on,wait=off",
            "-device", "virtserialport,chardev=\(toolsChannel),name=com.moltenvm.tools",
            "-device", "virtio-rng-pci",
        ]
        if vm.tpm {
            a += ["-chardev", "socket,id=chrtpm,path=\(vm.tpmSocket)",
                  "-tpmdev", "emulator,id=tpm0,chardev=chrtpm",
                  "-device", "tpm-crb-device,tpmdev=tpm0"]
        }
        if vm.usesInstaller {
            a += ["-device", "usb-storage,bus=xhci.0,drive=cd0,removable=on,bootindex=1",
                  "-drive", "id=cd0,if=none,media=cdrom,readonly=on,file=\(f(vm.isoPath))"]
        }
        a += ["-device", "usb-storage,bus=xhci.0,drive=cd1,removable=on",
              "-drive", "id=cd1,if=none,media=cdrom,readonly=on,file=\(f(vm.toolsDisc))"]

        // `-nic none` drops the network card that `-M virt` would otherwise add.
        a += ["-nic", "none"]
        if vm.internet { a += ["-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0"] }
        if vm.sound {
            a += ["-audiodev", "coreaudio,id=snd0", "-device", "intel-hda", "-device", "hda-output,audiodev=snd0"]
        }
        a += vm.useVirtioInput
            ? ["-device", "virtio-keyboard-pci", "-device", "virtio-tablet-pci"]
            : ["-device", "usb-kbd,bus=xhci.0", "-device", "usb-tablet,bus=xhci.0"]
        if vm.startFullScreen { a += ["-full-screen"] }
        return a
    }

    static func tpmArguments(for vm: VMConfig) -> [String] {
        ["socket", "--tpm2", "--tpmstate", "dir=\(vm.tpmDir.path)",
         "--ctrl", "type=unixio,path=\(vm.tpmSocket)", "--terminate"]
    }

    static func environment(for vm: VMConfig) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["QEMU_COCOA_PERF_LOG"] = vm.enablePerfLog ? "1" : nil
        env["QEMU_COCOA_PREVIEW"] = vm.previewURL.path
        env["QEMU_COCOA_TOOLS"] = vm.toolsSocket
        env["QEMU_COCOA_TOOLS_VERSION"] = vm.toolsVersionFile
        env["QEMU_COCOA_CLIPBOARD"] = vm.clipboard ? nil : "0"
        env["QEMU_COCOA_POINTER"] = vm.macPointer ? nil : "0"
        if vm.gpu3D && Runtime.has3DGPU {
            env["ANGLE_DEFAULT_PLATFORM"] = "metal"
            env["DYLD_FRAMEWORK_PATH"] = Runtime.frameworks
            env["RENDER_SERVER_EXEC_PATH"] = Runtime.virglRenderServer
            env["NPT_BACKEND"] = "dxmt"
            env["NPT_D3D11_LIBRARY_PATH"] = Runtime.dxmtLibrary
            env["NPT_D3D12_LIBRARY_PATH"] = Runtime.dxmtLibrary
            env["NPT_DXGI_LIBRARY_PATH"] = Runtime.dxmtLibrary
            env["XDG_RUNTIME_DIR"] = NSTemporaryDirectory()
        }
        return env
    }

    static func shellPreview(for vm: VMConfig) -> String {
        func q(_ s: String) -> String {
            s.contains(where: { " ,'\"$".contains($0) }) ? "'\(s.replacingOccurrences(of: "'", with: "'\\''"))'" : s
        }
        let lines = arguments(for: vm).reduce(into: [(vm.enablePerfLog ? "QEMU_COCOA_PERF_LOG=1 " : "") + q(vm.effectiveQemu)]) { out, arg in
            if arg.hasPrefix("-") { out.append("  " + arg) } else { out[out.count - 1] += " " + q(arg) }
        }
        return lines.joined(separator: " \\\n")
    }
}
