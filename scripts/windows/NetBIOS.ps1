[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Target,
    [ValidateRange(1,120)][int]$TimeoutSeconds = 8,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
if ($Help) {
    Write-Output 'Usage: powershell -File NetBIOS.ps1 TARGET [-TimeoutSeconds 8]'
    exit 0
}
if (-not $Target) { $Target = Read-Host 'Target IP or hostname (authorized systems only)' }
if ($Target -notmatch '^[A-Za-z0-9.-]+$') { throw 'Enter one IP address or hostname without spaces or path characters.' }

function Invoke-LocalCommand([string]$FilePath, [string[]]$Arguments) {
    $stdout = [IO.Path]::GetTempFileName()
    $stderr = [IO.Path]::GetTempFileName()
    $process = $null
    try {
        $process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -PassThru `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            Write-Output '[command timed out]'
            return 124
        }
        if (Test-Path $stdout) { Get-Content $stdout }
        if (Test-Path $stderr) { Get-Content $stderr | ForEach-Object { Write-Output $_ } }
        return $process.ExitCode
    } finally {
        if ($process) { $process.Dispose() }
        Remove-Item $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

Write-Output "`n== SMB shares: $Target =="
$net = Get-Command net.exe -ErrorAction SilentlyContinue
if (-not $net) { throw 'net.exe was not found. Run this script on Windows.' }
$shareCode = Invoke-LocalCommand -FilePath $net.Source -Arguments @('view', "\\$Target")
if ($shareCode -ne 0) { Write-Warning 'Share listing failed. Access may be denied or SMB may be unavailable.' }

Write-Output "`n== NetBIOS name table: $Target =="
$nbt = Get-Command nbtstat.exe -ErrorAction SilentlyContinue
if (-not $nbt) { throw 'nbtstat.exe was not found.' }
$ip = $Target
$address = $null
if (-not [System.Net.IPAddress]::TryParse($Target, [ref]$address)) {
    try {
        $address = [System.Net.Dns]::GetHostAddresses($Target) |
            Where-Object AddressFamily -eq InterNetwork | Select-Object -First 1
        if ($address) { $ip = $address.IPAddressToString }
    } catch { }
}
if ($ip -match '^\d{1,3}(\.\d{1,3}){3}$') {
    $nameCode = Invoke-LocalCommand -FilePath $nbt.Source -Arguments @('-A', $ip)
} else {
    Write-Output '[No IPv4 address found; NetBIOS name lookup skipped.]'
    $nameCode = 1
}
if ($nameCode -ne 0) { Write-Warning 'NetBIOS lookup failed. It may be disabled or filtered.' }
if ($shareCode -ne 0 -or $nameCode -ne 0) { exit 1 }
