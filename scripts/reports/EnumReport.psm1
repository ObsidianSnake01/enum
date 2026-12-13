function ConvertTo-EnumFlatMap {
    param($Value, [string]$Prefix = '', [hashtable]$Map = @{})
    if ($null -eq $Value) {
        $Map[$Prefix] = ''
        return $Map
    }
    if ($Value -is [System.Collections.IDictionary]) {
        foreach ($key in $Value.Keys) {
            $next = if ($Prefix) { "$Prefix.$key" } else { [string]$key }
            ConvertTo-EnumFlatMap -Value $Value[$key] -Prefix $next -Map $Map | Out-Null
        }
        return $Map
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        $index = 0
        foreach ($item in $Value) {
            ConvertTo-EnumFlatMap -Value $item -Prefix "$Prefix[$index]" -Map $Map | Out-Null
            $index++
        }
        if ($index -eq 0) { $Map[$Prefix] = '[]' }
        return $Map
    }
    $properties = @($Value.PSObject.Properties | Where-Object { $_.MemberType -in @('NoteProperty','Property') })
    if ($properties.Count -gt 0) {
        foreach ($property in $properties) {
            $next = if ($Prefix) { "$Prefix.$($property.Name)" } else { $property.Name }
            ConvertTo-EnumFlatMap -Value $property.Value -Prefix $next -Map $Map | Out-Null
        }
        return $Map
    }
    $Map[$Prefix] = [string]$Value
    return $Map
}

function Add-EnumComparison {
    param($Current, [string]$PreviousPath)
    if (-not $PreviousPath) { return $Current }
    if (-not (Test-Path -LiteralPath $PreviousPath -PathType Leaf)) {
        throw "Previous report not found: $PreviousPath"
    }
    $previous = Get-Content -LiteralPath $PreviousPath -Raw | ConvertFrom-Json
    $before = ConvertTo-EnumFlatMap -Value $previous
    $after = ConvertTo-EnumFlatMap -Value $Current
    $changes = @(
        foreach ($path in @($before.Keys + $after.Keys | Sort-Object -Unique)) {
            if ($path -eq 'generatedAt') { continue }
            $oldExists = $before.ContainsKey($path)
            $newExists = $after.ContainsKey($path)
            if (-not $oldExists -or -not $newExists -or $before[$path] -ne $after[$path]) {
                [pscustomobject]@{
                    Path = $path
                    Previous = if ($oldExists) { $before[$path] } else { $null }
                    Current = if ($newExists) { $after[$path] } else { $null }
                }
            }
        }
    )
    $Current | Add-Member -NotePropertyName comparison -NotePropertyValue ([pscustomobject]@{
        previousReport = [IO.Path]::GetFullPath($PreviousPath)
        changedFields = $changes.Count
        changes = $changes
    }) -Force
    return $Current
}

function Write-EnumReport {
    param($Report, [string]$Path)
    if (-not $Path) { return }
    $extension = [IO.Path]::GetExtension($Path).ToLowerInvariant()
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    if ($extension -eq '.json') {
        ConvertTo-Json -InputObject $Report -Depth 16 | Set-Content -LiteralPath $Path -Encoding utf8
    } elseif ($extension -eq '.csv') {
        $flat = ConvertTo-EnumFlatMap -Value $Report
        $rows = @($flat.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ Path=$_; Value=$flat[$_] } })
        if ($PSVersionTable.PSVersion.Major -lt 6) {
            $rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding utf8
        } else {
            $rows | Export-Csv -LiteralPath $Path -Encoding utf8
        }
    } else {
        throw 'Report path must end in .json or .csv.'
    }
    Write-Output "Report saved: $([IO.Path]::GetFullPath($Path))"
}

Export-ModuleMember -Function Add-EnumComparison, Write-EnumReport
