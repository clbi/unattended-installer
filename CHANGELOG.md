# Changelog

All notable changes to OnOffBoarder. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/): a new major version means you may
have to change your configs.

Every stick records the version it was built with (in `onoffboarder-stick.json`
at its root, and in the install receipt), so you can always tell which release
a PC was set up with.

## [Unreleased]

## [1.2.0] - 2026-12-21

### Added

- `-SelectApps` lets you tick the apps in a list when you build a Windows stick.
  The list is `catalog/windows-apps.json`.
- A Windows stick can join a domain or Entra ID (`join`), run the organization's
  setup script (`setupScript`), use the built-in Administrator
  (`account.builtInAdministrator`), register an `organization` and choose the
  image by number (`imageIndex`).
- `Install-Apps.ps1 -MachineWide` installs the apps for all users as SYSTEM, and
  `-NoUpgrade` leaves installed apps alone. Failures get a readable message.

### Changed

- The Windows answer file is now a template, `windows/autounattend.template.xml`,
  that other projects can use too. Existing configs give the same answers.

### Fixed

- The apps, updates and receipt scripts stopped at once when Windows started them
  at first logon, because Windows PowerShell 5.1 did not give them the default
  paths. They now set the paths themselves.
- winget's output no longer ends up among the app results.

## [1.1.1] - 2026-12-08

### Fixed

- Ubuntu refused the example user `admin` ("reserved"), so the install stopped.
  The example configs and defaults now use `localadmin` (Windows, Ubuntu and
  Kickstart), and the Ubuntu config check now knows Subiquity's full list of
  reserved user names, so `-Validate` catches such a name before you build.
- Writing a stick on Windows no longer stops with "The disk has already been
  initialized" when the stick had a partition table. `Clear-Disk` can leave the
  disk MBR or GPT instead of RAW; the new shared `Initialize-UsbDisk` handles
  RAW, MBR and GPT and is used by the Windows, Ubuntu and Kickstart creators.

## [1.1.0] - 2026-12-07

### Added

- Kickstart USB creator for Fedora, RHEL, Rocky Linux and AlmaLinux
  (`rhel/New-RhelUsb.ps1`, `config/rhel.example.json`, `schemas/rhel.schema.json`):
  dnf packages, groups and Flatpaks, updates with `dnf upgrade` and
  `dnf-automatic`, offline `.rpm` files, UEFI and (with syslinux) BIOS boot,
  `-Validate` and `account.passwordFile`. CI checks `ks.cfg` with `ksvalidator`.

### Changed

- The example configs install in English (Windows `uiLanguage` `en-US`, Linux
  `locale` `en_US.UTF-8`). Keyboard, time zone and Windows formats stay Swedish.

## [1.0.0] - 2026-12-07

First versioned release.

### Added

- Windows USB creator (`windows/New-WindowsUsb.ps1`): unattended Windows 10/11
  install with a local admin account, apps with winget at first logon, and a
  folder mode for inspection or other tools.
- Ubuntu USB creator (`ubuntu/New-UbuntuUsb.ps1`): Ubuntu autoinstall with apt
  packages and snaps, from Windows or Linux.
- About 20 common Windows apps in the example config, switched off with
  `"enabled": false`.
- Updates: Windows Update at first logon (restarting until done), optional
  offline `.msu`/`.cab` packages; Ubuntu updates during the install and
  optional offline `.deb` packages.
- Install receipt: every Windows and Ubuntu install writes a receipt with the
  OS, patch level, apps and the stick version, and saves a copy to the
  `receipts` folder on the stick when it is plugged in. Failed Ubuntu installs
  save the installer logs there.
- `-Validate` on both creators: checks the config against a JSON schema
  (`schemas/`), finds misspelled keys, and looks up winget ids, apt packages
  and snaps online. Editors that know JSON Schema (such as VS Code) help you
  write configs through the new `$schema` key.
- Passwords without plain text: `account.passwordFile` (encrypted with Windows
  DPAPI, made with `tools/New-PasswordFile.ps1`), `tools/New-PasswordHash.ps1`
  for Ubuntu's `account.passwordHash`, and a warning when `account.password`
  is set. Windows: `account.forcePasswordChange`, and the auto logon password
  is removed from the registry after the first logon.
- VM test flow: `tests/vm/Start-HyperVTest.ps1` (Windows and Ubuntu on
  Hyper-V) and `tests/vm/Start-QemuTest.ps1` (Ubuntu on QEMU, ISO to receipt).
- `VERSION` file, this changelog, and a release workflow for tags.
