<p align="center"><img src="assets/MoltenVM-logo.png" width="128" alt="MoltenVM logo"></p>

# MoltenVM

Run Windows 11 on your Apple silicon Mac. Free and open source.

**This is a beta.** Keep copies of anything important that you put inside Windows.

## What you get

- Windows 11 on Arm, with internet, sound, TPM 2.0 and Secure Boot already set up
- 3D graphics through Metal, for apps and games that use DirectX 11
- A window you can resize freely, or full screen
- Your Mac's own mouse pointer inside Windows, so it moves without delay
- Copy and paste for text and pictures between Mac and Windows
- No terminal and no drivers to hunt for

## What you need

- A Mac with Apple silicon (M1 or newer)
- **macOS 27 or newer**
- About 40 GB of free space
- The Windows 11 **Arm64** ISO, free from [Microsoft](https://www.microsoft.com/software-download/windows11arm64), and a Windows licence to activate it

## Install

1. Download `MoltenVM-0.4.2.dmg` from [Releases](../../releases/latest), open it and drag MoltenVM into Applications.
2. Open MoltenVM. The app isn't notarized by Apple yet, so macOS will stop it the first time. Go to **System Settings > Privacy & Security**, scroll down and choose **Open Anyway**.
3. Choose **New Windows PC** and pick the Windows ISO you downloaded.
4. Click through Windows Setup. MoltenVM's drivers and tools are set to install themselves.

If copy and paste or 3D graphics don't work once you reach the desktop, open the **MOLTENVM** drive in File Explorer, double-click **Install MoltenVM Tools** and restart Windows.

## Update from an earlier version

1. Shut Windows down and quit MoltenVM.
2. Drag the new MoltenVM into Applications and choose **Replace**. Your Windows stays as it is.
3. Start Windows, open the **MOLTENVM** drive in File Explorer, double-click **Install MoltenVM Tools** and restart Windows.

## If Windows feels slow

Windows can stop for a moment when your Mac runs low on memory. MoltenVM tells you when that happens. Quit Mac apps you aren't using, or shut Windows down and choose **Balanced**.

## Known limits

- Games and apps that need DirectX 12 don't work.
- Copy and paste doesn't cover files yet.
- Some graphics glitches may remain. Please [open an issue](../../issues) with a screenshot.

## Build it yourself

See [BUILDING.md](BUILDING.md).

## Licence

MoltenVM's own code is under the [GNU General Public License, version 2](LICENSE). The app also includes other open-source software, listed with its licences and source in [licenses/THIRD-PARTY.md](licenses/THIRD-PARTY.md). The exact source of QEMU and the 3D graphics libraries is attached to each release.

MoltenVM builds on the work of [QEMU](https://www.qemu.org), [UTM](https://getutm.app), [DXMT](https://github.com/3Shain/dxmt) and [virtio-win](https://github.com/virtio-win). It is not affiliated with them, or with Microsoft, Apple or Parallels.
