[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Target,
    [ValidateSet('1','2c')][string]$Version = '2c',
    [ValidateSet('quick','full')][string]$Mode = 'quick',
    [string]$ReportPath,
    [string]$CompareTo,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\..\reports\EnumReport.psm1') -Force
if ($Help) {
    Write-Output 'Usage: powershell -File SNMP.ps1 TARGET [-Version 1|2c] [-Mode quick|full] [-ReportPath report.json|report.csv] [-CompareTo previous.json]'
    exit 0
}
if ($CompareTo -and -not $ReportPath) { throw '-CompareTo requires -ReportPath so the new report can be saved.' }
if (-not $Target) { $Target = Read-Host 'Target IP or hostname (authorized systems only)' }
if ($Target -notmatch '^[A-Za-z0-9.-]+$') { throw 'Enter one IP address or hostname without spaces or path characters.' }
$snmpwalk = Get-Command snmpwalk.exe -ErrorAction SilentlyContinue
if (-not $snmpwalk) { throw 'snmpwalk.exe was not found. Install Net-SNMP for Windows and add it to PATH.' }

$secure = Read-Host 'Read-only SNMP community (input hidden)' -AsSecureString
$pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try { $community = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
if (-not $community -or $community -match '[\r\n\s]') { throw 'Community must be nonempty and contain no whitespace.' }

$oldConfigPath = $env:SNMPCONFPATH
$configDirectory = Join-Path ([IO.Path]::GetTempPath()) ("enum-snmp-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $configDirectory | Out-Null
$configPath = $configDirectory.Replace('\','/')
$configFile = Join-Path $configDirectory 'snmp.conf'
[IO.File]::WriteAllText($configFile, "[snmp]`r`ndefCommunity $community`r`ndefVersion $Version`r`n", [Text.UTF8Encoding]::new($false))
$env:SNMPCONFPATH = $configPath

$queries = @(
    [pscustomobject]@{ Label='System name'; Oid='.1.3.6.1.2.1.1.5.0' },
    [pscustomobject]@{ Label='System description'; Oid='.1.3.6.1.2.1.1.1.0' },
    [pscustomobject]@{ Label='System uptime'; Oid='.1.3.6.1.2.1.1.3.0' },
    [pscustomobject]@{ Label='Network interfaces'; Oid='.1.3.6.1.2.1.2.2.1.2' },
    [pscustomobject]@{ Label='IP address table'; Oid='.1.3.6.1.2.1.4.20.1.1' }
)
if ($Mode -eq 'full') {
    $queries += @(
        [pscustomobject]@{ Label='System service flags'; Oid='.1.3.6.1.2.1.1.7.0' },
        [pscustomobject]@{ Label='Interface indexes'; Oid='.1.3.6.1.2.1.2.2.1.1' },
        [pscustomobject]@{ Label='Interface speeds'; Oid='.1.3.6.1.2.1.2.2.1.5' },
        [pscustomobject]@{ Label='Interface MAC addresses'; Oid='.1.3.6.1.2.1.2.2.1.6' },
        [pscustomobject]@{ Label='Interface operational status'; Oid='.1.3.6.1.2.1.2.2.1.8' },
        [pscustomobject]@{ Label='IPv4 route destinations'; Oid='.1.3.6.1.2.1.4.21.1.1' },
        [pscustomobject]@{ Label='Storage descriptions (when supported)'; Oid='.1.3.6.1.2.1.25.2.3.1.3' },
        [pscustomobject]@{ Label='Running process names (when permitted)'; Oid='.1.3.6.1.2.1.25.4.2.1.2' }
    )
}

$results = @()
$failed = $false
try {
    foreach ($query in $queries) {
        Write-Output "`n== $($query.Label) =="
        $lines = @(& $snmpwalk.Source -v $Version -t 3 -r 1 $Target $query.Oid 2>&1 | ForEach-Object { $_.ToString() })
        $exitCode = $LASTEXITCODE
        $lines | ForEach-Object { Write-Output $_ }
        $results += [pscustomobject]@{ label=$query.Label; oid=$query.Oid; exitCode=$exitCode; values=$lines }
        if ($exitCode -ne 0) { $failed = $true; Write-Warning 'Query failed. The agent may deny this OID or be unreachable.' }
    }
} finally {
    if ($null -eq $oldConfigPath) { Remove-Item Env:SNMPCONFPATH -ErrorAction SilentlyContinue }
    else { $env:SNMPCONFPATH = $oldConfigPath }
    Remove-Item -LiteralPath $configDirectory -Recurse -Force -ErrorAction SilentlyContinue
    $community = $null
}

$report = [pscustomobject]@{
    schemaVersion=1; reportType='snmp-inventory'; generatedAt=[DateTime]::UtcNow.ToString('o')
    target=$Target; version=$Version; mode=$Mode; queries=$results
}
$report = Add-EnumComparison -Current $report -PreviousPath $CompareTo
if ($report.comparison) { Write-Output "`nChanged report fields: $($report.comparison.changedFields)" }
Write-EnumReport -Report $report -Path $ReportPath
if ($failed) { exit 1 }
