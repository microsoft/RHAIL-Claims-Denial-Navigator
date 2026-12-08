<#
.SYNOPSIS
    This script checks for the presence of Azure CLI and installs it if not already installed.

.DESCRIPTION
    The script performs the following tasks:
    1. Checks if Azure CLI is installed on the system.
    2. If Azure CLI is not installed, it downloads and verifies the Microsoft-signed installer.
    3. Installs Azure CLI and removes the temporary installer.

.EXAMPLE
    .\InstallAzureCLI.ps1

.NOTES
    Author: RHAIL Dev Team
    Date: 2025-03-06

    	
# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.
#>


#install necessary modules
# Check if Azure CLI is installed
if (Get-Command az -ErrorAction SilentlyContinue) {
    Write-Output "Azure CLI is already installed."
} else {
    Write-Output "Azure CLI is not installed. Installing now..."
    $installerDirectory = $null
    $installerLock = $null
    try {
        $temporaryPath = Join-Path ([System.IO.Path]::GetTempPath()) ("AzureCLI-" + [guid]::NewGuid())
        $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $directoryAcl = [System.Security.AccessControl.DirectorySecurity]::new()
        $directoryAcl.SetOwner($currentUser)
        $directoryAcl.SetAccessRuleProtection($true, $false)
        $directoryAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
            $currentUser, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        $directoryAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
            [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
            'ReadAndExecute', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        $directory = [System.IO.DirectoryInfo]::new($temporaryPath)
        # Apply the private ACL at creation, not after exposing an inherited writable directory.
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            [System.IO.FileSystemAclExtensions]::Create($directory, $directoryAcl)
        } else {
            $directory.Create($directoryAcl)
        }
        $installerDirectory = $directory

        $installerPath = Join-Path $installerDirectory.FullName 'AzureCLI.msi'
        Invoke-WebRequest -Uri 'https://aka.ms/installazurecliwindows' -OutFile $installerPath -ErrorAction Stop

        # Deny writes and deletion from signature verification until msiexec exits.
        $installerLock = [System.IO.File]::Open(
            $installerPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $signature = Get-AuthenticodeSignature -LiteralPath $installerPath -ErrorAction Stop
        if ($signature.Status -ne 'Valid' -or
            $null -eq $signature.SignerCertificate -or
            $signature.SignerCertificate.GetNameInfo(
                [System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) -ne 'Microsoft Corporation') {
            throw 'Azure CLI installer must have a valid Microsoft Corporation Authenticode signature.'
        }

        $msiexecPath = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        $installation = Start-Process -FilePath $msiexecPath -ArgumentList "/I `"$installerPath`" /quiet /norestart" -Wait -PassThru -ErrorAction Stop
        if ($installation.ExitCode -notin @(0, 3010)) {
            throw "Azure CLI installation failed with exit code $($installation.ExitCode)."
        }
        Write-Output "Azure CLI installation completed."
    } finally {
        if ($null -ne $installerLock) {
            $installerLock.Dispose()
        }
        if ($null -ne $installerDirectory) {
            Remove-Item -LiteralPath $installerDirectory.FullName -Recurse -Force -ErrorAction Stop
        }
    }
}

