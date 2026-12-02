# Build a Windows iOS image on Windows

[Main README](../../README.md) · [macOS provisioning and iOS app builds](../building.md)

This guide prepares a Windows 11 Pro Arm64 virtual machine for **Import Windows Folder** on an iPhone or iPad. Use a Windows 11 x64 PC with Windows PowerShell 5.1, 75 GiB of free space on the repository drive, and an internet connection for the first build. The image builder runs without administrator privileges or WSL. The iOS app uses the separate Xcode build and signing workflow. [Build the iOS app](../building.md#build-the-iphone-and-ipad-app)

## One-command build

Run this command in PowerShell from the repository root.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build_windows_image.ps1
```

The builder verifies its downloads, starts an Arm64 Windows Preinstallation Environment (WinPE) to install Windows, then boots the installed guest to finish unattended setup and shut down. Allow a few hours on x64 because QEMU emulates Arm64 in software. On one x64 test PC, the WinPE phase took about 53 minutes and the first boot took about 60 minutes. Downloads, media preparation, and packing take additional time. [Windows builder source](../../scripts/build_windows_image.ps1)

The printed folder under `work/windows-builder/machines/` contains `code.fd`, `vars.fd`, and `windows11.hvsparse`. Each run has a separate diagnostics folder under `work/windows-builder/runs/`. The builder caches its tools and downloaded inputs for later runs.

## Manual build

Run the numbered sections in order from the repository root in **one Windows PowerShell window**. The commands reuse the builder’s helpers for the pinned tools, disk layout, and QEMU arguments so both workflows use the same settings.

### 1. Open PowerShell and prepare the tools

If the current execution policy blocks local scripts, start a PowerShell session for this build with `powershell.exe -NoProfile -ExecutionPolicy Bypass`. Run the following commands inside that session. Closing it releases the build lock if you stop before packing the image.

```powershell
. .\scripts\build_windows_image.ps1

New-Item -ItemType Directory -Path $downloads, $tools -Force | Out-Null
$buildLock = [IO.File]::Open((Join-Path $work 'build.lock'), 'OpenOrCreate', 'Write', 'None')
$deps = Get-Tools

$runId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$attempt = Join-Path $work "runs\$runId"
$machine = Join-Path $attempt 'machine'
New-Item -ItemType Directory -Path $machine -Force | Out-Null
$attempt
```

Dot-sourcing the script loads the helpers and paths. `Get-Tools` downloads and checks the pinned versions of 7-Zip, QEMU, wimlib, mtools, and DiscUtils, then prepares them under `work/windows-builder/tools/`. QEMU runs the Arm64 guest, wimlib extracts and exports the Windows images, and mtools and DiscUtils create the filesystems inside the installer image.

### 2. Get the Windows installer and NetKVM driver

The workflow uses the English (US) Windows 11 24H2 Arm64 retail ESD for build `26100.4349`. The script expects its particular image indexes. To use an ESD you already downloaded, put it in `work/downloads/Win11_24H2_ARM64_en-us.esd` before running this block. Both paths check the same SHA-256.

```powershell
$esdName = 'Win11_24H2_ARM64_en-us.esd'
$esdHash = 'C01B6F474C772093159B63FB3A168D2666556B223D288F67EFC37C4FBAEDDD25'
$esdUrl = 'http://dl.delivery.mp.microsoft.com/filestreamingservice/files/37acc189-7f4f-4e07-976c-1cf0a099ec79/26100.4349.250607-1500.ge_release_svc_refresh_CLIENTCONSUMER_RET_A64FRE_en-us.esd'
$esd = Join-Path $repo "work\downloads\$esdName"

if (Test-Path -LiteralPath $esd -PathType Leaf) {
    if ((Get-FileHash -LiteralPath $esd -Algorithm SHA256).Hash -ne $esdHash) {
        throw "SHA-256 mismatch for $esd"
    }
} else {
    $esd = Get-Download $esdName $esdUrl $esdHash
}
```

Use the Arm64 Windows 11 NetKVM driver. This block uses an existing `work/netkvm/` directory when it contains `netkvm.inf`. Otherwise it verifies the pinned virtio-win ISO and extracts `NetKVM/w11/ARM64`. To use a specific Mac build’s driver files, set `$netKvm` on the first line to the directory containing its `netkvm.inf`, `netkvm.cat`, and `netkvm.sys`. [virtio-win downloads](https://github.com/virtio-win/virtio-win-pkg-scripts#downloads)

```powershell
$netKvm = Join-Path $repo 'work\netkvm'
if (!(Test-Path -LiteralPath (Join-Path $netKvm 'netkvm.inf') -PathType Leaf)) {
    $isoName = 'virtio-win-0.1.302.iso'
    $isoUrl = 'https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/virtio-win-0.1.302-1/virtio-win-0.1.302.iso'
    $isoHash = '303F7AE40DAD495D6AE474FDC571DF58958A4DBC5C37A522D80F9A203867949D'
    $iso = Get-Download $isoName $isoUrl $isoHash
    $driverOut = Join-Path $attempt 'drivers'
    Invoke-Tool $deps.SevenZip @('x', '-y', "-o$driverOut", $iso, 'NetKVM\w11\ARM64\*')
    $netKvm = Join-Path $driverOut 'NetKVM\w11\ARM64'
}

foreach ($file in 'netkvm.inf', 'netkvm.cat', 'netkvm.sys') {
    if (!(Test-Path -LiteralPath (Join-Path $netKvm $file) -PathType Leaf)) {
        throw "The ARM64 NetKVM directory is missing $file."
    }
}
```

### 3. Copy the ArmVirt firmware into the machine folder

Use the firmware bundled with the pinned QEMU build. To match a particular Mac build, set `$firmware` to the directory with its original `edk2-aarch64-code.fd` and `edk2-arm-vars.fd` files. The second file is the fresh variables template. QEMU writes the guest’s boot settings to the run’s copy of `vars.fd`.

```powershell
$firmware = $deps.Firmware
$code = Get-Item -LiteralPath (Join-Path $firmware 'edk2-aarch64-code.fd')
$vars = Get-Item -LiteralPath (Join-Path $firmware 'edk2-arm-vars.fd')
if ($code.Length -ne 64MB -or $vars.Length -ne 64MB) {
    throw 'Both ArmVirt firmware banks must be 64 MiB.'
}
Copy-Item -LiteralPath $code.FullName -Destination (Join-Path $machine 'code.fd')
Copy-Item -LiteralPath $vars.FullName -Destination (Join-Path $machine 'vars.fd')
```

### 4. Prepare WinPE and the installer disk

The ESD contains the boot files in image `1`, Arm64 WinPE in image `2`, and Windows 11 Pro in image `6`. Export WinPE, then embed the same `startnet.cmd` and unattended setup file that the Mac provisioner uses. Include NetKVM so the guest can copy the driver during installation. [Shared Mac provisioning recipe](../../scripts/provision_windows_arm64.py)

```powershell
$winPe = Join-Path $attempt 'winpe'
$bootWim = Join-Path $winPe 'sources\boot.wim'
New-Item -ItemType Directory -Path (Split-Path -Parent $bootWim) -Force | Out-Null

Invoke-Tool $deps.Wimlib @('extract', $esd, '1', '/efi', '/boot', '/bootmgr.efi', "--dest-dir=$winPe", '--no-acls')
Invoke-Tool $deps.Wimlib @('export', $esd, '2', $bootWim, '--compress=LZX', '--boot')

Save-GuestScript 'STARTNET_CMD' (Join-Path $attempt 'startnet.cmd')
Save-GuestScript 'PANTHER_UNATTEND_XML' (Join-Path $attempt 'unattend_panther.xml')
Copy-Item -LiteralPath $netKvm -Destination (Join-Path $attempt 'netkvm') -Recurse

Push-Location -LiteralPath $attempt
try {
    Invoke-Tool $deps.Wimlib @('update', $bootWim, '1', '--no-acls', '--command=add startnet.cmd /Windows/System32/startnet.cmd')
    Invoke-Tool $deps.Wimlib @('update', $bootWim, '1', '--no-acls', '--command=add unattend_panther.xml /Windows/System32/unattend_panther.xml')
    Invoke-Tool $deps.Wimlib @('update', $bootWim, '1', '--no-acls', '--command=add netkvm /Windows/System32/netkvm')
} finally {
    Pop-Location
}
```

Export the single Windows 11 Pro image to `install.wim`. The helper creates an 8 GiB installer with a 900 MiB FAT32 EFI partition for WinPE and an NTFS data partition for the unsplit WIM. Both partitions are inside `installer.img` in the run folder.

```powershell
$installWim = Join-Path $work 'windows11-pro-26100.4349-arm64.wim'
if (!(Test-Path -LiteralPath $installWim -PathType Leaf)) {
    $pendingWim = Join-Path $attempt 'install.wim'
    Invoke-Tool $deps.Wimlib @('export', $esd, '6', $pendingWim, '--compress=LZX')
    Move-Item -LiteralPath $pendingWim -Destination $installWim
}

$installer = Join-Path $attempt 'installer.img'
New-InstallerDisk $installer $winPe $installWim $deps
```

### 5. Install Windows in WinPE

Create a blank 32 GiB raw disk. The first QEMU phase attaches it alongside `installer.img`. WinPE partitions the target, applies Windows through DISM, copies the unattended settings and NetKVM files, installs the EFI boot files, and shuts down. The check then verifies the 100 MiB EFI system partition, 16 MiB Microsoft reserved partition, Windows data partition, and expected boot files.

```powershell
$disk = Join-Path $attempt 'windows11.img'
Invoke-Tool $deps.QemuImg @('create', '-f', 'raw', $disk, '32G')
Invoke-Phase 'phase1-dism' $deps.Qemu $attempt -Installer
Assert-GuestDisk $disk $deps.Mdir
```

### 6. Finish Windows setup

The second phase boots from the installed disk with the installer detached. Windows finishes unattended setup, signs in as the local `WindowsUser` account, and shuts down. The final check also looks for the user profile and the NetKVM installation log inside the guest disk.

```powershell
Invoke-Phase 'phase2-oobe' $deps.Qemu $attempt
Assert-GuestDisk $disk $deps.Mdir -Provisioned
```

### 7. Pack and import the image

Pack the disk after the second phase has shut down and the checks have passed. The packer omits zero-filled chunks for transfer to iOS while preserving the 32 GiB logical disk size. [Sparse disk format](../../host/hvsparse.h)

```powershell
Add-Type -Path (Join-Path $repo 'scripts\windows_image\SparseDisk.cs')
[WindowsIOS.SparseDisk]::Pack($disk, (Join-Path $machine 'windows11.hvsparse'))

$output = Join-Path $work 'machines'
New-Item -ItemType Directory -Path $output -Force | Out-Null
$destination = Join-Path $output $runId
Move-Item -LiteralPath $machine -Destination $destination
$buildLock.Dispose()
Get-ChildItem -LiteralPath $destination
```

Transfer `$destination` to the device with `code.fd`, `vars.fd`, and `windows11.hvsparse` together. In Windows iOS, select **Import Windows Folder** and choose the folder in Files. A completed test bundle was about 13.2 GiB. The manual workflow leaves the raw disk and installer in the run folder. If you prefer to import a raw disk, use `windows11.img` in place of `windows11.hvsparse` alongside the same two firmware files. [iPhone and iPad setup](../../README.md#getting-started)

## Troubleshooting

| What you see | What to check |
| --- | --- |
| A download fails its SHA-256 check | Check the path in the error. Remove the invalid file and retry so the builder can download it again. |
| PowerShell cannot open `build.lock` | Let the active build finish. If you stopped a manual build, close the PowerShell session that opened the lock. |
| A phase runs for a long time | Open `phase1-dism.png` or `phase2-oobe.png` in the run folder. The builder updates the screenshot about every 30 seconds while the guest runs. WinPE installation and Windows first boot can both take a while under emulation. |
| A phase fails or times out | Check the matching `.stderr.log`, `.serial.log`, and `.qmp.log`. For a slower host, the one-command builder accepts `-PhaseTimeoutMinutes` and defaults to 180 minutes per phase. |
| The app cannot find the image | Select the completed machine folder under `work/windows-builder/machines/`. Check that all three required files are visible in the selected folder. |

## Match the inputs of a Mac build

The Windows and Mac workflows use the same Windows release, unattended setup, target disk layout, and import format. Set the firmware and driver directories in the manual steps or pass them to the one-command builder as shown below. Use the original firmware templates and ARM64 NetKVM files from the Mac build. Each provisioning run generates disk identifiers, timestamps, and machine state, so fresh builds have different hashes.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build_windows_image.ps1 -FirmwareDirectory 'D:\Mac inputs\firmware' -NetKvmDirectory 'D:\Mac inputs\netkvm'
```
