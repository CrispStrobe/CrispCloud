param(
    [Parameter(Mandatory)]
    [string]$Archive
)

$ErrorActionPreference = 'Stop'
$root = Join-Path ([System.IO.Path]::GetTempPath()) "crisp-startup-$([guid]::NewGuid())"
$process = $null
try {
    Expand-Archive -LiteralPath $Archive -DestinationPath $root
    foreach ($file in @('crisp_cloud.exe', 'flutter_windows.dll', 'data/app.so', 'data/icudtl.dat')) {
        $path = Join-Path $root $file
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -eq 0) {
            throw "Windows package is missing $file or it is empty"
        }
    }

    $process = Start-Process -FilePath (Join-Path $root 'crisp_cloud.exe') -WorkingDirectory $root -PassThru
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $windowAppeared = $null
    while ($clock.Elapsed.TotalSeconds -lt 60) {
        $process.Refresh()
        if ($process.HasExited) { throw "CrispCloud quit during startup (exit code $($process.ExitCode))" }

        # The runner shows this window from the Flutter next-frame callback.
        if ($process.MainWindowHandle -ne [IntPtr]::Zero -and $process.Responding) {
            if ($null -eq $windowAppeared) { $windowAppeared = $clock.Elapsed }
            if (($clock.Elapsed - $windowAppeared).TotalSeconds -ge 5) {
                Write-Host 'The packaged CrispCloud window appeared and remained responsive.'
                exit 0
            }
        } else {
            $windowAppeared = $null
        }
        Start-Sleep -Milliseconds 500
    }
    throw 'The packaged CrispCloud app did not show a responsive window within 60 seconds'
} finally {
    if ($null -ne $process) {
        if (!$process.HasExited) {
            $process.Kill()
            if (!$process.WaitForExit(5000)) { throw 'CrispCloud did not stop after the startup smoke' }
        }
        $process.Dispose()
    }
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
