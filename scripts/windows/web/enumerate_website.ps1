[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Url,
    [ValidateSet('quick','full','active')][string]$Mode = 'quick',
    [ValidateRange(1,60)][int]$TimeoutSeconds = 10,
    [ValidateRange(1,100)][int]$MaxPages = 20,
    [ValidateRange(1,200)][int]$MaxRequests = 40,
    [string]$ReportPath,
    [string]$CompareTo,
    [switch]$NoPathChecks,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\..\reports\EnumReport.psm1') -Force
if ($Help) {
    Write-Output 'Usage: powershell -File enumerate_website.ps1 URL [-Mode quick|full|active] [-MaxPages 20] [-MaxRequests 40] [-ReportPath report.json|report.csv] [-CompareTo previous.json]'
    exit 0
}
if ($NoPathChecks) { $Mode = 'quick' }
if ($CompareTo -and -not $ReportPath) { throw '-CompareTo requires -ReportPath so the new report can be saved.' }
if (-not $Url) { $Url = Read-Host 'Website URL (authorized site only)' }
$uri = $null
if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or
    $uri.Scheme -notin @('http','https') -or $uri.UserInfo) {
    throw 'URL must be http(s) and must not include embedded credentials.'
}

$script:requestCount = 0
Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
$handler = [System.Net.Http.HttpClientHandler]::new()
$handler.AllowAutoRedirect = $true
$script:client = [System.Net.Http.HttpClient]::new($handler)
$script:client.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)

function Get-HeaderValue($Response, [string]$Name) {
    $values = $null
    if ($Response.Headers.TryGetValues($Name, [ref]$values)) { return ($values -join ', ') }
    if ($Response.Content.Headers.Contains($Name)) { return ($Response.Content.Headers.GetValues($Name) -join ', ') }
    return $null
}
function Get-CookieSummary($Response) {
    $values = $null
    $summary = @()
    if ($Response.Headers.TryGetValues('Set-Cookie', [ref]$values)) {
        foreach ($value in $values) {
            $parts = @($value -split ';' | ForEach-Object { $_.Trim() })
            $name = if ($parts.Count -gt 0) { ($parts[0] -split '=', 2)[0].Trim() } else { '' }
            $attributes = @{}
            foreach ($part in ($parts | Select-Object -Skip 1)) {
                $attributeParts = $part -split '=', 2
                $attribute = $attributeParts[0].Trim().ToLowerInvariant()
                if ($attribute) { $attributes[$attribute] = $true }
                if ($attribute -eq 'samesite' -and $attributeParts.Count -gt 1) { $attributes[$attribute] = $attributeParts[1].Trim() }
            }
            $summary += [pscustomobject]@{
                name = $name
                secure = $attributes.ContainsKey('secure')
                httpOnly = $attributes.ContainsKey('httponly')
                sameSite = if ($attributes.ContainsKey('samesite')) { $attributes['samesite'] } else { '' }
                partitioned = $attributes.ContainsKey('partitioned')
            }
        }
    }
    return ,$summary
}
function Invoke-WebsiteGet([Uri]$RequestUri, [int]$BodyLimit = 0) {
    if ($script:requestCount -ge $MaxRequests) { return $null }
    $script:requestCount++
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $RequestUri)
    $response = $null
    try {
        $response = $script:client.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        $body = ''
        if ($BodyLimit -gt 0 -and $response.Content) {
            $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $reader = [System.IO.StreamReader]::new($stream)
            $buffer = [char[]]::new($BodyLimit)
            $read = $reader.Read($buffer, 0, $buffer.Length)
            if ($read -gt 0) { $body = -join $buffer[0..($read - 1)] }
            $reader.Dispose()
        }
        $finalUri = $response.RequestMessage.RequestUri.GetLeftPart([UriPartial]::Path)
        [pscustomobject]@{
            status = [int]$response.StatusCode
            reason = $response.ReasonPhrase
            url = $finalUri
            contentType = $response.Content.Headers.ContentType.MediaType
            headers = [ordered]@{
                server = Get-HeaderValue $response 'Server'
                contentSecurityPolicy = Get-HeaderValue $response 'Content-Security-Policy'
                strictTransportSecurity = Get-HeaderValue $response 'Strict-Transport-Security'
                xContentTypeOptions = Get-HeaderValue $response 'X-Content-Type-Options'
                xFrameOptions = Get-HeaderValue $response 'X-Frame-Options'
                referrerPolicy = Get-HeaderValue $response 'Referrer-Policy'
                permissionsPolicy = Get-HeaderValue $response 'Permissions-Policy'
                cacheControl = Get-HeaderValue $response 'Cache-Control'
                xRobotsTag = Get-HeaderValue $response 'X-Robots-Tag'
            }
            cookies = @(Get-CookieSummary $response)
            body = $body
        }
    } catch {
        [pscustomobject]@{
            status = 0
            reason = $_.Exception.GetType().Name
            url = $RequestUri.GetLeftPart([UriPartial]::Path)
            contentType = ''
            headers = [ordered]@{}
            body = ''
            error = $_.Exception.Message
        }
    } finally {
        if ($response) { $response.Dispose() }
        $request.Dispose()
    }
}
function Test-SameOrigin([Uri]$Candidate) {
    return ($Candidate.Scheme -eq $uri.Scheme -and $Candidate.Host -eq $uri.Host -and $Candidate.Port -eq $uri.Port)
}
function Get-AttributeValue([string]$Attributes, [string]$Name) {
    $pattern = '(?is)\b' + [Regex]::Escape($Name) + '\s*=\s*(?:"([^"]*)"|''([^'']*)''|([^\s>]+))'
    $match = [Regex]::Match($Attributes, $pattern)
    if (-not $match.Success) { return '' }
    foreach ($index in 1..3) { if ($match.Groups[$index].Success) { return $match.Groups[$index].Value } }
    return ''
}
function Get-FirstCapture($Match) {
    foreach ($index in 1..3) { if ($Match.Groups[$index].Success -and $Match.Groups[$index].Value) { return $Match.Groups[$index].Value } }
    return ''
}
function Get-PageMetadata([string]$Body, [Uri]$BaseUri) {
    $links = [Collections.Generic.List[string]]::new()
    $scripts = [Collections.Generic.List[string]]::new()
    $forms = [Collections.Generic.List[object]]::new()
    $apiPaths = [Collections.Generic.List[string]]::new()
    foreach ($match in [Regex]::Matches($Body, '(?is)\bhref\s*=\s*(?:"([^"]*)"|''([^'']*)''|([^\s>]+))')) {
        $raw = Get-FirstCapture $match
        $candidate = $null
        if ($raw -and [Uri]::TryCreate($BaseUri, $raw, [ref]$candidate) -and (Test-SameOrigin $candidate) -and -not $candidate.Query) {
            $clean = $candidate.GetLeftPart([UriPartial]::Path)
            if (-not $links.Contains($clean)) { $links.Add($clean) }
        }
    }
    foreach ($match in [Regex]::Matches($Body, '(?is)<script\b([^>]*)>')) {
        $raw = Get-AttributeValue $match.Groups[1].Value 'src'
        if ($raw) {
            $candidate = $null
            if ([Uri]::TryCreate($BaseUri, $raw, [ref]$candidate)) {
                $clean = $candidate.GetLeftPart([UriPartial]::Path)
                if (-not $scripts.Contains($clean)) { $scripts.Add($clean) }
            }
        }
    }
    foreach ($match in [Regex]::Matches($Body, '(?is)<form\b([^>]*)>')) {
        $attributes = $match.Groups[1].Value
        $action = Get-AttributeValue $attributes 'action'
        $method = Get-AttributeValue $attributes 'method'
        if (-not $method) { $method = 'get' }
        $forms.Add([pscustomobject]@{
            id = Get-AttributeValue $attributes 'id'
            name = Get-AttributeValue $attributes 'name'
            method = $method.ToLowerInvariant()
            action = $action
            enctype = Get-AttributeValue $attributes 'enctype'
        })
    }
    foreach ($match in [Regex]::Matches($Body, '(?i)(?<path>/(?:api/|graphql(?:/|\b)|v[0-9]+/)[^\s<>"'']+)')) {
        $path = $match.Groups['path'].Value.TrimEnd(')',']','}',',',';','.')
        if (-not $apiPaths.Contains($path)) { $apiPaths.Add($path) }
    }
    $titleMatch = [Regex]::Match($Body, '(?is)<title[^>]*>(.*?)</title>')
    [pscustomobject]@{
        title = if ($titleMatch.Success) { [Net.WebUtility]::HtmlDecode($titleMatch.Groups[1].Value.Trim()) } else { '' }
        sameOriginLinks = @($links)
        scriptAssets = @($scripts)
        forms = @($forms)
        apiPaths = @($apiPaths)
    }
}

$report = [ordered]@{
    schemaVersion = 1
    reportType = 'website-inventory'
    generatedAt = [DateTime]::UtcNow.ToString('o')
    target = $uri.GetLeftPart([UriPartial]::Path)
    mode = $Mode
    requestLimit = $MaxRequests
    requestsMade = 0
    dnsAddresses = @()
    rootResponse = $null
    tlsCertificate = $null
    metadata = @()
    pages = @()
    scriptAssets = @()
    forms = @()
    apiPaths = @()
    openTcpPorts = @()
}
$sitemapCandidates = [Collections.Generic.List[Uri]]::new()
try {
    try {
        $resolved = @()
        if (Get-Command Resolve-DnsName -ErrorAction SilentlyContinue) {
            foreach ($recordType in @('A','AAAA')) {
                try {
                    $resolved += @(Resolve-DnsName -Name $uri.DnsSafeHost -Type $recordType -DnsOnly -ErrorAction Stop |
                        Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
                } catch { }
            }
        }
        if (-not $resolved.Count) { $resolved = @([Net.Dns]::GetHostAddresses($uri.DnsSafeHost) | ForEach-Object IPAddressToString) }
        $report.dnsAddresses = @($resolved | Sort-Object -Unique)
    } catch { }
    $bodyLimit = if ($Mode -eq 'quick') { 0 } else { 1048576 }
    $root = Invoke-WebsiteGet -RequestUri $uri -BodyLimit $bodyLimit
    if ($root) { $report.rootResponse = $root | Select-Object * -ExcludeProperty body }
    if ($Mode -eq 'https' -or $uri.Scheme -eq 'https') {
        $tcp = $null; $ssl = $null
        try {
            $tcp = [Net.Sockets.TcpClient]::new()
            $connect = $tcp.BeginConnect($uri.DnsSafeHost,$uri.Port,$null,$null)
            if (-not $connect.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000)) { throw 'Connection timed out.' }
            $tcp.EndConnect($connect)
            $ssl = [Net.Security.SslStream]::new($tcp.GetStream(),$false)
            $ssl.AuthenticateAsClient($uri.DnsSafeHost)
            $certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::new($ssl.RemoteCertificate)
            $report.tlsCertificate = [pscustomobject]@{ subject=$certificate.Subject; issuer=$certificate.Issuer; validFrom=$certificate.NotBefore.ToString('o'); validTo=$certificate.NotAfter.ToString('o') }
        } catch { $report.tlsCertificate = [pscustomobject]@{ error=$_.Exception.Message } }
        finally { if ($ssl) { $ssl.Dispose() }; if ($tcp) { $tcp.Dispose() } }
    }

    if (-not $NoPathChecks) {
        foreach ($path in @('/robots.txt','/sitemap.xml','/.well-known/security.txt')) {
            $builder = [UriBuilder]::new($uri); $builder.Path=$path; $builder.Query=''; $builder.Fragment=''
            try {
                $metadataResult = Invoke-WebsiteGet -RequestUri $builder.Uri -BodyLimit 16384
                if ($metadataResult) {
                    $report.metadata += [pscustomobject]@{ path=$path; status=$metadataResult.status; contentType=$metadataResult.contentType; body=$metadataResult.body }
                    if ($path -eq '/sitemap.xml' -and $Mode -ne 'quick' -and $metadataResult.body) {
                        foreach ($loc in [Regex]::Matches($metadataResult.body, '(?is)<loc>\s*(.*?)\s*</loc>')) {
                            $candidate = $null
                            if ([Uri]::TryCreate([Net.WebUtility]::HtmlDecode($loc.Groups[1].Value),[UriKind]::Absolute,[ref]$candidate) -and (Test-SameOrigin $candidate) -and -not $candidate.Query) {
                                $sitemapCandidates.Add($candidate)
                            }
                        }
                    }
                }
            } catch { $report.metadata += [pscustomobject]@{ path=$path; status=0; error=$_.Exception.Message } }
        }
    }

    if ($Mode -in @('full','active') -and $root -and $root.body) {
        $queue = [Collections.Generic.Queue[Uri]]::new()
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $rootUri = [Uri]$uri.GetLeftPart([UriPartial]::Path)
        $queue.Enqueue($rootUri); [void]$seen.Add($rootUri.GetLeftPart([UriPartial]::Path))
        foreach ($candidate in $sitemapCandidates) {
            $candidatePath = $candidate.GetLeftPart([UriPartial]::Path)
            if ($seen.Add($candidatePath) -and $queue.Count -lt $MaxPages) { $queue.Enqueue($candidate) }
        }
        $pagesScanned = 0
        while ($queue.Count -gt 0 -and $pagesScanned -lt $MaxPages -and $script:requestCount -lt $MaxRequests) {
            $pageUri = $queue.Dequeue()
            if ($pagesScanned -eq 0) { $pageResult = $root } else {
                Start-Sleep -Milliseconds 100
                try { $pageResult = Invoke-WebsiteGet -RequestUri $pageUri -BodyLimit 1048576 } catch { $pageResult = $null }
            }
            if (-not $pageResult) { continue }
            $pagesScanned++
            if ($pageResult.contentType -notmatch 'html|xhtml') { continue }
            $pageUriFinal = [Uri]$pageResult.url
            $parsed = Get-PageMetadata -Body $pageResult.body -BaseUri $pageUriFinal
            $report.pages += [pscustomobject]@{
                url=$pageResult.url; status=$pageResult.status; title=$parsed.title
                linkCount=$parsed.sameOriginLinks.Count; formCount=$parsed.forms.Count
                contentType=$pageResult.contentType; headers=$pageResult.headers; cookies=$pageResult.cookies
            }
            $report.forms += @($parsed.forms | ForEach-Object { [pscustomobject]@{ page=$pageResult.url; id=$_.id; name=$_.name; method=$_.method; action=$_.action; enctype=$_.enctype } })
            $report.scriptAssets += @($parsed.scriptAssets)
            $report.apiPaths += @($parsed.apiPaths)
            foreach ($link in $parsed.sameOriginLinks) {
                if ($seen.Add($link) -and $queue.Count -lt $MaxPages) { $queue.Enqueue([Uri]$link) }
            }
            if ($script:requestCount -lt $MaxRequests) {
                foreach ($asset in $parsed.scriptAssets | Where-Object { ([Uri]$_).Host -eq $uri.Host } | Select-Object -First 3) {
                    if ($script:requestCount -ge $MaxRequests) { break }
                    Start-Sleep -Milliseconds 100
                    try {
                        $assetResult = Invoke-WebsiteGet -RequestUri ([Uri]$asset) -BodyLimit 262144
                        if ($assetResult -and $assetResult.body) {
                            foreach ($match in [Regex]::Matches($assetResult.body, '(?i)(?<path>/(?:api/|graphql(?:/|\b)|v[0-9]+/)[^\s<>"'']+)')) {
                                $api = $match.Groups['path'].Value.TrimEnd(')',']','}',',',';','.')
                                $report.apiPaths += $api
                            }
                        }
                    } catch { }
                }
            }
        }
        $report.pages = @($report.pages | Sort-Object url -Unique)
        $report.scriptAssets = @($report.scriptAssets | Sort-Object -Unique)
        $report.apiPaths = @($report.apiPaths | Sort-Object -Unique)
    }
    if ($Mode -eq 'active') {
        $ports = @($uri.Port,80,443,8080,8443) | Sort-Object -Unique
        foreach ($port in $ports) {
            $tcp = $null
            try {
                $tcp = [Net.Sockets.TcpClient]::new()
                $connect = $tcp.BeginConnect($uri.DnsSafeHost,[int]$port,$null,$null)
                if ($connect.AsyncWaitHandle.WaitOne([Math]::Min(2000,$TimeoutSeconds*1000)) -and $tcp.Connected) {
                    $report.openTcpPorts += [int]$port
                }
            } catch { }
            finally { if ($tcp) { $tcp.Dispose() } }
        }
    }
    $report.requestsMade = $script:requestCount
} finally { $script:client.Dispose(); $handler.Dispose() }

$reportObject = [pscustomobject]$report
$reportObject = Add-EnumComparison -Current $reportObject -PreviousPath $CompareTo
Write-Output "Website inventory: $($reportObject.target) | mode: $Mode | HTTP: $($reportObject.rootResponse.status) | requests: $($reportObject.requestsMade)"
if ($Mode -in @('full','active')) { Write-Output "Pages: $($reportObject.pages.Count); forms: $($reportObject.forms.Count); script assets: $($reportObject.scriptAssets.Count); API paths: $($reportObject.apiPaths.Count)" }
if ($Mode -eq 'active') { Write-Output "Open TCP ports: $(@($reportObject.openTcpPorts) -join ', ')" }
if ($reportObject.comparison) { Write-Output "Changed report fields: $($reportObject.comparison.changedFields)" }
Write-EnumReport -Report $reportObject -Path $ReportPath
Write-Output 'Website inventory complete. Forms are inspected but never submitted.'
