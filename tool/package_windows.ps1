[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Bundle,
    [Parameter(Mandatory)] [string] $OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Prevent compiler and signing subprocesses from inheriting signing secrets.
$pfx = $env:WIN_CERT_PFX
$password = $env:WIN_CERT_PASSWORD
$pin = $env:WIN_CERT_SHA256
Remove-Item Env:WIN_CERT_PFX, Env:WIN_CERT_PASSWORD -ErrorAction SilentlyContinue

$bundlePath = (Resolve-Path -LiteralPath $Bundle).Path
$outputPath = (New-Item -ItemType Directory -Force -Path $OutputDirectory).FullName
$installerSource = Join-Path $PSScriptRoot '../windows/installer/crispcloud.iss'
$installerName = 'crispcloud-windows-x64-setup'
$installerPath = Join-Path $outputPath "$installerName.exe"
$fixtureName = 'crispcloud-windows-upgrade-fixture'
$appPath = Join-Path $bundlePath 'crisp_cloud.exe'
$versionLine = Select-String -Path (Join-Path $PSScriptRoot '../pubspec.yaml') -Pattern '^version:\s+(\S+)\s*$'
if ($versionLine.Matches[0].Groups[1].Value -notmatch '^(\d+\.\d+\.\d+)(?:\+(\d+))?$') {
    throw 'Windows setup requires a three-part numeric application version and optional numeric build number.'
}
$version = $Matches[1] + '.' + ($Matches[2] ?? '0')
if ([version]$version -le [version]'0.0.0.0') {
    throw 'Application version must be newer than the upgrade fixture.'
}

$compiler = Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6/ISCC.exe'
if (!(Test-Path -LiteralPath $compiler -PathType Leaf)) {
    throw 'Inno Setup 6 is required to package CrispCloud.'
}

function Build-Installer([string] $InstallerVersion, [string] $OutputName) {
    & $compiler "/DBundleDir=$bundlePath" "/DAppVersion=$InstallerVersion" `
        "/DOutputDirPath=$outputPath" "/DOutputName=$OutputName" $installerSource
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup did not build the installer.' }
}

# Build a lower-version installer for first-installer releases and offline
# verification. This fixture stays private to the release workflow.
Build-Installer -InstallerVersion '0.0.0.0' -OutputName $fixtureName

$certificate = $null
$certificates = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
$store = $null
$addedCertificate = $false
$pfxBytes = $null
$isSigned = $false
try {
    $provided = @($pfx, $password, $pin) |
        Where-Object { ![string]::IsNullOrWhiteSpace($_) }
    if ($null -eq $provided) {
        Write-Host 'Windows signing inputs are absent. Packaging an unsigned app and installer.'
        if ((Get-AuthenticodeSignature -LiteralPath $appPath).Status -ne 'NotSigned') {
            throw 'Expected an unsigned input executable.'
        }
        Build-Installer -InstallerVersion $version -OutputName $installerName
        if ((Get-AuthenticodeSignature -LiteralPath $installerPath).Status -ne 'NotSigned') {
            throw 'Expected an unsigned output installer.'
        }
    } else {
        if (@($provided).Count -ne 3 -or $pin -notmatch '\A[0-9a-f]{64}\z') {
            throw 'Windows signing requires WIN_CERT_PFX, WIN_CERT_PASSWORD, and the WIN_CERT_SHA256 certificate pin.'
        }
        try {
            $pfxBytes = [Convert]::FromBase64String($pfx)
            $certificates.Import($pfxBytes, $password,
                [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::UserKeySet)
        } catch {
            throw 'Unable to import the configured Windows signing certificate.'
        } finally {
            $pfx = $null
            $password = $null
            $provided = $null
            if ($null -ne $pfxBytes) { [Array]::Clear($pfxBytes, 0, $pfxBytes.Length) }
        }
        $selected = @($certificates | Where-Object {
            $_.HasPrivateKey -and
            $_.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256) -eq $pin
        })
        if ($selected.Count -ne 1) { throw 'The Windows PFX does not contain the pinned signer and private key.' }
        $certificate = $selected[0]

        $store = [System.Security.Cryptography.X509Certificates.X509Store]::new('My', 'CurrentUser')
        $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        if ($store.Certificates.Find('FindByThumbprint', $certificate.Thumbprint, $false).Count -ne 0) {
            throw 'The Windows signing certificate already exists in the runner certificate store.'
        }
        $store.Add($certificate)
        $addedCertificate = $true

        $sdkRoot = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/bin'
        $sdk = Get-ChildItem -LiteralPath $sdkRoot -Directory |
            Where-Object {
                $_.Name -match '^\d+\.\d+\.\d+\.\d+$' -and
                (Test-Path -LiteralPath (Join-Path $_.FullName 'x64/signtool.exe') -PathType Leaf)
            } | Sort-Object -Property { [version]$_.Name } -Descending | Select-Object -First 1
        if ($null -eq $sdk) { throw 'Windows SDK SignTool was not found.' }
        $signTool = Join-Path $sdk.FullName 'x64/signtool.exe'

        function Set-WindowsSignature([string] $File) {
            & $signTool sign /s My /sha1 $certificate.Thumbprint /fd SHA256 `
                /tr http://timestamp.digicert.com /td SHA256 $File
            if ($LASTEXITCODE -ne 0) { throw 'Windows signing or timestamping failed.' }
            & $signTool verify /pa /all $File
            if ($LASTEXITCODE -ne 0) { throw 'Windows Authenticode verification failed.' }
            $signature = Get-AuthenticodeSignature -LiteralPath $File
            if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or
                $null -eq $signature.TimeStamperCertificate -or
                $signature.SignerCertificate.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256) -ne $pin) {
                throw 'Windows signature, timestamp or signer identity did not verify.'
            }
        }

        Set-WindowsSignature -File $appPath
        Build-Installer -InstallerVersion $version -OutputName $installerName
        Set-WindowsSignature -File $installerPath
        $isSigned = $true
    }
} finally {
    try {
        if ($addedCertificate) { $store.Remove($certificate) }
    } finally {
        if ($null -ne $store) { $store.Dispose() }
        foreach ($imported in $certificates) { $imported.Dispose() }
    }
}

Compress-Archive -Path "$bundlePath/*" -DestinationPath (Join-Path $outputPath 'crispcloud-windows-x64.zip')
[ordered]@{
    version = $version
    signed = $isSigned
    executable_sha256 = (Get-FileHash -LiteralPath $appPath -Algorithm SHA256).Hash
    portable_sha256 = (Get-FileHash -LiteralPath (Join-Path $outputPath 'crispcloud-windows-x64.zip') -Algorithm SHA256).Hash
    installer_sha256 = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash
    fixture_sha256 = (Get-FileHash -LiteralPath (Join-Path $outputPath "$fixtureName.exe") -Algorithm SHA256).Hash
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $outputPath 'windows-package.json') -Encoding utf8
