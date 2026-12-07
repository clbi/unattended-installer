#Requires -Version 5.1
<#
.SYNOPSIS
    Saves a password encrypted with Windows DPAPI, for account.passwordFile.
.DESCRIPTION
    Asks for the password twice and writes it encrypted to -Path. Only the same
    Windows user on the same PC can decrypt the file, so it is safe to keep
    next to the config, but it does not work on another PC: make a new file
    there.

    Then set "account": { "passwordFile": "admin.secret" } in the config (a
    relative path is relative to the config file) and leave "password" empty.
.EXAMPLE
    .\tools\New-PasswordFile.ps1 -Path .\config\admin.secret
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Path)

$ErrorActionPreference = 'Stop'
if ([System.Environment]::OSVersion.Platform -ne 'Win32NT') {
    throw 'Password files use Windows DPAPI and only work on Windows. On Linux, use tools/New-PasswordHash.ps1 for Ubuntu, or type the password when you build.'
}

function Get-Plain([securestring]$s) { ([System.Net.NetworkCredential]::new('', $s)).Password }

$first = Read-Host -AsSecureString 'Password'
$second = Read-Host -AsSecureString 'Same password again'
if ((Get-Plain $first) -cne (Get-Plain $second)) { throw 'The passwords do not match. Nothing was saved.' }
if (-not (Get-Plain $first)) { Write-Warning 'The password is empty.' }

$dir = Split-Path -Parent $Path
if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
ConvertFrom-SecureString -SecureString $first | Set-Content -LiteralPath $Path
Write-Host "Saved to $Path. Use it with: `"account`": { `"passwordFile`": `"$(Split-Path -Leaf $Path)`" }"
