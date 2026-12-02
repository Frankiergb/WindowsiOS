#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$FirmwareDirectory,
    [string]$NetKvmDirectory,
    [ValidateRange(1, 1440)] [int]$PhaseTimeoutMinutes = 180
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = Split-Path -Parent $PSScriptRoot
$work = Join-Path $repo 'work\windows-builder'
$downloads = Join-Path $work 'downloads'
$tools = Join-Path $work 'tools'
$provisioner = Join-Path $PSScriptRoot 'provision_windows_arm64.py'
$firmwareNames = 'edk2-aarch64-code.fd', 'edk2-arm-vars.fd'
$espType = [guid]'c12a7328-f81f-11d2-ba4b-00a0c93ec93b'
$msrType = [guid]'e3c9e316-0b5c-4db8-817d-f92df00215ae'
$dataType = [guid]'ebd0a0a2-b9e5-4433-87c0-68b6b72699c7'

function Invoke-Tool($Executable, [string[]]$ToolArguments) {
    & $Executable @ToolArguments
    if ($LASTEXITCODE -ne 0) {
        throw "$(Split-Path $Executable -Leaf) exited with code $LASTEXITCODE."
    }
}

function Get-Download($Name, $Url, $Sha256) {
    $path = Join-Path $downloads $Name
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $path).Hash -ne $Sha256) {
            throw "SHA-256 mismatch for $path. Remove the invalid download and run the builder again."
        }
        return $path
    }

    $partial = "$path.part"
    Write-Host "Downloading $Name"
    Invoke-Tool curl.exe @('--fail', '--location', '--retry', '3', '--continue-at', '-', '--output', $partial, $Url)
    if ((Get-FileHash -LiteralPath $partial).Hash -ne $Sha256) {
        throw "SHA-256 mismatch for $partial. Remove the invalid download and run the builder again."
    }
    Move-Item -LiteralPath $partial -Destination $path
    return $path
}

function Get-Tools {
    $sevenZip = Join-Path $tools '7zip\7z.exe'
    $qemuRoot = Join-Path $tools 'qemu-10.2.0'
    $qemu = Join-Path $qemuRoot 'qemu-system-aarch64.exe'
    $wimlib = Join-Path $tools 'wimlib-1.14.4\wimlib-imagex.exe'
    if (!(Test-Path -LiteralPath $sevenZip) -or !(Test-Path -LiteralPath (Join-Path $tools '7zip\7z.dll'))) {
        $extractor = Get-Download '7zr.exe' 'https://github.com/ip7z/7zip/releases/download/26.06/7zr.exe' 'E80DB2DAD715A6C5ADABE292D31ED54E11F4E9B99CA349827B50573B175891BC'
        $archive = Get-Download '7z2606-x64.exe' 'https://github.com/ip7z/7zip/releases/download/26.06/7z2606-x64.exe' '9B697F65ECC2D9B0152F5EE96D72DDE522A7827690349D9307935DACF40F42EC'
        Invoke-Tool $extractor @('x', '-y', "-o$(Split-Path $sevenZip)", $archive, '7z.exe', '7z.dll') | Out-Host
    }
    if (!(Test-Path -LiteralPath (Join-Path $qemuRoot '.extracted'))) {
        $archive = Get-Download 'qemu-w64-setup-20251224.exe' 'https://qemu.weilnetz.de/w64/2025/qemu-w64-setup-20251224.exe' '1285E85026910C7350FDF49C92323BB813F9FEB0889F7AA7F2C6E3409C901ED5'
        Invoke-Tool $sevenZip @('x', '-y', "-o$qemuRoot", $archive, 'qemu-system-aarch64.exe', 'qemu-img.exe', '*.dll', 'share\*') | Out-Host
        New-Item -ItemType File -Path (Join-Path $qemuRoot '.extracted') | Out-Null
    }
    if (!(Test-Path -LiteralPath $wimlib)) {
        $archive = Get-Download 'wimlib-1.14.4-windows-x86_64-bin.zip' 'https://wimlib.net/downloads/wimlib-1.14.4-windows-x86_64-bin.zip' '6D99E242BFBC6D36FC987D433D63772180551B7F2D8DE43E9561535A3E2C16D8'
        Expand-Archive -LiteralPath $archive -DestinationPath (Split-Path $wimlib) -Force
    }
    $mcopy = Join-Path $qemuRoot 'mcopy.exe'
    $mformat = Join-Path $qemuRoot 'mformat.exe'
    $mdir = Join-Path $qemuRoot 'mdir.exe'
    if (!(Test-Path -LiteralPath $mcopy) -or !(Test-Path -LiteralPath $mformat) -or !(Test-Path -LiteralPath $mdir)) {
        # mtools uses the MinGW libiconv already included with QEMU.
        $name = 'mingw-w64-x86_64-mtools-4.0.50-1-any.pkg.tar.zst'
        $archive = Get-Download $name "https://mirror.msys2.org/mingw/mingw64/$name" '8F46A50A52CEFC021E0A60DCA56F5DF1A03EBEB48F0E7E649732CE45F30E6C2E'
        $tar = Join-Path $tools ([IO.Path]::GetFileNameWithoutExtension($name))
        Invoke-Tool $sevenZip @('x', '-y', "-o$tools", $archive) | Out-Host
        Invoke-Tool $sevenZip @('e', '-y', "-o$qemuRoot", $tar, 'mingw64/bin/mcopy.exe', 'mingw64/bin/mformat.exe', 'mingw64/bin/mdir.exe') | Out-Host
        Remove-Item -LiteralPath $tar
    }

    $discUtils = [ordered]@{
        'Streams' = '0D27AD1C0E7A33F18B83471784C8CB264F063D16B94C089E69749B396ADF9F0F'
        'Core' = '10C97C55CD6704E88F1B48A51CBC1AAFF507D8916E98F119D67B2DD38F5EB7E0'
        'Ntfs' = 'BF02826334CF8564B5BA7D7B34028E335D065295250636ADFACA714EF2211430'
    }
    $target = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'net45' } else { 'netstandard2.0' }
    foreach ($component in $discUtils.Keys) {
        $package = "DiscUtils.$component".ToLowerInvariant()
        $dll = "DiscUtils.$component.dll"
        $library = Join-Path $tools "discutils-0.16.13\lib\$target\$dll"
        if (!(Test-Path -LiteralPath $library)) {
            $name = "$package.0.16.13.nupkg"
            $archive = Get-Download $name "https://api.nuget.org/v3-flatcontainer/$package/0.16.13/$name" $discUtils[$component]
            Invoke-Tool $sevenZip @('x', '-y', "-o$(Join-Path $tools 'discutils-0.16.13')", $archive, "lib/$target/$dll") | Out-Host
        }
        Add-Type -Path $library
    }
    return @{
        SevenZip = $sevenZip
        Qemu = $qemu
        QemuImg = Join-Path $qemuRoot 'qemu-img.exe'
        Firmware = Join-Path $qemuRoot 'share'
        Wimlib = $wimlib
        Mcopy = $mcopy
        Mformat = $mformat
        Mdir = $mdir
    }
}

function Save-GuestScript($Name, $Path) {
    $source = [IO.File]::ReadAllText($provisioner)
    $pattern = '(?ms)^' + $Name + ' = r"""(.*?)^"""'
    $match = [regex]::Match($source, $pattern)
    if (!$match.Success) { throw "Could not read $Name from $provisioner." }
    $content = $match.Groups[1].Value -replace '\r?\n', "`r`n"
    [IO.File]::WriteAllText($Path, $content, [Text.UTF8Encoding]::new($false))
}

function Copy-ToGuest($FileSystem, $Source, $Destination) {
    $parent = Split-Path -Parent $Destination
    if ($parent) { $FileSystem.CreateDirectory($parent) }
    $inputFile = [IO.File]::OpenRead($Source)
    try {
        $outputFile = $FileSystem.OpenFile($Destination, [IO.FileMode]::Create, [IO.FileAccess]::Write)
        try { $inputFile.CopyTo($outputFile, 1MB) } finally { $outputFile.Dispose() }
    } finally { $inputFile.Dispose() }
}

function New-Installer($Directory, $Esd, $Deps, $NetKvm) {
    Write-Host 'Building the ARM64 WinPE installer'
    $pe = Join-Path $Directory 'winpe'
    $installWim = Join-Path $work 'windows11-pro-26100.4349-arm64.wim'
    $image = Join-Path $Directory 'installer.img'
    $bootWim = Join-Path $pe 'sources\boot.wim'
    $wimlib = $Deps.Wimlib
    New-Item -ItemType Directory -Path (Split-Path $bootWim) -Force | Out-Null

    Invoke-Tool $Wimlib @('extract', $Esd, '1', '/efi', '/boot', '/bootmgr.efi', "--dest-dir=$pe", '--no-acls')
    Invoke-Tool $Wimlib @('export', $Esd, '2', $bootWim, '--compress=LZX', '--boot')
    Push-Location -LiteralPath $Directory
    try {
        Save-GuestScript 'STARTNET_CMD' (Join-Path $Directory 'startnet.cmd')
        Save-GuestScript 'PANTHER_UNATTEND_XML' (Join-Path $Directory 'unattend_panther.xml')
        Copy-Item -LiteralPath $NetKvm -Destination (Join-Path $Directory 'netkvm') -Recurse
        Invoke-Tool $Wimlib @('update', $bootWim, '1', '--no-acls', '--command=add startnet.cmd /Windows/System32/startnet.cmd')
        Invoke-Tool $Wimlib @('update', $bootWim, '1', '--no-acls', '--command=add unattend_panther.xml /Windows/System32/unattend_panther.xml')
        Invoke-Tool $Wimlib @('update', $bootWim, '1', '--no-acls', '--command=add netkvm /Windows/System32/netkvm')
    } finally { Pop-Location }
    if (!(Test-Path -LiteralPath $installWim -PathType Leaf)) {
        Write-Host 'Exporting Windows 11 Pro from the verified ESD'
        $pendingWim = Join-Path $Directory 'install.wim'
        Invoke-Tool $Wimlib @('export', $Esd, '6', $pendingWim, '--compress=LZX')
        Move-Item -LiteralPath $pendingWim -Destination $installWim
    }
    New-InstallerDisk $image $pe $installWim $Deps
    Remove-Item -LiteralPath $bootWim
}

function New-InstallerDisk($Image, $WinPe, $InstallWim, $Deps) {
    $peStart = 1MB / 512
    $peSectors = 900MB / 512
    $wimStart = $peStart + $peSectors
    $disk = [IO.File]::Open($Image, [IO.FileMode]::CreateNew)
    try {
        $disk.SetLength(8GB)
        $geometry = [DiscUtils.Geometry]::FromCapacity($disk.Length)
        $gpt = [DiscUtils.Partitions.GuidPartitionTable]::Initialize($disk, $geometry)
        [void]$gpt.Create($peStart, $wimStart - 1, $espType, 0, 'WINPE')
        [void]$gpt.Create($wimStart, $gpt.LastUsableSector, $dataType, 0, 'WINWIM')

        # ArmVirt recognizes GPT through a protective MBR that starts at LBA 1.
        $disk.Position = 446
        $mbr = [IO.BinaryWriter]::new($disk, [Text.Encoding]::ASCII, $true)
        try {
            $mbr.Write([byte[]]@(0, 0, 2, 0, 0xee, 0xff, 0xff, 0xff))
            $mbr.Write([uint32]1)
            $mbr.Write([uint32]($disk.Length / 512 - 1))
        } finally { $mbr.Dispose() }

        # NTFS on the installer volume holds the same unsplit WIM used by Mac WinPE.
        $wimPartition = $gpt.Partitions[1].Open()
        try {
            $ntfs = [DiscUtils.Ntfs.NtfsFileSystem]::Format($wimPartition, 'WINWIM', $geometry, $wimStart, $gpt.Partitions[1].SectorCount)
            try { Copy-ToGuest $ntfs $installWim 'sources\install.wim' } finally { $ntfs.Dispose() }
        } finally { $wimPartition.Dispose() }
        $disk.Flush($true)
    } finally { $disk.Dispose() }

    $fatVolume = "${Image}@@$($peStart * 512)"
    Invoke-Tool $Deps.Mformat @('-i', $fatVolume, '-F', '-T', $peSectors, '-H', $peStart, '-v', 'WINPE', '::')
    Push-Location -LiteralPath $WinPe
    try { Invoke-Tool $Deps.Mcopy @('-i', $fatVolume, '-s', 'boot', 'efi', 'bootmgr.efi', 'sources', '::/') }
    finally { Pop-Location }
}

function Invoke-Phase($Name, $Qemu, $Directory, [switch]$Installer) {
    Write-Host "Starting $Name"
    # Match the guest CPU model and PCI/NVMe placement used by the iPhone VM.
    $arguments = @(
        '-machine', 'virt-10.2,gic-version=3,its=on,acpi=on',
        '-accel', 'tcg,thread=multi', '-cpu', 'cortex-a76', '-smp', '4', '-m', '4096',
        '-nodefaults', '-display', 'none', '-monitor', 'none', '-qmp', 'stdio',
        '-serial', "file:$Name.serial.log", '-audiodev', 'none,id=audio',
        '-drive', 'if=pflash,unit=0,format=raw,readonly=on,file=machine/code.fd',
        '-drive', 'if=pflash,unit=1,format=raw,file=machine/vars.fd',
        '-device', 'ramfb',
        '-device', 'virtio-net-pci,addr=1,disable-legacy=on,mac=02:57:49:4e:00:01,romfile=',
        '-drive', 'if=none,id=system,format=raw,file=windows11.img',
        '-device', 'nvme,id=system-nvme,addr=2,serial=WIN11IOS01',
        '-device', 'nvme-ns,bus=system-nvme,drive=system,nsid=1,uuid=57494e31-3149-4f53-0001-020304050602,bootindex=2',
        '-device', 'qemu-xhci,id=xhci,addr=3', '-device', 'usb-kbd,bus=xhci.0,port=1', '-device', 'usb-tablet,bus=xhci.0,port=2',
        '-device', 'intel-hda,id=hda,addr=4', '-device', 'hda-duplex,bus=hda.0,audiodev=audio'
    )
    if ($Installer) {
        $arguments += @(
            '-drive', 'if=none,id=installer,format=raw,file=installer.img',
            '-device', 'nvme,id=installer-nvme,addr=5,serial=WIN11INST',
            '-device', 'nvme-ns,bus=installer-nvme,drive=installer,nsid=1,uuid=57494e31-3149-4f53-0001-020304050605,bootindex=1'
        )
    }

    $start = [Diagnostics.ProcessStartInfo]::new($Qemu, ($arguments -join ' '))
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $log = Join-Path $Directory "$Name.qmp.log"
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::Start($start)
    $stderr = $process.StandardError.ReadToEndAsync()
    $shutdown = $false
    try {
        $process.StandardInput.WriteLine('{"execute":"qmp_capabilities"}')
        $nextReport = 30
        $read = $process.StandardOutput.ReadLineAsync()
        while ($elapsed.Elapsed.TotalMinutes -lt $PhaseTimeoutMinutes) {
            if ($read.Wait(1000)) {
                $line = $read.GetAwaiter().GetResult()
                if ($null -eq $line) { break }
                Add-Content -LiteralPath $log -Value $line -Encoding UTF8
                $event = ConvertFrom-Json -InputObject $line
                if ($event.PSObject.Properties['event'] -and $event.event -eq 'SHUTDOWN') {
                    $shutdown = $event.data.guest -and $event.data.reason -eq 'guest-shutdown'
                }
                $read = $process.StandardOutput.ReadLineAsync()
            }
            if (!$process.HasExited -and $elapsed.Elapsed.TotalSeconds -ge $nextReport) {
                Write-Host "$Name running for $([int]$elapsed.Elapsed.TotalSeconds)s"
                $process.StandardInput.WriteLine('{"execute":"screendump","arguments":{"filename":"' + $Name + '.png","format":"png"}}')
                $nextReport += 30
            }
        }
        if (!$process.WaitForExit(5000)) { throw "$Name timed out. See $log and $Name.png." }
        if ($process.ExitCode -ne 0 -or !$shutdown) {
            throw "$Name did not shut down successfully (QEMU exit $($process.ExitCode)). See $log and $Name.stderr.log."
        }
    } finally {
        if (!$process.HasExited) { $process.Kill(); $process.WaitForExit() }
        [IO.File]::WriteAllText((Join-Path $Directory "$Name.stderr.log"), $stderr.GetAwaiter().GetResult())
        $process.Dispose()
    }
}

function Assert-GuestDisk($Path, $Mdir, [switch]$Provisioned) {
    $disk = [IO.File]::OpenRead($Path)
    try {
        if ($disk.Length -ne 32GB) { throw 'The guest disk must have a 32 GiB logical size.' }
        $geometry = [DiscUtils.Geometry]::FromCapacity($disk.Length)
        $gpt = [DiscUtils.Partitions.GuidPartitionTable]::new($disk, $geometry)
        $partitions = $gpt.Partitions
        if ($partitions.Count -ne 3 -or $partitions[0].GuidType -ne $espType -or
            $partitions[1].GuidType -ne $msrType -or $partitions[2].GuidType -ne $dataType -or
            $partitions[0].SectorCount * 512 -ne 100MB -or $partitions[1].SectorCount * 512 -ne 16MB) {
            throw 'The guest GPT layout differs from the Mac provisioner.'
        }

        $efiOffset = $partitions[0].FirstSector * 512
        Invoke-Tool $Mdir @('-i', "$Path@@$efiOffset", '::/EFI/Microsoft/Boot/BCD',
            '::/EFI/Microsoft/Boot/bootmgfw.efi', '::/EFI/Boot/bootaa64.efi') | Out-Null

        $windows = $partitions[2].Open()
        try {
            $ntfs = [DiscUtils.Ntfs.NtfsFileSystem]::new($windows)
            try {
                $files = @('Windows\System32\config\SYSTEM', 'Drivers\netkvm\netkvm.inf')
                if ($Provisioned) { $files += 'Users\WindowsUser\NTUSER.DAT', 'Drivers\netkvm_install.log' }
                foreach ($file in $files) {
                    if (!$ntfs.FileExists($file)) { throw "The guest Windows partition is missing $file." }
                }
            } finally { $ntfs.Dispose() }
        } finally { $windows.Dispose() }
    } finally { $disk.Dispose() }
}

function Complete-Image($Directory, $Deps) {
    $disk = Join-Path $Directory 'windows11.img'
    Invoke-Tool $Deps.QemuImg @('create', '-f', 'raw', $disk, '32G')
    Invoke-Phase 'phase1-dism' $Deps.Qemu $Directory -Installer
    Assert-GuestDisk $disk $Deps.Mdir
    Invoke-Phase 'phase2-oobe' $Deps.Qemu $Directory
    Assert-GuestDisk $disk $Deps.Mdir -Provisioned

    Write-Host 'Packing the iPhone disk image'
    Add-Type -Path (Join-Path $PSScriptRoot 'windows_image\SparseDisk.cs')
    $machine = Join-Path $Directory 'machine'
    [WindowsIOS.SparseDisk]::Pack($disk, (Join-Path $machine 'windows11.hvsparse'))
    $output = Join-Path $work 'machines'
    New-Item -ItemType Directory -Path $output -Force | Out-Null
    $destination = Join-Path $output (Split-Path -Leaf $Directory)
    Move-Item -LiteralPath $machine -Destination $destination
    Remove-Item -LiteralPath $disk, (Join-Path $Directory 'installer.img')
    Write-Host "Import this folder in Windows iOS: $destination"
}

function Build-Image {
    if ($env:OS -ne 'Windows_NT' -or ![Environment]::Is64BitOperatingSystem) {
        throw 'Run this builder on 64-bit Windows 11.'
    }
    $hostDrive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($work))
    if ($hostDrive.AvailableFreeSpace -lt 75GB) { throw 'Free at least 75 GiB on the workspace drive before building.' }
    if ($FirmwareDirectory) { $FirmwareDirectory = (Resolve-Path -LiteralPath $FirmwareDirectory).Path }
    if ($NetKvmDirectory) { $NetKvmDirectory = (Resolve-Path -LiteralPath $NetKvmDirectory).Path }
    New-Item -ItemType Directory -Path $downloads, $tools -Force | Out-Null
    $lock = [IO.File]::Open((Join-Path $work 'build.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $deps = Get-Tools
        $esdName = 'Win11_24H2_ARM64_en-us.esd'
        $esdHash = 'C01B6F474C772093159B63FB3A168D2666556B223D288F67EFC37C4FBAEDDD25'
        $esd = Join-Path $repo "work\downloads\$esdName"
        if (Test-Path -LiteralPath $esd -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $esd).Hash -ne $esdHash) { throw "SHA-256 mismatch for $esd." }
        } else {
            $esd = Get-Download $esdName 'http://dl.delivery.mp.microsoft.com/filestreamingservice/files/37acc189-7f4f-4e07-976c-1cf0a099ec79/26100.4349.250607-1500.ge_release_svc_refresh_CLIENTCONSUMER_RET_A64FRE_en-us.esd' $esdHash
        }

        $id = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $attempt = Join-Path $work "runs\$id"
        $machine = Join-Path $attempt 'machine'
        New-Item -ItemType Directory -Path $machine -Force | Out-Null
        Write-Host "Build logs and temporary disks will be stored in $attempt"
        if (!$NetKvmDirectory -and (Test-Path -LiteralPath (Join-Path $repo 'work\netkvm\netkvm.inf'))) {
            $NetKvmDirectory = Join-Path $repo 'work\netkvm'
        }
        if (!$NetKvmDirectory) {
            $iso = Get-Download 'virtio-win-0.1.302.iso' 'https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/virtio-win-0.1.302-1/virtio-win-0.1.302.iso' '303F7AE40DAD495D6AE474FDC571DF58958A4DBC5C37A522D80F9A203867949D'
            $driverOut = Join-Path $attempt 'drivers'
            Invoke-Tool $deps.SevenZip @('x', '-y', "-o$driverOut", $iso, 'NetKVM\w11\ARM64\*')
            $NetKvmDirectory = Join-Path $driverOut 'NetKVM\w11\ARM64'
        }
        foreach ($file in 'netkvm.inf', 'netkvm.cat', 'netkvm.sys') {
            if (!(Test-Path -LiteralPath (Join-Path $NetKvmDirectory $file) -PathType Leaf)) {
                throw "The ARM64 Windows 11 NetKVM directory is missing $file."
            }
        }
        if (!$FirmwareDirectory) { $FirmwareDirectory = $deps.Firmware }
        foreach ($file in $firmwareNames) {
            $firmware = Get-Item -LiteralPath (Join-Path $FirmwareDirectory $file)
            if ($firmware.Length -ne 64MB) { throw "$($firmware.FullName) must be a 64 MiB ArmVirt firmware bank." }
        }
        Copy-Item -LiteralPath (Join-Path $FirmwareDirectory $firmwareNames[0]) -Destination (Join-Path $machine 'code.fd')
        Copy-Item -LiteralPath (Join-Path $FirmwareDirectory $firmwareNames[1]) -Destination (Join-Path $machine 'vars.fd')

        New-Installer $attempt $esd $deps $NetKvmDirectory
        Complete-Image $attempt $deps
    } finally { $lock.Dispose() }
}

if ($MyInvocation.InvocationName -ne '.') { Build-Image }
