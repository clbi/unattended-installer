# OnOffBoarder

Scripts for making USB sticks that install an operating system unattended,
together with the apps you choose. Supports Windows 10/11, Ubuntu (20.04 or
newer, server or desktop) and Fedora, RHEL, Rocky Linux and AlmaLinux (Kickstart).

The current version is in [`VERSION`](VERSION); see [`CHANGELOG.md`](CHANGELOG.md)
for what changed. Download a release from the
[Releases page](https://github.com/clbi/unattended-installer/releases), or clone
the repository.

**Contents:** [Admin guide: from ISO to a finished PC](#admin-guide-from-iso-to-a-finished-pc) ·
[Windows](#windows) · [Ubuntu](#ubuntu) ·
[Fedora, RHEL, Rocky, Alma](#fedora-rhel-rocky-linux-and-almalinux) · [Passwords](#passwords) ·
[Checking a config](#checking-a-config--validate) · [Receipts and logs](#install-receipts-and-logs) ·
[Troubleshooting](#troubleshooting) · [Testing in a VM](#testing-in-a-vm) ·
[Versions and releases](#versions-and-releases) · [Tests](#tests)

## Admin guide: from ISO to a finished PC

You need a PC with PowerShell (Windows PowerShell 5.1 is enough on Windows;
PowerShell 7 on Linux), the OS's ISO file, and a USB stick of 8 GB or more
(16 GB for Windows). Building a stick **erases** it.

1. **Get the ISO.** Windows: the
   [Media Creation Tool](https://www.microsoft.com/software-download/windows11)
   ("Download ISO") or your volume licensing portal. Ubuntu:
   [ubuntu.com/download](https://ubuntu.com/download) (the server ISO is the
   most reliable for unattended installs).
2. **Write a config.** Copy the example and edit it:
   ```powershell
   Copy-Item config\windows.example.json config\windows.json    # or ubuntu.example.json
   ```
   Open it in VS Code to get suggestions and checks while you type (the
   `$schema` key points the editor at `schemas/`). Leave the password empty;
   see [Passwords](#passwords).
3. **Check the config.**
   ```powershell
   .\windows\New-WindowsUsb.ps1 -Validate -ConfigPath .\config\windows.json
   ```
   Fix every `ERROR` line. `WARNING` lines are things to think about.
4. **Try it in a VM** (recommended after every config change):
   [Testing in a VM](#testing-in-a-vm).
5. **Build the stick.** In an elevated PowerShell:
   ```powershell
   Get-Disk | Where-Object BusType -eq USB    # note the disk number
   .\windows\New-WindowsUsb.ps1 -IsoPath D:\Win11.iso -DiskNumber 2 -ConfigPath .\config\windows.json
   ```
   Label the stick with the config name and the version the script printed,
   especially if `disk.wipe` is true.
6. **Install.** Boot the PC from the stick in UEFI mode (usually F12, F11 or
   Esc at power on; Secure Boot can stay on). Leave the stick in until the
   install is completely done, so the PC can save its receipt on it.
   - Windows: Setup runs without questions, logs in once, installs the apps,
     then the updates (restarting a few times), then writes the receipt. Allow
     30 to 90 minutes.
   - Ubuntu: the installer runs (type `yes` once if `disk.wipe` is false),
     installs updates and apps, writes the receipt, and restarts. Allow 15 to
     40 minutes.
7. **Check the receipt.** On the stick, `receipts\<computer>.txt` (Windows) or
   `receipts/<computer>-receipt.txt` (Ubuntu) lists the OS, patch level and
   every app with its result. The same file is on the PC: see
   [Receipts and logs](#install-receipts-and-logs).
8. **Hand over.** Change the admin password (or use
   `account.forcePasswordChange` on Windows), and if anything failed, see
   [Troubleshooting](#troubleshooting).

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
| `account.name` | Local administrator account | `localadmin` |
| `account.password` | Its password **in plain text**. Empty = you are prompted when building the stick (recommended) | empty |
| `account.passwordFile` | Instead of `password`: an encrypted password file, see [Passwords](#passwords) | empty |
| `account.autoLogon` | Log in once automatically so apps install without you | `true` |
| `account.forcePasswordChange` | Make the user pick a new password at the first normal sign-in, so the password on the stick only works once | `false` |
| `disk.wipe` | **Erase** disk `disk.id` and install there without asking | `false` |
| `disk.id` | Disk number to erase when `disk.wipe` is true | `0` |
| `bypassHardwareChecks` | Skip Windows 11 TPM / Secure Boot / RAM checks | `false` |
| `updates.windowsUpdate` | Run Windows Update after the apps, restarting as needed until nothing is left | `true` |
| `updates.includeDrivers` | Also install driver updates from Windows Update | `false` |
| `updates.maxRounds` | Most update rounds (each may restart the PC), 1-20 | `5` |
| `updates.offlinePackagesPath` | Folder with `.msu` / `.cab` update files to put on the stick (relative to the config file). Empty = none | empty |
| `organization` | Who the PC is registered to | empty |
| `imageIndex` | Image number in the ISO instead of `edition`, for ISOs that take no product key (Enterprise Evaluation: `1`) | `0` |
| `account.builtInAdministrator` | Set the built-in Administrator's password instead of creating `account.name`, see [Joining an organization](#joining-an-organization) | `false` |
| `join.*` | `type` (`none`, `domain` or `entra`), `domain`, `user`, `password` | `none` |
| `setupScript.*` | `url`, `sha256` and `arguments` of a script to run during Setup | empty |
| `apps` | winget ids (`"7zip.7zip"`) or `{ "id": "...", "source": "winget" \| "msstore", "enabled": true }`. Apps with `"enabled": false` are skipped | `[]` |

Find winget ids with `winget search <name>`. The example config lists about 20
common apps with `"enabled": false`; set one to `true` (or remove the flag) to
install it. JSON has no comments, so this flag is how you switch apps off.

> **Careful with `disk.wipe: true`.** A stick built with it erases the target
> disk of *any* PC that boots from it, with no prompt. Label it.

> The password is stored base64 encoded in `autounattend.xml` (the same way
> Windows System Image Manager does it). That is not encryption: treat the stick
> as secret. See [Passwords](#passwords) for how to keep it out of your config
> and make it single use.

**Choosing apps from a list.** Add `-SelectApps` when you build the stick to
tick apps in a list instead of editing the config. The list is
[`catalog/windows-apps.json`](catalog/windows-apps.json); any other winget id
can be typed in too.

### Joining an organization

A stick can also hand the PC over to an organization:

- `join.type` `domain` joins an Active Directory domain during Setup, with an
  account that may join computers. The password is in the config and on the
  stick, so do not use an administrator for it.
- `join.type` `entra` leaves the sign-in page in Windows' first-start guide, so
  that the user signs in with their work account and the PC joins Entra ID.
- `setupScript` is a PowerShell script on the organization's own web server. It
  is fetched and run as SYSTEM during Setup, if it has the right SHA-256. Use it
  to install the organization's CA and client management.
- `account.builtInAdministrator` sets a password for the built-in Administrator
  and creates no local account. Nobody signs in automatically then, so `apps`
  must be empty and `updates.windowsUpdate` `false`: client management installs
  them. `entra` needs this setting.

[EmergencyCompany](https://github.com/clbi/EmergencyCompany) makes such a config
for you, on its Computers page.

**Using the parts in other projects.** Three files are meant to be shared:
`windows/autounattend.template.xml` (the answer file; the syntax is described in
`Expand-AnswerTemplate`), `catalog/windows-apps.json` and
`windows/payload/Install-Apps.ps1`, which with `-MachineWide` installs the apps
for all users as SYSTEM. Changing the template's values or the script's
parameters and result file affects those projects too.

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
autounattend.xml                                        answers for Windows Setup
onoffboarder-stick.json                                 version the stick was built with; marks the stick
receipts\                                              install receipts, added by the PCs you install
sources\$OEM$\$1\OnOffBoarder\Install-Apps.ps1          copied to C:\OnOffBoarder by Setup
sources\$OEM$\$1\OnOffBoarder\apps.json
sources\$OEM$\$1\OnOffBoarder\Install-Updates.ps1
sources\$OEM$\$1\OnOffBoarder\updates.json
sources\$OEM$\$1\OnOffBoarder\Write-InstallReceipt.ps1
sources\$OEM$\$1\OnOffBoarder\build.json
sources\$OEM$\$1\OnOffBoarder\updates\*.msu              only with offlinePackagesPath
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
| `account.name` | Admin user (in the `sudo` group), lowercase. Ubuntu refuses system names such as `admin`, `root` and `sudo`; `-Validate` checks this | `localadmin` |
| `account.fullName` | Display name | same as `name` |
| `account.password` | Its password **in plain text**. Empty = you are prompted when building the stick | empty |
| `account.passwordHash` | Instead of `password`: a hash from `tools/New-PasswordHash.ps1` or `openssl passwd -6` (recommended) | empty |
| `account.passwordFile` | Instead of `password`: an encrypted password file (Windows build PCs only), see [Passwords](#passwords) | empty |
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

To only generate the files (a dry run, for inspection, a VM, or a stick made
with another tool), use folder mode. It works on any OS with PowerShell:

```powershell
./ubuntu/New-UbuntuUsb.ps1 -ConfigPath ./config/ubuntu.json -OutputPath ./out
```

Copy `out/autoinstall.yaml` and `out/onoffboarder-stick.json` to the root of a
writable Ubuntu stick (next to the `casper` folder). A stick written with `dd` or in Rufus' DD mode is read-only, so
use Rufus' ISO mode or Ventoy instead.

### What ends up on the stick

```
autoinstall.yaml          answers for the Ubuntu installer
onoffboarder-stick.json   version the stick was built with; marks the stick
receipts/                 install receipts (and logs of failed installs), added by the PCs you install
boot/grub/grub.cfg        timeout 5 s; "autoinstall" kernel argument if disk.wipe is true
onoffboarder/debs/        .deb files, only with updates.offlinePackagesPath
(everything else from the ISO)
```

The installer logs to `/var/log/installer/` on the new system.

## Fedora, RHEL, Rocky Linux and AlmaLinux

`rhel/New-RhelUsb.ps1` does the same for the Red Hat family with a Kickstart
file (`config/rhel.example.json`). The stick boots on UEFI and, with syslinux,
on BIOS PCs. See [rhel/README.md](rhel/README.md).

## Passwords

Every install creates a local admin account, so the stick has to carry its
password in some form. Keep it out of your config files and off GitHub:

| Way | Windows | Ubuntu | What is stored |
| --- | --- | --- | --- |
| Type it when you build (leave `password` empty) | yes | yes | nothing in the config |
| `-Password (Read-Host -AsSecureString)` | yes | yes | nothing in the config (for scripts) |
| `account.passwordFile` | yes | yes, when you build on Windows | an encrypted file next to the config |
| `account.passwordHash` | no | yes | a SHA-512 hash, not the password |
| `account.password` | yes (warns) | yes (warns) | the password in plain text |

**Password file** (Windows build PCs). Make it once:

```powershell
.\tools\New-PasswordFile.ps1 -Path .\config\admin.secret
```

and set `"account": { "passwordFile": "admin.secret" }` (relative to the
config). It is encrypted with Windows DPAPI, so only your Windows user on that
PC can read it; on another PC, make a new one. `*.secret` is git-ignored.

**Password hash** (Ubuntu). `./tools/New-PasswordHash.ps1` asks for the
password and prints a hash for `account.passwordHash`, on Windows or Linux.

**On the stick.** Windows Setup cannot take a hash, so `autounattend.xml` holds
the password base64 encoded (not encrypted). Ubuntu's `autoinstall.yaml` holds
the hash. Either way, treat the stick as secret and:

- On Windows, set `account.forcePasswordChange: true`: the user must pick a
  new password at the first normal sign-in, so the one on the stick only works
  once. (The automatic first logon still works.)
- OnOffBoarder removes the auto logon password that Windows leaves in the
  registry (`Winlogon\DefaultPassword`) right after the first logon.
- Do not leave a stick with `disk.wipe: true` lying around.

## Checking a config (-Validate)

```powershell
.\windows\New-WindowsUsb.ps1 -Validate -ConfigPath .\config\windows.json
./ubuntu/New-UbuntuUsb.ps1 -Validate -ConfigPath ./config/ubuntu.json
```

It changes nothing and checks:

- that the file is valid JSON and matches `schemas/windows.schema.json` or
  `schemas/ubuntu.schema.json`. Misspelled keys are errors, with a
  suggestion (`account.pasword: unknown key, it would be ignored. Did you mean
  'password'?`), because the scripts would otherwise silently ignore them;
- every value, with the same rules the build uses;
- that each **winget id** exists (with `winget` if it is installed, which also
  checks `msstore` ids; otherwise in the public winget-pkgs repository, where
  ids are case sensitive), and that each **apt package** and **snap** exists
  in Ubuntu's archive and the Snap Store;
- risky settings, as warnings: a plain text password, `disk.wipe: true`,
  SSH password logins, an empty offline packages folder.

Exit code 0 means ready, 1 means errors, so you can use it in scripts and CI.
Add `-SkipOnlineChecks` when you are offline.

## Install receipts and logs

Every install writes a receipt: which PC, which OS version and **patch level**
(Windows build and UBR such as `26100.2605`, or for Ubuntu the number of
pending updates), every app with its result, and the OnOffBoarder version the
stick was built with. If the stick is still plugged in, a copy goes to its
`receipts` folder, so one stick collects the receipts of all the PCs you set up.

| What | Windows | Ubuntu |
| --- | --- | --- |
| Receipt on the PC | `C:\OnOffBoarder\receipt.txt` and `receipt.json` | `/var/log/onoffboarder/receipt.txt` |
| Receipt on the stick | `receipts\<computer>.txt` and `.json` | `receipts/<computer>-receipt.txt` |
| App installs | `C:\OnOffBoarder\install-apps.log` | `/var/log/installer/curtin-install.log` |
| Updates | `C:\OnOffBoarder\install-updates.log` | `/var/log/installer/curtin-install.log` |
| Setup / installer | `C:\Windows\Panther\setupact.log`, `setuperr.log` | `/var/log/installer/` |
| Failed install | `X:\Windows\Panther\setupact.log` (Shift+F10 during Setup) | `receipts/<computer>-installer-logs.tar.gz` on the stick |
| What the stick was built with | `onoffboarder-stick.json` on the stick, `C:\OnOffBoarder\build.json` | `onoffboarder-stick.json` on the stick, `/etc/onoffboarder/build.txt` |

Windows writes the receipt at the end of the first logon and again when the
updates are done, so the copy on the stick is complete once the PC stops
restarting. Write it again by hand at any time with
`C:\OnOffBoarder\Write-InstallReceipt.ps1` (Windows) or
`sudo onoffboarder-receipt write` (Ubuntu).

On Ubuntu the stick is mounted read-only during the install; the receipt
script remounts it to write the receipt. If your firmware or stick does not
allow that, the receipt is still on the PC.

## Troubleshooting

| Problem | Likely cause | What to do |
| --- | --- | --- |
| The PC does not boot from the stick | Legacy/CSM boot, or the stick is not first in the boot order | Use the one-time boot menu (F12, F11, Esc) and pick the **UEFI** entry for the stick. The sticks only boot in UEFI mode. |
| Windows Setup asks for the language, disk or key | `autounattend.xml` was not found, or a value was wrong | Run `-Validate`. Check that `autounattend.xml` is at the root of the stick. For the disk, set `disk.wipe` or pick it by hand. |
| "This PC can't run Windows 11" | No TPM 2.0 / Secure Boot / enough RAM | Enable TPM and Secure Boot in the firmware, or set `bypassHardwareChecks: true`. |
| Windows says "Windows could not parse or process unattend answer file" | A value Windows rejects (often `timeZone`, `edition` or `productKey`) | Check the names with `tzutil /l` and `dism /Get-WimInfo /WimFile:D:\sources\install.wim` (or `install.esd`). |
| Setup erased the wrong disk | `disk.id` is not the internal disk on that model | Find the number in Setup with Shift+F10, `diskpart`, `list disk`. Use `disk.wipe: false` on mixed hardware. |
| Apps are missing | No network at first logon, winget not ready within 15 minutes, or a wrong id | Look in the receipt and `install-apps.log`. Run `-Validate` to check the ids. Rerun `C:\OnOffBoarder\Install-Apps.ps1` as admin. |
| An app shows exit code 1603 or similar | The app's own installer failed | Install it by hand and read its log. Some apps need a reboot first: run `Install-Apps.ps1` again after a restart. |
| The PC keeps restarting for updates | Normal: one restart per update round, up to `updates.maxRounds` | Wait. The receipt says `up to date` when finished. Lower `maxRounds` to stop sooner. |
| `Windows Update: skipped: no network` in the receipt | No network or DNS during first logon | Plug in a cable (Wi-Fi is not set up during install) and run `C:\OnOffBoarder\Install-Updates.ps1`. |
| Ubuntu stops at "Continue with autoinstall?" | Normal with `disk.wipe: false` | Type `yes`, or set `disk.wipe: true` for hands-free installs. |
| Ubuntu installer shows the language menu | `autoinstall.yaml` was not found, or the stick is read-only | It must be at the root of the stick, next to `casper`. Do not write the stick with `dd` or Rufus' DD mode. |
| Ubuntu install fails ("An error occurred") | A package name, network or disk problem | Read `receipts/<computer>-installer-logs.tar.gz` on the stick (or `/var/log/installer/` from the installer shell). Run `-Validate`. |
| No receipt on the stick | The stick was removed early, or (Ubuntu) it could not be remounted writable | The receipt is still on the PC; see the table above. |
| `Could not decrypt the password file` | The file was made by another Windows user or PC | Make a new one with `tools/New-PasswordFile.ps1`. |
| `-Validate` cannot check winget ids | No winget and no internet access to github.com | Run it on a PC with winget, or add `-SkipOnlineChecks`. |

## Testing in a VM

Try every config change in a virtual machine before you use it on real PCs.

**Windows or Ubuntu on Hyper-V** (Windows 10/11 Pro with Hyper-V, elevated
PowerShell):

```powershell
.\tests\vm\Start-HyperVTest.ps1 -Os windows -IsoPath D:\Win11.iso -ConfigPath .\config\windows.json
```

It builds a virtual stick (a VHDX) with the real creator script, creates a
Generation 2 VM with UEFI, Secure Boot, a TPM (Windows) and an empty 64 GB
disk, boots it from the stick and opens the console. The system disk is disk
0, so use `disk.id: 0` with `disk.wipe`. When the install is done:

```powershell
Stop-VM OnOffBoarder-windows -TurnOff
.\tests\vm\Start-HyperVTest.ps1 -Os windows -CollectReceipts    # prints the receipt
.\tests\vm\Start-HyperVTest.ps1 -Os windows -Remove             # deletes the VM
```

The VM uses the `Default Switch` for network (`-SwitchName` to change it).

**Ubuntu on QEMU** (Linux, PowerShell 7):

```bash
sudo apt install qemu-system-x86 qemu-utils ovmf xorriso dosfstools mtools
./tests/vm/Start-QemuTest.ps1 -IsoPath ~/ubuntu-24.04.3-live-server-amd64.iso -ConfigPath ./config/ubuntu.json
```

It installs to a disk image in `vm-test/ubuntu/` (git-ignored), passing
`autoinstall.yaml` on a small seed disk instead of a stick, and prints the
receipt when the installer finishes. Add `-Boot` to start the installed system
afterwards, and `-Headless` to run it in the terminal. Offline `.deb` packages
are not used in this test.

## Versions and releases

The version is in `VERSION` and follows [semantic versioning](https://semver.org/).
Each build prints it (`OnOffBoarder 1.0.0 (abc1234), built ... from windows.json`,
with the git commit when you build from a clone) and stores it on the stick in
`onoffboarder-stick.json`, in a comment at the top of `autounattend.xml` and
`autoinstall.yaml`, and in every install receipt. A `-dirty` commit means the
stick was built from changed files.

To release: add the changes under a new heading in `CHANGELOG.md`, set
`VERSION`, merge, then tag:

```bash
git tag v1.1.0 && git push origin v1.1.0
```

The Release workflow checks that the tag matches `VERSION` and `CHANGELOG.md`,
and publishes a GitHub release with the changelog notes and a zip of the scripts.

## Tests

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser
Install-Module powershell-yaml -Scope CurrentUser
Invoke-Pester ./tests
```

CI runs the tests on Windows PowerShell 5.1, PowerShell 7 on Windows, and
PowerShell 7 on Linux, and runs `-Validate` on the example configs. It also
checks the generated `autoinstall.yaml` against the installer's own JSON schema
(`autoinstall-schema.json` from Subiquity), checks `schemas/` and the example
configs with a full JSON Schema validator, and runs the Ubuntu receipt script
through shellcheck and on a real Ubuntu runner.
The `ks.cfg` files are checked with `ksvalidator` from pykickstart for RHEL 8,
9 and 10 and Fedora 41 and 42.
