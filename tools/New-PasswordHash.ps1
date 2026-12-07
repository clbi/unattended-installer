#Requires -Version 5.1
<#
.SYNOPSIS
    Prints a SHA-512 crypt hash of a password, for account.passwordHash in an
    Ubuntu config. Works on Windows and Linux, no openssl needed.
.DESCRIPTION
    Asks for the password twice (nothing is shown or saved) and prints the
    hash, the same format as "openssl passwd -6". Put it in the config as
        "account": { "passwordHash": "$6$..." }
    and leave "password" empty. The hash is not the password, but a weak
    password can still be guessed from it, so keep the config private anyway.
.EXAMPLE
    ./tools/New-PasswordHash.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'ubuntu') 'OnOffBoarder.Ubuntu.psm1') -Force

function Get-Plain([securestring]$s) { ([System.Net.NetworkCredential]::new('', $s)).Password }

$first = Read-Host -AsSecureString 'Password'
$second = Read-Host -AsSecureString 'Same password again'
$plain = Get-Plain $first
if ($plain -cne (Get-Plain $second)) { throw 'The passwords do not match.' }
if (-not $plain) { throw 'The password must not be empty.' }
ConvertTo-Sha512CryptHash -Password $plain
