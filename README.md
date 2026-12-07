# OnOffBoarder

Scripts for making USB sticks that install an operating system unattended,
together with the apps you choose. Supports Windows 10/11, Ubuntu (20.04 or
newer, server or desktop) and Fedora, RHEL, Rocky Linux and AlmaLinux (Kickstart).

## Windows

`windows/New-WindowsUsb.ps1` turns a Windows 10/11 ISO and a JSON config into a
bootable USB stick. When a PC boots from it, Windows installs without questions
(language, keyboard, time zone, local admin account), logs in once, installs
your apps with **winget**, and then installs all Windows updates.

### 1. Write a config

```powershell
Copy-Item config\windows.example.json config\windows.json
notepad config\windows.json
```

`config/*.json` is git-ignored (except the example) because it can hold a password.

| Key | What it does | Default |
| --- | --- | --- |
| `computerName` | PC name, or `*` to let Windows pick one | `*` |
| `architecture` | `amd64` or `arm64` | `amd64` |
| `edition` | Image name in the ISO, e.g. `Windows 11 Pro`. Empty = Setup asks | empty |
| `productKey` | Product key. Empty = use the PC's firmware key or ask | empty |
| `locale.*` | `uiLanguage`, `inputLocale`, `systemLocale`, `userLocale`, e.g. `sv-SE` | `en-US` |

The example config installs Windows in English (`uiLanguage` `en-US`) with a
Swedish keyboard, Swedish formats and Swedish time zone. `uiLanguage` must be a
language that is on the ISO, so use an English (or multi-language) ISO, or set
it to `sv-SE` with a Swedish ISO.
| `timeZone` | Windows time zone id (`tzutil /l`) | `W. Europe Standard Time` |
| `account.name` | Local administrator account | `admin` |
| `account.password` | Its password. Empty = you are prompted when building the stick | empty |
| `account.autoLogon` | Log in once automatically so apps install without you | `true` |
| `disk.wipe` | **Erase** disk `disk.id` and install there without asking | `false` |
| `disk.id` | Disk number to erase when `disk.wipe` is true | `0` |
| `bypassHardwareChecks` | Skip Windows 11 TPM / Secure Boot / RAM checks | `false` |
| `updates.windowsUpdate` | Run Windows Update after the apps, restarting as needed until nothing is left | `true` |
| `updates.includeDrivers` | Also install driver updates from Windows Update | `false` |
| `updates.maxRounds` | Most update rounds (each may restart the PC), 1-20 | `5` |
| `updates.offlinePackagesPath` | Folder with `.msu` / `.cab` update files to put on the stick (relative to the config file). Empty = none | empty |
| `apps` | winget ids (`"7zip.7zip"`) or `{ "id": "...", "source": "winget" \| "msstore", "enabled": true }`. Apps with `"enabled": false` are skipped | `[]` |

Find winget ids with `winget search <name>`. The example config lists about 20
common apps with `"enabled": false`; set one to `true` (or remove the flag) to
install it. JSON has no comments, so this flag is how you switch apps off.

> **Careful with `disk.wipe: true`.** A stick built with it erases the target
> disk of *any* PC that boots from it, with no prompt. Label it.

> The password is stored base64 encoded in `autounattend.xml` (the same way
> Windows System Image Manager does it). That is not encryption: treat the stick
> as secret, and change the password after setup.

### Updates

By default the new PC is fully patched before you get it: after the apps,
`Install-Updates.ps1` runs Windows Update through the built-in Windows Update
Agent (no modules to download). When an update needs a restart, it registers a
startup task that runs the script again as SYSTEM and restarts the PC, so no
one has to log in. It stops when nothing is left or after `updates.maxRounds`
rounds, then removes the task. The log is `C:\OnOffBoarder\install-updates.log`.

**Offline patches.** To have the updates on the stick (for PCs with slow or no
internet, or to pin a known patch level), download them from the
[Microsoft Update Catalog](https://www.catalog.update.microsoft.com/) into a
folder and set `updates.offlinePackagesPath`:

```
config\patches\01-servicing-stack.msu
config\patches\02-2026-12-cumulative.msu
```

They are copied to the stick and applied at first logon with DISM, in name
order, before Windows Update runs. Leave `windowsUpdate` on to catch anything
newer; set it to `false` to use only the offline files. Each file must be under
4 GB because the stick is FAT32.

### 2. Build the stick

In an **elevated** PowerShell on Windows:

```powershell
Get-Disk | Where-Object BusType -eq USB    # note the disk number
.\windows\New-WindowsUsb.ps1 -IsoPath D:\Win11_Swedish_x64.iso -DiskNumber 2 -ConfigPath .\config\windows.json
```

The script refuses system/boot disks and non-USB disks (override the latter with
`-AllowNonUsbDisk`), and asks before erasing. It creates a GPT disk with one
FAT32 partition (max 32 GB) so it boots on UEFI PCs, and splits `install.wim`
when it is over 4 GB.

To only generate the files (for inspection, a VM, or a stick made with another
tool), use folder mode. It works on any OS with PowerShell:

```powershell
./windows/New-WindowsUsb.ps1 -ConfigPath ./config/windows.json -OutputPath ./out
```

### What ends up on the stick

```
autounattend.xml                                  answers for Windows Setup
sources\$OEM$\$1\OnOffBoarder\Install-Apps.ps1    copied to C:\OnOffBoarder by Setup
sources\$OEM$\$1\OnOffBoarder\apps.json
sources\$OEM$\$1\OnOffBoarder\Install-Updates.ps1
sources\$OEM$\$1\OnOffBoarder\updates.json
sources\$OEM$\$1\OnOffBoarder\updates\*.msu        only with offlinePackagesPath
```

At first logon, `Install-Apps.ps1` waits (up to 15 minutes) for winget and the
network, installs each app, and logs to `C:\OnOffBoarder\install-apps.log`. If
something fails you can rerun it by hand.

## Ubuntu

`ubuntu/New-UbuntuUsb.ps1` turns an Ubuntu ISO and a JSON config into a bootable
USB stick. When a PC boots from it, Ubuntu installs with Ubuntu's own
[autoinstall](https://canonical-subiquity.readthedocs-hosted.com/en/latest/reference/autoinstall-reference.html):
language, keyboard, time zone, disk layout and a local admin user, then installs
your **apt** packages and **snaps** during the install, and reboots.

It works with the server ISO and with the desktop ISO from 24.04 on. The server
ISO is the most tested route for fully unattended installs.

### 1. Write a config

```powershell
Copy-Item config/ubuntu.example.json config/ubuntu.json
```

The format follows the Windows config where it can (`computerName`, `timeZone`,
`account`, `disk.wipe`, `apps`), but the values are Linux style.

| Key | What it does | Default |
| --- | --- | --- |
| `computerName` | Host name (letters, digits, `-`) | `ubuntu` |
| `locale` | Linux locale, e.g. `sv_SE.UTF-8` | `en_US.UTF-8` |
| `keyboard.layout` / `.variant` | X keyboard layout, e.g. `se`, and variant, e.g. `nodeadkeys` | `us` / empty |
| `timeZone` | IANA time zone, e.g. `Europe/Stockholm` | `Etc/UTC` |
| `account.name` | Admin user (in the `sudo` group), lowercase | `admin` |
| `account.fullName` | Display name | same as `name` |
| `account.password` | Its password. Empty = you are prompted when building the stick | empty |
| `account.passwordHash` | Instead of `password`: a hash from `openssl passwd -6` | empty |
| `ssh.installServer` | Install OpenSSH server | `false` |
| `ssh.allowPassword` | Allow SSH password logins | `false` |
| `ssh.authorizedKeys` | Public keys (`ssh-ed25519 AAAA... you@pc`) | `[]` |
| `disk.wipe` | **Erase** the largest disk without asking | `false` |
| `disk.layout` | `lvm`, `direct` or `zfs` | `lvm` |
| `source` | Install source id, e.g. `ubuntu-desktop` (full) or `ubuntu-desktop-minimal`. Empty = the ISO's default | empty |
| `updates.level` | Updates the installer applies before the first boot: `all` or `security` (a plain string `"updates": "all"` also works) | `all` |
| `updates.offlinePackagesPath` | Folder with `.deb` files to put on the stick and install (relative to the config file). Empty = none | empty |
| `apps` | apt package names (`"git"`) or `{ "id": "code", "source": "snap", "classic": true, "channel": "stable" }` | `[]` |

The example config installs Ubuntu in English (`en_US.UTF-8`) with a Swedish
keyboard and time zone. Set `locale` to `sv_SE.UTF-8` for Swedish.

Find apt names with `apt search <name>` and snaps with `snap find <name>`.

**Updates.** With `updates.level` `all` (the default) the installer downloads
and applies every pending update before the first boot, so the PC starts fully
patched. Ubuntu's `unattended-upgrades` then keeps security updates coming.
Snaps refresh themselves. To put packages on the stick, download them (for
example `apt download <package>` on a machine with the same Ubuntu release)
into a folder and set `updates.offlinePackagesPath`. They are copied to
`onoffboarder/debs/` on the stick and installed at the end of the install with
`apt-get install`, which pulls any missing dependencies from the network.

> **`disk.wipe`.** With `false`, the installer stops once and asks
> *Continue with autoinstall?* before it touches a disk; type `yes`. With
> `true`, the stick adds `autoinstall` to the boot menu's kernel line and erases
> the **largest disk of any PC that boots from it**, with no prompt. Label it.

> The password is stored as a SHA-512 crypt hash in `autoinstall.yaml`. That is
> much better than plain text, but a weak password can still be guessed from
> it: treat the stick as secret.

### 2. Build the stick

On **Windows**, in an elevated PowerShell:

```powershell
Get-Disk | Where-Object BusType -eq USB    # note the disk number
.\ubuntu\New-UbuntuUsb.ps1 -IsoPath D:\ubuntu-24.04.3-live-server-amd64.iso -DiskNumber 2 -ConfigPath .\config\ubuntu.json
```

On **Linux**, with [PowerShell 7](https://learn.microsoft.com/powershell/scripting/install/install-ubuntu)
(`sudo snap install powershell --classic`):

```bash
lsblk -o NAME,TRAN,SIZE,MODEL               # note the device, e.g. /dev/sdb
sudo pwsh ./ubuntu/New-UbuntuUsb.ps1 -IsoPath ~/ubuntu-24.04.3-live-server-amd64.iso -Device /dev/sdb -ConfigPath ./config/ubuntu.json
```

Both refuse disks that are not on USB (override with `-AllowNonUsbDisk`), refuse
system disks (Windows) or mounted disks (Linux), and ask before erasing. They
create a GPT disk with one FAT32 partition so it boots on UEFI PCs, copy the ISO
onto it, write `autoinstall.yaml` at the root, and set the boot menu timeout to
5 seconds.

To only generate the file (a dry run, for inspection, a VM, or a stick made
with another tool), use folder mode. It works on any OS with PowerShell:

```powershell
./ubuntu/New-UbuntuUsb.ps1 -ConfigPath ./config/ubuntu.json -OutputPath ./out
```

Copy `out/autoinstall.yaml` to the root of a writable Ubuntu stick (next to the
`casper` folder). A stick written with `dd` or in Rufus' DD mode is read-only, so
use Rufus' ISO mode or Ventoy instead.

### What ends up on the stick

```
autoinstall.yaml       answers for the Ubuntu installer
boot/grub/grub.cfg     timeout 5 s; "autoinstall" kernel argument if disk.wipe is true
onoffboarder/debs/     .deb files, only with updates.offlinePackagesPath
(everything else from the ISO)
```

The installer logs to `/var/log/installer/` on the new system.

## Fedora, RHEL, Rocky Linux and AlmaLinux

`rhel/New-RhelUsb.ps1` does the same for the Red Hat family with a Kickstart
file (`config/rhel.example.json`). The stick boots on UEFI and, with syslinux,
on BIOS PCs. See [rhel/README.md](rhel/README.md).

## Tests

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser
Install-Module powershell-yaml -Scope CurrentUser
Invoke-Pester ./tests
```

CI runs the tests on Windows PowerShell 5.1, PowerShell 7 on Windows, and
PowerShell 7 on Linux. It also checks the generated `autoinstall.yaml` against
the installer's own JSON schema (`autoinstall-schema.json` from Subiquity).
The `ks.cfg` files are checked with `ksvalidator` from pykickstart for RHEL 8,
9 and 10 and Fedora 41 and 42.
