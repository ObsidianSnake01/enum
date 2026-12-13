[CmdletBinding()]
param([switch]$Help)

$ErrorActionPreference = 'Continue'
function Write-Section([string]$Title) {
    Write-Output "`n------------------------------------------------------------"
    Write-Output $Title
    Write-Output '------------------------------------------------------------'
}
function Write-Unavailable([string]$Name, [string]$Reason) {
    Write-Output "$Name : $Reason"
}

if ($Help) {
    Write-Output 'Usage: powershell -File enumerate_machine.ps1'
    exit 0
}

Write-Section 'Host'
Write-Output "Hostname: $env:COMPUTERNAME"
Write-Output "Collected: $(Get-Date -Format o)"

Write-Section 'Operating system'
try {
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    Write-Output "$($os.Caption) $($os.Version) (build $($os.BuildNumber))"
} catch {
    Write-Output "Windows $([Environment]::OSVersion.Version)"
}
Write-Output "Architecture: $([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture)"

Write-Section 'CPU and memory'
Write-Output "Logical processors: $([Environment]::ProcessorCount)"
try {
    $computer = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    Write-Output ('Physical memory: {0:N1} GB' -f ($computer.TotalPhysicalMemory / 1GB))
} catch { Write-Unavailable 'Physical memory' 'access unavailable' }

Write-Section 'Local accounts'
try {
    Get-LocalUser -ErrorAction Stop | Select-Object -ExpandProperty Name
} catch {
    Write-Unavailable 'Account list' 'access unavailable'
}

Write-Section 'Installed applications'
try {
    $uninstallPaths = @(
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $apps = Get-ItemProperty $uninstallPaths -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName } | Select-Object -ExpandProperty DisplayName -Unique
    Write-Output "Installed application count: $($apps.Count)"
} catch { Write-Unavailable 'Installed applications' 'access unavailable' }

Write-Section 'Filesystem capacity'
try {
    Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        if ($_.Free -ne $null) {
            '{0}: {1:N1} GB free of {2:N1} GB' -f $_.Name, ($_.Free / 1GB), (($_.Used + $_.Free) / 1GB)
        }
    }
} catch { Write-Unavailable 'Filesystem capacity' 'access unavailable' }

Write-Section 'Listening TCP ports'
try {
    Get-NetTCPConnection -State Listen -ErrorAction Stop |
        Sort-Object LocalPort -Unique |
        Select-Object LocalAddress, LocalPort, OwningProcess | Format-Table -AutoSize
} catch {
    Write-Unavailable 'Listening TCP ports' 'access unavailable'
}

Write-Section 'Network configuration'
try {
    Get-NetIPConfiguration -ErrorAction Stop |
        Select-Object InterfaceAlias,
            @{Name='IPv4';Expression={($_.IPv4Address.IPAddress -join ', ')}},
            @{Name='IPv6';Expression={($_.IPv6Address.IPAddress -join ', ')}},
            @{Name='DNS';Expression={($_.DNSServer.ServerAddresses -join ', ')}} |
        Format-Table -AutoSize
} catch { Write-Unavailable 'Network configuration' 'access unavailable' }

Write-Section 'Relevant running services'
try {
    Get-Service -ErrorAction Stop |
        Where-Object { $_.Status -eq 'Running' -and $_.Name -match 'ssh|smb|snmp|mysql|maria|postgres|w3svc|http|nginx' } |
        Select-Object Name, DisplayName, Status | Format-Table -AutoSize
} catch { Write-Unavailable 'Services' 'access unavailable' }

Write-Output "`nInventory complete. This script only reads local Windows information."
