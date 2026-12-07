# OnOffBoarder

Scripts for making USB sticks that install an operating system unattended,
together with the apps you choose. Windows is supported today; Ubuntu is planned.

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

## Tests

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser
Invoke-Pester ./tests
```

CI runs the tests on Windows PowerShell 5.1, PowerShell 7 on Windows, and
PowerShell 7 on Linux.
