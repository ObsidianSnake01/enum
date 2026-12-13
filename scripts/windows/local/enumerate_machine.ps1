[CmdletBinding()]
param(
    [ValidateSet('quick','full')][string]$Mode = 'quick',
    [string]$ReportPath,
    [string]$CompareTo,
    [switch]$Help
)

$ErrorActionPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot '..\..\reports\EnumReport.psm1') -Force
if ($Help) {
    Write-Output 'Usage: powershell -File enumerate_machine.ps1 [-Mode quick|full] [-ReportPath report.json|report.csv] [-CompareTo previous.json]'
    exit 0
}
if ($CompareTo -and -not $ReportPath) { throw '-CompareTo requires -ReportPath so the new report can be saved.' }

function Get-SafeData([scriptblock]$Action) {
    try { @(& $Action | Where-Object { $null -ne $_ }) } catch { @() }
}
function Get-RegistryNames([string]$Path, [string]$Scope) {
    try {
        $item = Get-ItemProperty -LiteralPath $Path -ErrorAction Stop
        foreach ($property in $item.PSObject.Properties) {
            if ($property.MemberType -eq 'NoteProperty' -and $property.Name -notmatch '^PS') {
                [pscustomobject]@{ Scope=$Scope; Name=$property.Name }
            }
        }
    } catch { }
}

$os = Get-SafeData { Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } | Select-Object -First 1
$computer = Get-SafeData { Get-CimInstance Win32_ComputerSystem -ErrorAction Stop } | Select-Object -First 1
$cpu = Get-SafeData { Get-CimInstance Win32_Processor -ErrorAction Stop } | Select-Object -First 1
$applications = Get-SafeData {
    $paths = @(
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty $paths -ErrorAction SilentlyContinue |
        Where-Object DisplayName | Select-Object DisplayName, DisplayVersion, Publisher -Unique |
        Sort-Object DisplayName
}
$listeners = Get-SafeData {
    Get-NetTCPConnection -State Listen -ErrorAction Stop |
        Select-Object LocalAddress, LocalPort, OwningProcess -Unique | Sort-Object LocalPort
}
$adapters = Get-SafeData {
    Get-NetIPConfiguration -ErrorAction Stop | ForEach-Object {
        [pscustomobject]@{
            Name=$_.InterfaceAlias
            IPv4=@($_.IPv4Address.IPAddress)
            IPv6=@($_.IPv6Address.IPAddress)
            Dns=@($_.DNSServer.ServerAddresses)
        }
    }
}
$drives = Get-SafeData {
    Get-PSDrive -PSProvider FileSystem | Where-Object { $null -ne $_.Free } | ForEach-Object {
        [pscustomobject]@{ Name=$_.Name; FreeBytes=[long]$_.Free; UsedBytes=[long]$_.Used }
    }
}
$localUsers = Get-SafeData { Get-LocalUser -ErrorAction Stop | Select-Object Name, Enabled, LastLogon }
$admins = Get-SafeData { Get-LocalGroupMember -Group 'Administrators' -ErrorAction Stop | Select-Object Name, ObjectClass, PrincipalSource }
$runningServices = Get-SafeData {
    Get-CimInstance Win32_Service -ErrorAction Stop | Where-Object State -eq 'Running' |
        Select-Object Name, DisplayName, StartMode | Sort-Object Name
}

$details = [ordered]@{}
if ($Mode -eq 'full') {
    $details.scheduledTasks = Get-SafeData {
        Get-ScheduledTask -ErrorAction Stop | Select-Object TaskPath, TaskName, State |
            Sort-Object TaskPath, TaskName | Select-Object -First 500
    }
    $details.startupEntries = @(
        Get-RegistryNames 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' 'Machine'
        Get-RegistryNames 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' 'User'
    )
    $details.firewallProfiles = Get-SafeData {
        Get-NetFirewallProfile -ErrorAction Stop |
            Select-Object Name, Enabled, DefaultInboundAction, DefaultOutboundAction
    }
    $details.inboundFirewallRules = Get-SafeData {
        Get-NetFirewallRule -Enabled True -Direction Inbound -ErrorAction Stop |
            Select-Object DisplayName, Profile, Action | Sort-Object DisplayName | Select-Object -First 300
    }
    $details.expiringCertificates = Get-SafeData {
        $cutoff = (Get-Date).AddDays(90)
        @(Get-ChildItem Cert:\LocalMachine\My -ErrorAction SilentlyContinue) +
            @(Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue) |
            Where-Object { $_.NotAfter -le $cutoff } |
            Select-Object Subject, Issuer, NotAfter, HasPrivateKey -Unique | Sort-Object NotAfter
    }
    $details.localShares = Get-SafeData {
        Get-SmbShare -ErrorAction Stop | Where-Object { -not $_.Special } | ForEach-Object {
            $shareName = $_.Name
            $access = Get-SafeData { Get-SmbShareAccess -Name $shareName -ErrorAction Stop | Select-Object AccountName, AccessControlType, AccessRight }
            [pscustomobject]@{ Name=$shareName; Path=$_.Path; Description=$_.Description; Access=$access }
        }
    }
}

$report = [pscustomobject][ordered]@{
    schemaVersion = 1
    reportType = 'local-machine-inventory'
    generatedAt = [DateTime]::UtcNow.ToString('o')
    mode = $Mode
    machine = [pscustomobject]@{
        name = $env:COMPUTERNAME
        operatingSystem = if ($os) { $os.Caption } else { 'Windows' }
        version = if ($os) { $os.Version } else { [Environment]::OSVersion.Version.ToString() }
        build = if ($os) { $os.BuildNumber } else { $null }
        architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
        logicalProcessors = [Environment]::ProcessorCount
        processor = if ($cpu) { $cpu.Name } else { $null }
        memoryBytes = if ($computer) { [long]$computer.TotalPhysicalMemory } else { $null }
    }
    localUsers = $localUsers
    localAdministrators = $admins
    applications = if ($Mode -eq 'full') { $applications } else { @() }
    applicationCount = $applications.Count
    runningServices = $runningServices
    listeningTcpPorts = $listeners
    networkAdapters = $adapters
    filesystems = $drives
    details = [pscustomobject]$details
}

$report = Add-EnumComparison -Current $report -PreviousPath $CompareTo
Write-Output "Machine inventory: $($report.machine.name) | mode: $Mode"
Write-Output "Users: $($report.localUsers.Count); administrators: $($report.localAdministrators.Count); applications: $($report.applicationCount); listening TCP endpoints: $($report.listeningTcpPorts.Count)"
if ($Mode -eq 'full') {
    Write-Output "Scheduled tasks: $($report.details.scheduledTasks.Count); startup entries: $($report.details.startupEntries.Count); inbound firewall rules: $($report.details.inboundFirewallRules.Count); local shares: $($report.details.localShares.Count)"
}
if ($report.comparison) { Write-Output "Changed report fields: $($report.comparison.changedFields)" }
Write-EnumReport -Report $report -Path $ReportPath
Write-Output 'Inventory complete.'
