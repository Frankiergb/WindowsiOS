#!/usr/bin/env python3
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "work"
ESD = WORK / "downloads" / "Win11_24H2_ARM64_en-us.esd"
INST_IMG = WORK / "installer_v4.img"
WIN_IMG = WORK / "windows11.img"
CODE_FD = WORK / "code.fd"
VARS_FD = WORK / "vars.fd"

sys.path.insert(0, str(ROOT / "scripts"))
from provision_windows_arm64 import STARTNET_CMD, PANTHER_UNATTEND_XML

def run(cmd, **kwargs):
    print(f"+ {' '.join(str(c) for c in cmd)}", flush=True)
    return subprocess.run([str(c) for c in cmd], check=True, **kwargs)

def extract_netkvm():
    netkvm_dir = WORK / "netkvm"
    shutil.rmtree(netkvm_dir, ignore_errors=True)
    netkvm_dir.mkdir(parents=True, exist_ok=True)
    iso = WORK / "downloads" / "virtio-win.iso"
    run(["7z", "x", str(iso), "NetKVM/w11/ARM64/*", f"-o{WORK / 'virtio_tmp'}", "-y"])
    src = WORK / "virtio_tmp" / "NetKVM" / "w11" / "ARM64"
    for f in src.iterdir():
        shutil.copy2(f, netkvm_dir / f.name)
    shutil.rmtree(WORK / "virtio_tmp", ignore_errors=True)

def make_custom_boot_wim(dest_boot_wim: Path):
    dest_boot_wim.parent.mkdir(parents=True, exist_ok=True)
    dest_boot_wim.unlink(missing_ok=True)
    run(["wimlib-imagex", "export", ESD, "2", dest_boot_wim, "--compress=LZX", "--boot"])
    snet = WORK / "startnet.cmd"
    unat = WORK / "unattend_panther.xml"
    snet.write_text(STARTNET_CMD.replace("\n", "\r\n"), encoding="utf-8")
    unat.write_text(PANTHER_UNATTEND_XML.replace("\n", "\r\n"), encoding="utf-8")
    cmds = (
        f"add '{snet}' '/Windows/System32/startnet.cmd'\n"
        f"add '{unat}' '/Windows/System32/unattend_panther.xml'\n"
        f"add '{WORK / 'netkvm'}' '/Windows/System32/netkvm'\n"
    ).encode("utf-8")
    run(["wimlib-imagex", "update", dest_boot_wim, "1"], input=cmds)
    snet.unlink(missing_ok=True)
    unat.unlink(missing_ok=True)

def build_two_partition_installer():
    print("Building 2-partition GPT installer on Native ARM64...", flush=True)
    INST_IMG.unlink(missing_ok=True)
    with open(INST_IMG, "wb") as f:
        f.truncate(6400 * 1024 * 1024)

    run(["parted", "-s", str(INST_IMG), "mklabel", "gpt"])
    run(["parted", "-s", str(INST_IMG), "mkpart", "WINPE", "fat32", "1MiB", "901MiB"])
    run(["parted", "-s", str(INST_IMG), "set", "1", "esp", "on"])
    run(["parted", "-s", str(INST_IMG), "mkpart", "WINWIM", "ntfs", "901MiB", "100%"])

    loop_dev = subprocess.check_output(
        ["sudo", "losetup", "--find", "--show", "--partscan", str(INST_IMG)], text=True
    ).strip()
    pe_mnt = WORK / "mnt_winpe"
    wim_mnt = WORK / "mnt_winwim"
    pe_mnt.mkdir(parents=True, exist_ok=True)
    wim_mnt.mkdir(parents=True, exist_ok=True)

    try:
        run(["sudo", "mkfs.vfat", "-F", "32", "-n", "WINPE", f"{loop_dev}p1"])
        run(["sudo", "mkfs.exfat", "-L", "WINWIM", f"{loop_dev}p2"])
        run(["sudo", "mount", "-o", f"uid={os.getuid()},gid={os.getgid()}", f"{loop_dev}p1", str(pe_mnt)])
        run(["sudo", "mount", "-o", f"uid={os.getuid()},gid={os.getgid()}", f"{loop_dev}p2", str(wim_mnt)])

        run(["wimlib-imagex", "extract", ESD, "1", "/efi", "/boot", "/bootmgr.efi", f"--dest-dir={pe_mnt}"])
        make_custom_boot_wim(pe_mnt / "sources" / "boot.wim")

        (wim_mnt / "sources").mkdir(parents=True, exist_ok=True)
        run(["wimlib-imagex", "export", ESD, "6", wim_mnt / "sources" / "install.wim", "--compress=LZX"])
    finally:
        subprocess.run(["sudo", "umount", str(pe_mnt)], check=False)
        subprocess.run(["sudo", "umount", str(wim_mnt)], check=False)
        subprocess.run(["sudo", "losetup", "-d", loop_dev], check=False)

def run_qemu_phase(phase_name: str, extra_drives: list[str], max_minutes: int):
    log_file = WORK / f"prov_{phase_name}.log"
    use_kvm = os.path.exists("/dev/kvm") and os.access("/dev/kvm", os.R_OK | os.W_OK)
    accel_args = ["-enable-kvm", "-cpu", "host"] if use_kvm else ["-cpu", "max,pauth-impdef=on"]
    print(f"\n=== Starting {phase_name} (Native ARM64, KVM={use_kvm}) ===", flush=True)

    cmd = [
        "sudo", "qemu-system-aarch64",
        "-M", "virt",
        *accel_args,
        "-smp", "4",
        "-m", "4096",
        "-nographic",
        "-serial", "mon:stdio",
        "-drive", f"if=pflash,format=raw,readonly=on,file={CODE_FD}",
        "-drive", f"if=pflash,format=raw,file={VARS_FD}",
        "-device", "nvme,drive=disk0,serial=win11disk0",
        "-drive", f"id=disk0,if=none,format=raw,file={WIN_IMG}",
        *extra_drives,
    ]
    t0 = time.time()
    with open(log_file, "wb") as lf:
        proc = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT)
        next_log = 15
        while proc.poll() is None:
            elapsed = time.time() - t0
            if elapsed >= next_log:
                st = subprocess.check_output(["du", "-sh", str(WIN_IMG)], text=True).split()[0]
                print(f"[{phase_name} +{int(elapsed)}s] running (windows11.img={st})", flush=True)
                next_log += 20
            if elapsed > max_minutes * 60:
                subprocess.run(["sudo", "kill", "-9", str(proc.pid)], check=False)
                raise TimeoutError(f"{phase_name} exceeded {max_minutes} minutes")
            time.sleep(1)
        if proc.returncode != 0:
            print(log_file.read_text(errors="replace")[-2000:], flush=True)
            raise RuntimeError(f"{phase_name} exited with code {proc.returncode}")
    print(f"=== {phase_name} finished cleanly in {int(time.time() - t0)}s! ===", flush=True)

def main():
    WORK.mkdir(parents=True, exist_ok=True)
    extract_netkvm()
    build_two_partition_installer()

    ESD.unlink(missing_ok=True)
    (WORK / "downloads" / "virtio-win.iso").unlink(missing_ok=True)

    shutil.copyfile("/usr/share/AAVMF/AAVMF_CODE.fd", CODE_FD)
    shutil.copyfile("/usr/share/AAVMF/AAVMF_VARS.fd", VARS_FD)
    run(["truncate", "-s", "64M", str(CODE_FD)])
    run(["truncate", "-s", "64M", str(VARS_FD)])

    WIN_IMG.unlink(missing_ok=True)
    with open(WIN_IMG, "wb") as f:
        f.truncate(32 * 1024 * 1024 * 1024)

    # Phase 1: 改用原生 NVMe 掛載安裝碟並設 bootindex=1，WinPE 原生驅動 100% 識別 WINWIM 分區
    run_qemu_phase(
        "phase1_dism",
        [
            "-device", "nvme,drive=disk1,serial=instdisk1,bootindex=1",
            "-drive", f"id=disk1,if=none,format=raw,file={INST_IMG}",
        ],
        max_minutes=60,
    )

    INST_IMG.unlink(missing_ok=True)

    # Phase 2: 啟動已安裝的 Windows 跑完 OOBE 自動設定
    run_qemu_phase("phase2_oobe", [], max_minutes=90)
    run(["sudo", "chown", "-R", f"{os.getuid()}:{os.getgid()}", str(WORK)])
    print("SUCCESS: Windows 11 Pro ARM64 provisioned cleanly!", flush=True)

if __name__ == "__main__":
    main()
