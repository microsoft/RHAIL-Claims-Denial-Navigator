# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

BeforeAll {
    $script:installerScript = Join-Path $PSScriptRoot '..\InstallAzureCLI.ps1'
}

Describe 'Azure CLI installer' {
    BeforeEach {
        $script:downloadPath = $null
        $script:signatureStatus = 'Valid'
        $script:publisher = 'Microsoft Corporation'
        $script:exitCode = 0

        Mock Get-Command { $null } -ParameterFilter { $Name -eq 'az' }
        Mock Invoke-WebRequest {
            $script:downloadPath = $OutFile
            [System.IO.File]::WriteAllText($OutFile, 'Test installer')
        }
        Mock Get-AuthenticodeSignature {
            $certificate = [pscustomobject]@{}
            $certificate | Add-Member -MemberType ScriptMethod -Name GetNameInfo -Value { $script:publisher }
            [pscustomobject]@{ Status = $script:signatureStatus; SignerCertificate = $certificate }
        }
        Mock Start-Process {
            [pscustomobject]@{ ExitCode = $script:exitCode }
        }
    }

    It 'does nothing when Azure CLI is already installed' {
        Mock Get-Command { [pscustomobject]@{ Name = 'az' } } -ParameterFilter { $Name -eq 'az' }

        . $script:installerScript | Should -Be 'Azure CLI is already installed.'

        Should -Invoke Invoke-WebRequest -Times 0
        Should -Invoke Start-Process -Times 0
    }

    It 'installs a verified MSI from a private directory while preventing writes and replacement' {
        Mock Get-AuthenticodeSignature {
            $LiteralPath | Should -Be $script:downloadPath
            $acl = Get-Acl -LiteralPath (Split-Path $LiteralPath)
            $acl.AreAccessRulesProtected | Should -BeTrue
            $rules = $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])
            $rules.Count | Should -Be 2
            $rules.IdentityReference.Value | Should -Contain ([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
            $rules.IdentityReference.Value | Should -Contain 'S-1-5-18'
            { [System.IO.File]::OpenWrite($LiteralPath).Dispose() } | Should -Throw
            { [System.IO.File]::Delete($LiteralPath) } | Should -Throw
            $certificate = [pscustomobject]@{}
            $certificate | Add-Member -MemberType ScriptMethod -Name GetNameInfo -Value { 'Microsoft Corporation' }
            [pscustomobject]@{ Status = 'Valid'; SignerCertificate = $certificate }
        }
        Mock Start-Process {
            $FilePath | Should -Be (Join-Path $env:SystemRoot 'System32\msiexec.exe')
            $ArgumentList | Should -Be "/I `"$script:downloadPath`" /quiet /norestart"
            $Wait | Should -BeTrue
            $PassThru | Should -BeTrue
            { [System.IO.File]::OpenWrite($script:downloadPath).Dispose() } | Should -Throw
            { [System.IO.File]::Delete($script:downloadPath) } | Should -Throw
            [pscustomobject]@{ ExitCode = 0 }
        }

        . $script:installerScript | Should -Contain 'Azure CLI installation completed.'

        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://aka.ms/installazurecliwindows' -and $ErrorAction -eq 'Stop'
        }
        Should -Invoke Get-AuthenticodeSignature -Times 1 -Exactly
        Should -Invoke Start-Process -Times 1 -Exactly
        Test-Path -LiteralPath (Split-Path $script:downloadPath) | Should -BeFalse
    }

    It 'rejects a signature with status <Status>' -TestCases @(
        @{ Status = 'NotSigned' }
        @{ Status = 'HashMismatch' }
        @{ Status = 'NotTrusted' }
        @{ Status = 'UnknownError' }
    ) {
        param($Status)
        $script:signatureStatus = $Status

        { . $script:installerScript } | Should -Throw '*valid Microsoft Corporation Authenticode signature*'

        Should -Invoke Start-Process -Times 0
        Test-Path -LiteralPath (Split-Path $script:downloadPath) | Should -BeFalse
    }

    It 'rejects a valid signature from another publisher' {
        $script:publisher = 'Another Publisher'

        { . $script:installerScript } | Should -Throw '*valid Microsoft Corporation Authenticode signature*'

        Should -Invoke Start-Process -Times 0
    }

    It 'rejects a missing signer certificate' {
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = $null } }

        { . $script:installerScript } | Should -Throw '*valid Microsoft Corporation Authenticode signature*'

        Should -Invoke Start-Process -Times 0
    }

    It 'does not use a pre-planted working-directory MSI when download fails' {
        $plantedPath = Join-Path $TestDrive 'AzureCLI.msi'
        Set-Content -LiteralPath $plantedPath -Value 'Pre-planted installer'
        Mock Invoke-WebRequest {
            $script:downloadPath = $OutFile
            [System.IO.File]::WriteAllText($OutFile, 'Partial download')
            throw 'Download failed'
        }
        Push-Location $TestDrive
        try {
            { . $script:installerScript } | Should -Throw '*Download failed*'
        } finally {
            Pop-Location
        }

        $script:downloadPath | Should -Not -Be $plantedPath
        Get-Content -LiteralPath $plantedPath | Should -Be 'Pre-planted installer'
        Should -Invoke Get-AuthenticodeSignature -Times 0
        Should -Invoke Start-Process -Times 0
        Test-Path -LiteralPath (Split-Path $script:downloadPath) | Should -BeFalse
    }

    It 'does not download or install if the private directory cannot be created' {
        $script:blockingPath = Join-Path $TestDrive 'blocking-file'
        Set-Content -LiteralPath $script:blockingPath -Value 'Not a directory'
        Mock Join-Path {
            [System.IO.Path]::Combine($script:blockingPath, $ChildPath)
        } -ParameterFilter { $ChildPath -like 'AzureCLI-*' }

        { . $script:installerScript } | Should -Throw

        Should -Invoke Invoke-WebRequest -Times 0
        Should -Invoke Start-Process -Times 0
    }

    It 'cleans up when signature verification throws' {
        Mock Get-AuthenticodeSignature { throw 'Signature verification failed' }

        { . $script:installerScript } | Should -Throw '*Signature verification failed*'

        Should -Invoke Start-Process -Times 0
        Test-Path -LiteralPath (Split-Path $script:downloadPath) | Should -BeFalse
    }

    It 'accepts successful installation requiring a reboot without forcing one' {
        $script:exitCode = 3010

        . $script:installerScript | Should -Contain 'Azure CLI installation completed.'

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { $ArgumentList -like '*/norestart' }
    }

    It 'reports installer failure and removes the installer' {
        $script:exitCode = 1603

        { . $script:installerScript } | Should -Throw '*exit code 1603*'

        Test-Path -LiteralPath (Split-Path $script:downloadPath) | Should -BeFalse
    }

    It 'cleans up when the installer cannot be launched' {
        Mock Start-Process { throw 'Cannot launch msiexec' }

        { . $script:installerScript } | Should -Throw '*Cannot launch msiexec*'

        Test-Path -LiteralPath (Split-Path $script:downloadPath) | Should -BeFalse
    }
}
