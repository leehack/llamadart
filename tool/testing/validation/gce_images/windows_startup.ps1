$ErrorActionPreference = 'Stop'
$version = '621.40'
$work = Join-Path $env:ProgramData 'llamadart-image-bake'
$marker = Join-Path $work 'driver-installed'
$installer = Join-Path $work 'nvidia-grid.exe'
$roots = Join-Path $work 'roots.sst'

try {
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    if (-not (Test-Path -LiteralPath $marker)) {
        $uri = 'https://storage.googleapis.com/nvidia-drivers-us-public/GRID/vGPU21.1/621.40_grid_win10_win11_server2022_server_2025_dch_64bit_international.exe'
        $expectedSha256 = '1b2ae7077bd624ad30dd4f974f00fe63223a19743c311aa70c80b9773514cbbc'
        curl.exe --fail --silent --show-error --location --retry 3 -o $installer $uri
        if ($LASTEXITCODE -ne 0) { throw "NVIDIA download failed ($LASTEXITCODE)" }
        if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ne $expectedSha256) {
            throw 'NVIDIA installer SHA-256 mismatch'
        }
        $install = Start-Process -FilePath $installer -ArgumentList '-s', '-noreboot' -Wait -PassThru
        if ($install.ExitCode -notin @(0, 3010)) {
            throw "NVIDIA installation failed ($($install.ExitCode))"
        }
        Remove-Item -LiteralPath $installer
        Set-Content -LiteralPath $marker -Value $version
        Restart-Computer -Force
        return
    }

    $driver = nvidia-smi.exe --query-gpu=driver_version --format=csv,noheader
    if ($LASTEXITCODE -ne 0 -or (@($driver).Count -ne 1) -or "$driver".Trim() -ne $version) {
        throw "NVIDIA driver $version did not initialize after reboot"
    }
    Write-Output "Verified NVIDIA driver $version"
    certutil.exe -generateSSTFromWU $roots | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Windows Update root export failed ($LASTEXITCODE)" }
    Import-Certificate -FilePath $roots -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
    if ((Get-Service sshd).Status -ne 'Running') { throw 'Google SSH service is not running' }
    Get-Command Get-FileHash, Register-ScheduledTask, Start-ScheduledTask, Get-ScheduledTask, Get-ScheduledTaskInfo | Out-Null
    $sysprep = (Get-Command GCESysprep).Source
    Remove-Item -LiteralPath $work -Recurse
    Write-Output 'LLAMADART_IMAGE_SETUP_COMPLETE'
    & $sysprep
    if ($LASTEXITCODE -ne 0) { throw "GCESysprep failed ($LASTEXITCODE)" }
} catch {
    Write-Output "LLAMADART_IMAGE_SETUP_FAILED: $($_.Exception.Message)"
    exit 1
}
