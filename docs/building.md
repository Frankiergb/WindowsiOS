# Build and provision Windows iOS

[Back to the README](../README.md)

## Build the iPhone and iPad app

Use an Apple Silicon Mac with Xcode 27.1 or later and a development signing team. Install the build tools with Homebrew. [Xcode](https://developer.apple.com/xcode/) · [Homebrew](https://brew.sh/) · [XcodeGen](https://github.com/yonaskolb/XcodeGen) · [Meson](https://mesonbuild.com/) · [Ninja](https://ninja-build.org/) · [pkgconf](https://github.com/pkgconf/pkgconf)

From the project root:

```sh
brew install xcodegen meson ninja pkgconf libslirp python
./scripts/build_ios_deps.sh
make -j8 all ios-lib
make test-core
```

Set the Apple Developer team ID and a bundle identifier that the team can provision. Keep the bundle identifier stable between installs to retain the app’s Windows machine and pairing record.

```sh
export WINDOWSIOS_LOCAL_TEAM=YOUR_TEAM_ID
export WINDOWSIOS_LOCAL_BUNDLE_ID=com.example.windowsios
./scripts/build_windowsios_local.sh embedded-vpn
```

| Build | Signing and VPN | Output |
| --- | --- | --- |
| `embedded-vpn` | Requires the Network Extensions packet-tunnel capability. The app manages the local tunnel. | `build/WindowsiOSLocalVPN.ipa` |
| `external-vpn` | Uses a separate LocalDevVPN installation. Run the same script with `external-vpn`. | `build/WindowsiOSLocal.ipa` |

The two builds share the configured bundle identifier. For direct installation, use the generated Xcode project or install the signed app from its build directory. The JIT helper extension uses the same bundle identifier prefix.

```sh
xcrun devicectl device install app --device DEVICE_UDID \
  build/WindowsiOSLocalVPN/Build/Products/Release-iphoneos/WindowsiOSLocal.app
```

For the optional Mac-side launch and verification scripts, find the device with `xcrun devicectl list devices` and set `WINDOWSIOS_DEVICE_ID` in your shell. Reuse the bundle ID from the signed build. The verification script also accepts `--device` and `--bundle-id`.

## Build an IPA for SideStore

After building the iOS dependencies and emulator library, run:

```sh
./scripts/build_windowsios_local.sh sidestore
```

The script writes an unsigned `build/Windows-iOS-<version>-SideStore.ipa`. Install it with SideStore, set up StikDebug and your local VPN, then use **Enable JIT with StikDebug** in Windows iOS. This package omits the ExtensionKit helper that affected SideStore versions skip when rewriting bundle IDs. Whether SideStore grants increased memory depends on the signing profile and SideStore version. [SideStore ExtensionKit issue](https://github.com/SideStore/SideStore/issues/1724) · [SideStore JIT setup](https://docs.sidestore.io/docs/advanced/jit)

## Prepare a Windows VM

### On Windows

On a Windows 11 x64 PC, run this from the repository root in PowerShell.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build_windows_image.ps1
```

When the build finishes, use **Import Windows Folder** to select the folder printed by the script. It contains `code.fd`, `vars.fd`, and `windows11.hvsparse`. The dedicated Windows README covers prerequisites, matching firmware and driver inputs, troubleshooting, and running the build one step at a time. [Windows VM build guide](windows/README.md)

### On macOS

If you already have a compatible Windows iOS machine folder, import it directly. For a new machine, allow time and storage for a multi-gigabyte installer, a 32 GB virtual disk, and temporary files. The provisioner writes to `work/` and recreates `work/windows11.img`. Move any existing image you want to keep before running it.

1. Install QEMU and wimlib. The script reads ArmVirt firmware from the Homebrew QEMU installation.

   ```sh
   brew install qemu wimlib
   ```

2. Open a virtio-win ISO and copy the contents of `NetKVM/w11/ARM64` to `work/netkvm/`. [virtio-win downloads](https://github.com/virtio-win/virtio-win-pkg-scripts#downloads)
3. Obtain the English (US) Windows 11 24H2 Arm64 retail ESD for build 26100.4349. The current provisioner expects this ESD layout. Microsoft’s public Arm64 download page offers an ISO for other workflows. [Microsoft Windows 11 Arm64 download page](https://www.microsoft.com/en-us/software-download/windows11arm64)

   ```sh
   mkdir -p work/downloads
   curl --fail --location --continue-at - \
     --output work/downloads/Win11_24H2_ARM64_en-us.esd \
     'http://dl.delivery.mp.microsoft.com/filestreamingservice/files/37acc189-7f4f-4e07-976c-1cf0a099ec79/26100.4349.250607-1500.ge_release_svc_refresh_CLIENTCONSUMER_RET_A64FRE_en-us.esd'
   printf '%s  %s\n' c01b6f474c772093159b63fb3a168d2666556b223d288f67efc37c4fbaeddd25 \
     work/downloads/Win11_24H2_ARM64_en-us.esd | shasum -a 256 -c
   ```

   Proceed once the SHA-256 check reports `OK`.

4. Build the runner if needed, then provision Windows. Fresh images use the local **Windows User** account (`WindowsUser`) with automatic sign-in. Review the unattended sign-in settings before provisioning. [Provisioning script](../scripts/provision_windows_arm64.py)

   ```sh
   make -j8 all
   python3 scripts/provision_windows_arm64.py
   ./build/hvsparse pack work/windows11.img work/windows11.hvsparse
   ```

5. Transfer `code.fd`, `vars.fd`, and `windows11.hvsparse` together and select their folder through **Import Windows Folder**. You can also import `windows11.img` in place of the sparse disk. Shut down Windows before copying a running machine. The destination in the app container is `Documents/Machines/Win11`.

The [optional optimizer](../scripts/optimize_windows_lite.py) produces `work/windows11_lite.img` and requires the compiled `build/opt_hive_arm64.exe` helper. It removes some preinstalled apps and reduces background activity while preserving the source image’s Windows Update, Defender, and SmartScreen settings. Build from the standard provisioned disk to get those defaults on an image optimized with an older script.

## Offer an in-app download

For a prepared VM you have permission to distribute, put the three machine files in one HTTPS directory and generate a manifest from that folder.

```sh
python3 scripts/make_windows_machine_manifest.py work > work/windows11-machine.json
```

Serve the JSON and the three files together. The JSON records filenames, byte counts, and SHA-256 checksums. Paste the manifest URL into **Download Windows**, or set `WINDOWSIOS_MACHINE_MANIFEST_URL` to that HTTPS URL when building the app. Keep the app open during transfer. It can reuse verified files on a retry.

## Change the Windows display resolution

The firmware display is used for boot and recovery. Windows can change resolutions after it loads the VirtIO display driver.

1. From the virtio-win ISO, copy `viogpudo.inf`, `viogpudo.cat`, and `viogpudo.sys` from `viogpudo/w11/ARM64` to a folder named `VirtioDisplay` inside **On My iPad → Windows iOS → Shared**. [virtio-win downloads](https://github.com/virtio-win/virtio-win-pkg-scripts#downloads)
2. Shut down Windows. Enable **VirtIO Display** in the Windows iOS launcher, then start Windows.
3. Once you reach the Windows desktop, open the app’s **⋯** menu and select **Install Display Driver**. The app sends the setup command to Windows. Choose **Yes** at the Windows administrator prompt and wait for the driver to install.
4. The installer switches Windows to the VirtIO display. If Windows is still extending across both displays, open the app’s **⋯** menu and choose **Use VirtIO Display Only**. Windows remembers this at the next boot when **VirtIO Display** stays enabled.
5. In Windows, open **Settings → System → Display**. Under **Scale & layout → Display resolution**, choose a resolution and select **Keep changes**. On a 4:3 iPad, start with **1280 × 960** or **1920 × 1440**. Shut down and turn **VirtIO Display** off to return to the firmware display.

## Use a game controller

Connect a GameSir or other controller that iOS recognizes as a gamepad. For the wired G8 Galileo, hold **View + Menu** for two seconds to switch to the white-light iOS mode. For a Bluetooth G8 Plus, use its iOS pairing mode. Check **Settings → General → Game Controller** to confirm the connection. [G8 Galileo instructions](https://gamesir.com/pages/tutorial-how-to-use-gamesir-g8-galileo) · [G8 Plus instructions](https://gamesir.com/pages/tutorial-how-to-connect-g8-plus)

Windows iOS forwards one controller at a time as **Windows iOS Gamepad**. Run `joy.cpl` in Windows to test the buttons and axes. In Steam, enable Steam Input for generic controllers under **Settings → Controller** if your game needs it. [Steam Input devices](https://partner.steamgames.com/doc/features/steam_controller/device)

## Compare translation cache sizes

The standard cache holds 384 MB of translated code. Turn on **Larger Translation Cache** in the launcher to try 512 MB. Shut down Windows and reopen Windows iOS before switching sizes if JIT is already enabled. The launcher shows the active size after JIT starts.

Compare the same workload after a fresh start with each setting. A larger cache uses more iOS memory, so track startup time and thermal status as well as the `jit_full_flushes` count in `Documents/boot_status.txt`.

## Run the VM on macOS

```sh
./build/winvm --cpus 4 --ram 4608 \
  --bios work/code.fd --vars work/vars.fd --disk work/windows11.img
```

The guest boots through EDK2 into a virtual Arm platform with UEFI, ACPI, NVMe, USB input, HD Audio, and VirtIO networking over libslirp. The `core/` directory contains the ARM64 translator and software MMU, `devices/` contains the virtual hardware, and `host/` ties them together. The iOS launcher, pairing flow, and extensions live in `ios/OnDevice/`. The original WindowsiOS documentation has the detailed architecture and PCIe map. [Upstream technical documentation](https://github.com/ammaarreshi/WindowsiOS#system-architecture)

Pass `--virtual-display` to add the VirtIO display adapter to the macOS runner.

## Machines and backups

Open **Windows Machines** in the launcher to see disk and firmware usage for each VM. **New Machine** creates an empty slot for a Windows folder or download. **Duplicate Selected Machine** copies a prepared VM so you can experiment with a separate disk. The app keeps existing installs in the original Windows 11 slot.

Shut down Windows from the Start menu before switching machines or using restore points. If Windows has already run in the current app session, reopen Windows iOS after selecting a different machine, restoring a point, or changing the performance profile. This starts the VM engine with a fresh session.

Use **Create Restore Point** to save the selected VM's disk and firmware. Tap the point to restore it or choose **Export Backup**, then select a destination folder in Files. To recover an exported backup, select an empty machine and use **Import Windows Folder** to choose the exported folder. Files in **Shared** are available to all VMs and can be copied separately from Files.

## Performance and controls

Open **Performance** in the launcher and choose **Cooler**, **Balanced**, or **Faster**. Cooler gives Windows two virtual CPUs and caps the display at 30 frames per second. Balanced and Faster give it four, with display caps of 45 and 60 respectively. Device thermal limits and Low Power Mode can reduce the cap.

After signing in to Windows, use **⋯ → Performance → Run Benchmark**. The app opens the Windows version dialog three times and saves the middle launch time, peak Windows iOS memory use, and iOS thermal state for the active profile. Run it on the same VM at a similar starting thermal state to compare profiles.

Connect an external display to put Windows on the monitor and use the device for the keyboard and trackpad. **⋯ → Use External Display** switches the desktop back to the device while the monitor is connected. Windows retains its current guest resolution.

Choose **Controller Profiles** in the launcher or VM menu to name a profile, remap buttons, and adjust stick dead zones. Select a profile for the connected controller when switching games.

## Shared files

Use **Shared Files → Add from Files** on iOS. In Windows, open **⋯ → Shared Files → Open in Windows** to download or upload a file. Files sent from Windows appear in **Shared Files**, where you can use the share button to save to Files.

To use the iOS share sheet, create a shortcut with the **Send Files to Windows** action, use **Shortcut Input** as its Files parameter, and enable **Show in Share Sheet** in the shortcut's details. Choose that shortcut when sharing files from another app. [Apple's share sheet instructions](https://support.apple.com/guide/shortcuts/apd163eb9f95/ios)
