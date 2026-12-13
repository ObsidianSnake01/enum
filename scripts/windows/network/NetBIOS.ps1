[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Target,
    [ValidateSet('quick','full')][string]$Mode = 'quick',
    [ValidateRange(1,120)][int]$TimeoutSeconds = 8,
    [string]$ReportPath,
    [string]$CompareTo,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\..\reports\EnumReport.psm1') -Force
if ($Help) {
    Write-Output 'Usage: powershell -File NetBIOS.ps1 TARGET [-Mode quick|full] [-TimeoutSeconds 8] [-ReportPath report.json|report.csv]'
    exit 0
}
if ($CompareTo -and -not $ReportPath) { throw '-CompareTo requires -ReportPath so the new report can be saved.' }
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
            return [pscustomobject]@{ ExitCode=124; Lines=@('[command timed out]') }
        }
        $lines = @((Get-Content $stdout -ErrorAction SilentlyContinue) + (Get-Content $stderr -ErrorAction SilentlyContinue))
        [pscustomobject]@{ ExitCode=$process.ExitCode; Lines=$lines }
    } finally {
        if ($process) { $process.Dispose() }
        Remove-Item $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

$net = Get-Command net.exe -ErrorAction SilentlyContinue
$nbt = Get-Command nbtstat.exe -ErrorAction SilentlyContinue
if (-not $net -or -not $nbt) { throw 'Windows net.exe and nbtstat.exe are required.' }
Write-Output "`n== SMB shares: $Target =="
$shareResult = Invoke-LocalCommand -FilePath $net.Source -Arguments @('view', "\\$Target")
$shareResult.Lines | ForEach-Object { Write-Output $_ }
if ($shareResult.ExitCode -ne 0) { Write-Warning 'Share listing failed. Access may be denied or SMB may be unavailable.' }

Write-Output "`n== NetBIOS name table: $Target =="
$ip = $Target
$address = $null
if (-not [System.Net.IPAddress]::TryParse($Target, [ref]$address)) {
    try {
        $address = [System.Net.Dns]::GetHostAddresses($Target) | Where-Object AddressFamily -eq InterNetwork | Select-Object -First 1
        if ($address) { $ip = $address.IPAddressToString }
    } catch { }
}
if ($ip -match '^\d{1,3}(\.\d{1,3}){3}$') {
    $nameResult = Invoke-LocalCommand -FilePath $nbt.Source -Arguments @('-A', $ip)
    $nameResult.Lines | ForEach-Object { Write-Output $_ }
} else { $nameResult = [pscustomobject]@{ ExitCode=1; Lines=@() }; Write-Output '[No IPv4 address found; NetBIOS name lookup skipped.]' }
if ($nameResult.ExitCode -ne 0) { Write-Warning 'NetBIOS lookup failed. It may be disabled or filtered.' }

$sharePermissions = @()
if ($Mode -eq 'full') {
    $isLocal = $Target -in @('.', 'localhost', '127.0.0.1', $env:COMPUTERNAME)
    if ($isLocal) {
        try {
            foreach ($share in Get-SmbShare -ErrorAction Stop | Where-Object { -not $_.Special }) {
                $access = @(Get-SmbShareAccess -Name $share.Name -ErrorAction Stop |
                    Select-Object AccountName, AccessControlType, AccessRight)
                $sharePermissions += [pscustomobject]@{ Name=$share.Name; Path=$share.Path; Access=$access }
            }
        } catch { Write-Warning 'Local share permissions were unavailable.' }
    } else {
        Write-Output 'Detailed share permissions are collected in full mode for the local computer target.'
    }
}
$report = [pscustomobject]@{
    schemaVersion=1; reportType='smb-netbios-inventory'; generatedAt=[DateTime]::UtcNow.ToString('o')
    target=$Target; mode=$Mode; shareCommandExitCode=$shareResult.ExitCode; shareOutput=$shareResult.Lines
    nameTableExitCode=$nameResult.ExitCode; nameTableOutput=$nameResult.Lines; localSharePermissions=$sharePermissions
}
$report = Add-EnumComparison -Current $report -PreviousPath $CompareTo
if ($report.comparison) { Write-Output "Changed report fields: $($report.comparison.changedFields)" }
Write-EnumReport -Report $report -Path $ReportPath
if ($shareResult.ExitCode -ne 0 -or $nameResult.ExitCode -ne 0) { exit 1 }
