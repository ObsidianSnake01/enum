[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Target,
    [ValidateSet('1','2c')][string]$Version = '2c',
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
if ($Help) {
    Write-Output 'Usage: powershell -File SNMP.ps1 TARGET [-Version 1|2c]'
    exit 0
}
if (-not $Target) { $Target = Read-Host 'Target IP or hostname (authorized systems only)' }
if ($Target -notmatch '^[A-Za-z0-9.-]+$') { throw 'Enter one IP address or hostname without spaces or path characters.' }
$snmpwalk = Get-Command snmpwalk.exe -ErrorAction SilentlyContinue
if (-not $snmpwalk) { throw 'snmpwalk.exe was not found. Install Net-SNMP for Windows and add it to PATH.' }

$secure = Read-Host 'Read-only SNMP community (input hidden)' -AsSecureString
$pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try { $community = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
if (-not $community -or $community -match '\s') { throw 'Community must be nonempty and contain no whitespace.' }

$oldConfigPath = $env:SNMPCONFPATH
$configDirectory = Join-Path ([IO.Path]::GetTempPath()) ("enum-snmp-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $configDirectory | Out-Null
$configPath = $configDirectory.Replace('\','/')
$configFile = Join-Path $configDirectory 'snmp.conf'
[IO.File]::WriteAllText($configFile, "[snmp]`r`ndefCommunity $community`r`ndefVersion $Version`r`n", [Text.UTF8Encoding]::new($false))
$env:SNMPCONFPATH = $configPath
$failed = $false
$queries = @(
    [pscustomobject]@{ Label='System name'; Oid='.1.3.6.1.2.1.1.5.0' },
    [pscustomobject]@{ Label='System description'; Oid='.1.3.6.1.2.1.1.1.0' },
    [pscustomobject]@{ Label='System uptime'; Oid='.1.3.6.1.2.1.1.3.0' },
    [pscustomobject]@{ Label='Network interfaces'; Oid='.1.3.6.1.2.1.2.2.1.2' },
    [pscustomobject]@{ Label='IP address table'; Oid='.1.3.6.1.2.1.4.20.1.1' },
    [pscustomobject]@{ Label='Host resources (when supported)'; Oid='.1.3.6.1.2.1.25.1' }
)
try {
    foreach ($query in $queries) {
        Write-Output "`n== $($query.Label) =="
        & $snmpwalk.Source -v $Version -t 3 -r 1 $Target $query.Oid
        if ($LASTEXITCODE -ne 0) {
            Write-Warning 'Query failed. The agent may deny this OID or be unreachable.'
            $failed = $true
        }
    }
} finally {
    if ($null -eq $oldConfigPath) { Remove-Item Env:SNMPCONFPATH -ErrorAction SilentlyContinue }
    else { $env:SNMPCONFPATH = $oldConfigPath }
    Remove-Item -LiteralPath $configDirectory -Recurse -Force -ErrorAction SilentlyContinue
    $community = $null
}
if ($failed) { exit 1 }
