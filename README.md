<p align="center">
  <img src="ios/OnDevice/App/Assets.xcassets/AppIcon.appiconset/Windows-iOS.png" alt="Windows iOS app icon" width="100">
</p>

<h1 align="center">Windows iOS</h1>

<p align="center"><strong>Run Windows 11 Arm64 locally on iPhone and iPad.</strong></p>

<p align="center">
  Run multiple Windows machines with on-device pairing, restore points,<br>
  and a keyboard and trackpad made for iPhone Duo.
</p>

<p align="center">
  <a href="#getting-started">Getting started</a> ·
  <a href="https://github.com/ibuhs/WindowsiOS/releases">Downloads</a> ·
  <a href="https://discord.gg/Y5zKSrMETU">Join Discord</a> ·
  <a href="docs/building.md">Build from source</a> ·
  <a href="#build-a-windows-vm-on-windows">Build the Windows VM</a> ·
  <a href="#credits">Credits</a> ·
  <a href="SECURITY.md">Security</a> ·
  <a href="#license">License</a>
</p>

<table>
  <tr>
    <td align="center" width="66%">
      <a href="docs/images/windows-ios-launcher.png"><img src="docs/images/windows-ios-launcher.png" alt="Windows iOS launcher with Start Windows, JIT Enabled, and a saved pairing record" width="460"></a>
      <br><strong>Launcher</strong>
    </td>
    <td align="center" width="34%">
      <a href="docs/images/windows-ios-laptop.png"><img src="docs/images/windows-ios-laptop.png" alt="Windows 11 desktop above the Windows iOS keyboard and trackpad in Laptop mode" width="228"></a>
      <br><strong>Laptop mode</strong>
    </td>
  </tr>
</table>

Both screenshots are from a physical iPhone Duo.

## What you can do

These features describe the source tree. The release notes list what ships in each downloadable IPA. [Release notes](https://github.com/ibuhs/WindowsiOS/releases)

- **Boot Windows on the device.** The app runs a prepared Windows 11 Arm64 virtual machine with the upstream ARM64 JIT engine and a Metal display.
- **Pair on-device.** iOS and iPadOS 27 or later support pairing in Developer Mode. On version 26, import a pairing record for that device.
- **Manage Windows machines.** Create a separate test VM, duplicate an existing machine, and see how much storage each uses. Save a restore point or export a backup to Files. [Machines and backups](docs/building.md#machines-and-backups)
- **Use Windows full-screen or in Laptop mode.** Automatic layout uses the half-open hinge in portrait on iPhone Duo. You can also select either layout manually from the session menu.
- **Zoom into the desktop.** Pinch up to 4×, swipe to pan in direct-touch mode, and use two fingers to scroll inside Windows. **Reset Zoom** restores the starting view.
- **Change the Windows resolution.** Enable **VirtIO Display**, then use **Install Display Driver** from the Windows session menu. Choose a resolution in Windows Display settings. [Display setup](docs/building.md#change-the-windows-display-resolution)
- **Use an external display.** Put the Windows desktop on a connected monitor and use the iPhone or iPad as a keyboard and trackpad. [External display controls](docs/building.md#performance-and-controls)
- **Transfer files both ways.** Add files from iOS or use the **Send Files to Windows** shortcut in the share sheet. In a running session, use **⋯ → Shared Files → Open in Windows** to download or send files. [Shared files setup](docs/building.md#shared-files)
- **Choose a performance profile.** Switch between **Cooler**, **Balanced**, and **Faster**. View live app RAM and thermal status, or use the experimental benchmark to compare Windows app launch time, peak RAM, and thermal state. [Performance settings](docs/building.md#performance-and-controls)
- **Play with a controller.** Connect a GameSir or another iOS-compatible gamepad, then save button remaps and stick dead zones in **Controller Profiles**. [Controller setup](docs/building.md#use-a-game-controller)
- **Try a larger translation cache.** Enable the optional 512 MB cache and compare it with the standard 384 MB setting on the same workload. [Translation cache settings](docs/building.md#compare-translation-cache-sizes)

## Getting started

You need a development-signed Windows iOS build, an iPhone or iPad on iOS or iPadOS 26 or later with Developer Mode, and a prepared Windows 11 Arm64 virtual machine. Building the app from source requires an Apple Silicon Mac. Prepare the VM on [Windows](#build-a-windows-vm-on-windows) or [macOS](docs/building.md#on-macos). [iPhone and iPad app build guide](docs/building.md#build-the-iphone-and-ipad-app)

1. **Install Windows iOS.** Use the embedded VPN build if your signing team can provision a packet tunnel. The external VPN build works with a separate installation of [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN).
2. **Pair and enable JIT.** On version 27 or later, connect to Wi-Fi, tap **Enable JIT**, and allow Local Network access. If this device has no saved record, the app starts on-device pairing. In **Settings → Privacy & Security → Developer Mode**, tap **Pair with Windows iOS** and enter the code from the app. You can also use **Pairing Record** to import an existing record. Approve the local VPN configuration or connect LocalDevVPN, then return to Windows iOS.
3. **Add your Windows VM.** Use **Import Windows Folder** to select a folder containing `code.fd`, `vars.fd`, and either `windows11.hvsparse` or `windows11.img`. If you have an HTTPS manifest for a prepared VM, use **Download Windows**.
4. **Start Windows.** The app saves the pairing record and machine files for later sessions. Shut down Windows from its Start menu before moving a disk, switching machines, restoring a point, or switching builds.

### Installing with SideStore

Use the `Windows-iOS-<version>-SideStore.ipa` build. It packages the app without the embedded JIT helper because SideStore can leave that helper’s bundle ID unchanged during signing. Set up StikDebug and your local VPN, then tap **Enable JIT with StikDebug** in Windows iOS. JIT availability depends on your device and OS version. [SideStore compatibility issue](https://github.com/SideStore/SideStore/issues/1724) · [SideStore JIT setup](https://docs.sidestore.io/docs/advanced/jit) · [Build the SideStore IPA](docs/building.md#build-an-ipa-for-sidestore)

### Where Windows comes from

The app ships without Windows media. Build a VM from the Windows 11 24H2 Arm64 retail ESD, import a compatible VM you already have, or download a prepared VM if you have its HTTPS manifest. [macOS VM provisioning](docs/building.md#on-macos) · [In-app download manifests](docs/building.md#offer-an-in-app-download)

### Build a Windows VM on Windows

On a Windows 11 x64 PC, open PowerShell at the repository root and run this command.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build_windows_image.ps1
```

Allow at least 75 GiB of free space, an internet connection on the first run, and a few hours for ARM64 emulation on x64. The builder downloads and verifies its tools and Windows media, provisions Windows 11 Pro ARM64, and finishes the first sign-in. The build runs without administrator access.

When the command finishes, copy the printed folder from `work/windows-builder/machines/` to your iPhone or iPad. Keep `code.fd`, `vars.fd`, and `windows11.hvsparse` together and select the folder through **Import Windows Folder**.

[Detailed Windows build guide and manual steps](docs/windows/README.md)

## Credits

| Project | Contribution |
| --- | --- |
| **WindowsiOS** by Ammaar Reshi and contributors | The Windows Arm64 VM, virtual hardware, provisioning tools, and original iOS app. [Upstream WindowsiOS](https://github.com/ammaarreshi/WindowsiOS) |
| **Henge / HengeVM** and **Husk** by Levii and contributors | The ARM64 translator, software MMU, iOS JIT work, and dependency build patterns used by upstream WindowsiOS. [Henge](https://github.com/Leviidev/Henge) · [Henge PR #7](https://github.com/Leviidev/Henge/pull/7) · [Husk](https://github.com/Leviidev/Husk) |
| **Ubuntu iOS** and **Vehla Cast** | Ubuntu iOS informed the launcher and contributed the VirtIO display backend. Vehla Cast is a closed-source product by Kaila Labs and served as a design reference for Laptop mode and pinch-to-zoom. [Vehla](https://vehla.app/) |
| **StikDebug**, **StikJIT**, and **idevice** | StikDebug informed the on-device workflow. The app uses the StikJIT 2.0.1 framework and Jackson Coxson’s idevice library for developer connectivity and pairing. [StikDebug](https://github.com/StikDebug/StikDebug) · [StikJIT 2.0.1](https://github.com/StikDebug/StikJIT/releases/tag/2.0.1) · [idevice](https://github.com/jkcoxson/idevice) |
| **LocalDevVPN / StosVPN** by the SideStore Team, Stossy11, Magesh K, and contributors | Windows iOS uses code from LocalDevVPN for the embedded packet tunnel. The external VPN build connects through LocalDevVPN. [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) · [Source fork](https://github.com/seomin0610/LocalDevVPN) · [StosVPN License](ios/OnDevice/Tunnel/LocalDevVPN-LICENSE.txt) |
| **LinuxRunner**, **iSH**, and **ios-linuxkit** | Earlier Linux-on-iOS work credited by upstream WindowsiOS. [LinuxRunner](https://github.com/mxhm11cr/LinuxRunner) · [iSH](https://github.com/ish-app/ish) · [ios-linuxkit](https://github.com/rcarmo/ios-linuxkit) |
| **TianoCore EDK2**, **QEMU**, **virtio-win**, and **wimlib** | ArmVirt UEFI firmware, the Windows NetKVM network driver, and tools used to prepare the guest. [EDK2](https://github.com/tianocore/edk2) · [QEMU](https://www.qemu.org/) · [virtio-win](https://github.com/virtio-win/kvm-guest-drivers-windows) · [wimlib](https://wimlib.net/) |
| **libslirp**, **GLib**, **proxy-libintl**, **PCRE2**, and **libffi** | User-mode networking and its supporting libraries. [Source and license notices](THIRD_PARTY_NOTICES.md#networking-libraries) |

## License

Windows iOS project code is licensed under the **GNU General Public License, version 2 or later** (GPL-2.0-or-later). Third-party components retain their own terms. Windows and the Microsoft artwork shown in the screenshots belong to Microsoft. [Project license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## More from ibuhs (Kaila Labs)

### Vehla for Mac

Vehla combines a launcher, searchable clipboard history, window management, and on-device dictation for Apple Silicon Macs. Use **Shelf** to keep files and links handy as you switch between apps, or use **QuickGlass** to summarize or rewrite text where you selected it. Vehla has a free edition and a one-time paid Pro upgrade. [Explore Vehla](https://vehla.app/)

### Lekh AI for Mac and iPhone

Lekh AI lets you chat with models and ask questions about your documents on your own device. After downloading a model, you can use it offline. **Lekh AI Pro**, the paid Mac edition, includes tools for generating images and video locally, plus a coding agent in beta. [Explore Lekh AI](https://lekhai.app/) · [Lekh AI Pro for Mac](https://lekhai.app/pro/) · [Lekh AI for iPhone](https://lekhai.app/iphone/)
