# Fedora, RHEL, Rocky Linux and AlmaLinux (Kickstart)

`rhel/New-RhelUsb.ps1` turns a Fedora, RHEL, Rocky Linux or AlmaLinux ISO and a
JSON config into a bootable USB stick. When a PC boots from it, the installer
(Anaconda) reads a generated
[Kickstart](https://pykickstart.readthedocs.io/en/latest/kickstart-docs.html)
file, `ks.cfg`, from the stick: language, keyboard, time zone, disk layout and a
local admin user. It installs your **dnf** packages and groups, applies updates,
installs **Flatpak** apps from Flathub, turns on automatic updates and reboots.

Use a **DVD** or **netinstall** ISO (it has `images/install.img`), for example
`Rocky-9.5-x86_64-dvd.iso`, `AlmaLinux-9.5-x86_64-dvd.iso`, `rhel-9.5-x86_64-dvd.iso`
or `Fedora-Server-dvd-x86_64-41-1.4.iso`. Live ISOs (Fedora Workstation Live)
do not support Kickstart. Tested releases: RHEL/Rocky/Alma 8, 9 and 10, and
Fedora 41 and 42 (`ksvalidator` checks the generated file for each in CI).

## 1. Write a config

```powershell
Copy-Item config/rhel.example.json config/rhel.json
```

The format is the same as the Ubuntu config where it can be.

| Key | What it does | Default |
| --- | --- | --- |
| `computerName` | Host name (letters, digits, `-`) | `localhost` |
| `locale` | Linux locale, e.g. `sv_SE.UTF-8` | `en_US.UTF-8` |
| `keyboard.layout` / `.variant` | X keyboard layout, e.g. `se` (or `se,us`), and variant, e.g. `nodeadkeys` | `us` / empty |
| `timeZone` | IANA time zone, e.g. `Europe/Stockholm` | `Etc/UTC` |
| `account.name` | Admin user (in the `wheel` group, so it can `sudo`), lowercase. `root` is locked | `localadmin` |
| `account.fullName` | Display name (no `"` or `\`) | same as `name` |
| `account.password` | Its password. Empty = you are prompted when building the stick | empty |
| `account.passwordHash` | Instead of `password`: a hash from `tools/New-PasswordHash.ps1` or `openssl passwd -6` | empty |
| `account.passwordFile` | Instead of `password`: a DPAPI file (Windows only), see [Passwords](../README.md#passwords) | empty |
| `ssh.installServer` | Install and start OpenSSH server, open port 22 | `false` |
| `ssh.allowPassword` | Allow SSH password logins | `false` |
| `ssh.authorizedKeys` | Public keys (`ssh-ed25519 AAAA... you@pc`) | `[]` |
| `disk.wipe` | **Erase** the PC's disks without asking | `false` |
| `disk.layout` | `lvm`, `plain` or `btrfs` (btrfs: Fedora only) | `lvm` |
| `environment` | Base environment, e.g. `server-product-environment`, `workstation-product-environment`, `graphical-server-environment` (RHEL family) or `minimal-environment`. Empty = the ISO's default | empty |
| `repoUrl` | Install packages from this URL instead of the stick. Needed with a Rocky/Alma/RHEL netinstall ISO, e.g. `https://dl.rockylinux.org/pub/rocky/9/BaseOS/x86_64/os/` | empty |
| `updates.level` | Updates applied at the end of the install: `all`, `security` or `none` | `all` |
| `updates.automatic` | Install `dnf-automatic` so the PC keeps applying updates (of the same level) every day | `true` |
| `updates.offlinePackagesPath` | Folder with `.rpm` files to put on the stick and install (relative to the config file). Empty = none | empty |
| `apps` | dnf package names (`"git"`), groups (`"@development"`) or `{ "id": "org.videolan.VLC", "source": "flatpak" }` | `[]` |

The example config installs in English (`en_US.UTF-8`) with a Swedish keyboard
and time zone. Set `locale` to `sv_SE.UTF-8` for Swedish.

Find package names with `dnf search <name>`, groups and environments with
`dnf group list --hidden -v` and Flatpak ids on [flathub.org](https://flathub.org).
On RHEL, Rocky and Alma some common packages (for example `htop`) are only in
[EPEL](https://docs.fedoraproject.org/en-US/epel/); use Flatpak or offline
`.rpm` files for those.

**Updates.** With `updates.level` `all` (the default) the install ends with
`dnf upgrade`, so the PC starts fully patched; `security` applies only security
errata. `dnf-automatic` then keeps applying updates every day. To put packages
on the stick, download them (for example `dnf download <package>` on a machine
with the same release) into a folder and set `updates.offlinePackagesPath`. They
are copied to `onoffboarder/rpms/` on the stick and installed at the end with
`dnf install`, which pulls any missing dependencies from the network.

> **`disk.wipe`.** With `false`, the installer stops at *Installation
> Destination* so you choose the disk, then continues by itself. With `true`,
> it erases **every disk of any PC that boots from it** (except the stick
> itself) with no prompt, and uses automatic partitioning. Label it.

> The password is stored as a SHA-512 crypt hash in `ks.cfg`. Treat the stick as
> secret anyway: a weak password can be guessed from the hash.

Check the config before you build. This catches misspelled keys (against
`schemas/rhel.schema.json`), bad values and Flatpak ids that are not on
Flathub, and changes nothing:

```powershell
./rhel/New-RhelUsb.ps1 -Validate -ConfigPath ./config/rhel.json
```

Add `-SkipOnlineChecks` to skip the Flathub lookups. dnf package names are not
checked online because they depend on the release; use `dnf info <name>`.

## 2. Build the stick

On **Windows**, in an elevated PowerShell:

```powershell
Get-Disk | Where-Object BusType -eq USB    # note the disk number
.\rhel\New-RhelUsb.ps1 -IsoPath D:\Rocky-9.5-x86_64-dvd.iso -DiskNumber 2 -ConfigPath .\config\rhel.json
```

On **Linux**, with PowerShell 7 as root:

```bash
lsblk -o NAME,TRAN,SIZE,MODEL               # note the device, e.g. /dev/sdb
sudo pwsh ./rhel/New-RhelUsb.ps1 -IsoPath ~/Rocky-9.5-x86_64-dvd.iso -Device /dev/sdb -ConfigPath ./config/rhel.json
```

Both refuse disks that are not on USB (override with `-AllowNonUsbDisk`), refuse
system disks (Windows) or mounted disks (Linux), and ask before erasing. They
make an MBR disk with one FAT32 partition labelled `ONOFFRHEL` (change with
`-Label`), copy the ISO onto it and write `ks.cfg` at the root.

**UEFI and BIOS.** The ISO's UEFI boot menu (`EFI/BOOT/grub.cfg`, and
`boot/grub2/grub.cfg` when the ISO has it) is changed to find the stick by
label and start the install with
`inst.stage2=hd:LABEL=ONOFFRHEL inst.ks=hd:LABEL=ONOFFRHEL:/ks.cfg`. The media
check entry no longer runs a check, the first entry is the default and the
timeout is 5 seconds. UEFI PCs boot the stick with nothing more.

BIOS (legacy) PCs need [syslinux](https://wiki.syslinux.org) 6 on the stick.
The script always writes `syslinux/syslinux.cfg` with the same kernel
arguments, and installs syslinux when it can:

- On Linux, install the `syslinux` package first (`sudo dnf install syslinux`
  or `sudo apt install syslinux`). The script finds it and writes the boot code.
  Without it you get a warning and a UEFI-only stick.
- On Windows, download `syslinux-6.03.zip` from
  [kernel.org](https://mirrors.edge.kernel.org/pub/linux/utils/boot/syslinux/),
  unpack it and add `-SyslinuxPath <folder>\bios\win64\syslinux64.exe`.

To only generate the files (a dry run, for inspection, a VM, or a stick made
with another tool), use folder mode. It works on any OS with PowerShell:

```powershell
./rhel/New-RhelUsb.ps1 -ConfigPath ./config/rhel.json -OutputPath ./out
```

For a stick made another way, copy `ks.cfg` to it and add
`inst.ks=hd:LABEL=<its label>:/ks.cfg` to the kernel line of the boot entry.

## What ends up on the stick

| Path | What |
| --- | --- |
| `ks.cfg` | The Kickstart file |
| `EFI/BOOT/grub.cfg` | UEFI boot menu, pointed at `ks.cfg` |
| `syslinux/syslinux.cfg` | BIOS boot menu (`rescue` at the `boot:` prompt starts rescue mode) |
| `onoffboarder/rpms/` | Offline `.rpm` packages, if any |

After the install, `/root/onoffboarder-post.log` on the new system shows what
the post-install steps did.
