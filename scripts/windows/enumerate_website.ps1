[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Url,
    [ValidateRange(1,60)][int]$TimeoutSeconds = 10,
    [switch]$NoPathChecks,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
if ($Help) {
    Write-Output 'Usage: powershell -File enumerate_website.ps1 https://example.com [-TimeoutSeconds 10] [-NoPathChecks]'
    exit 0
}
if (-not $Url) { $Url = Read-Host 'Website URL (authorized site only)' }
$uri = $null
if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or
    $uri.Scheme -notin @('http','https') -or $uri.UserInfo) {
    throw 'URL must be http(s) and must not include embedded credentials.'
}

function Write-Section([string]$Title) {
    Write-Output "`n== $Title =="
}
function Get-Response([Uri]$RequestUri, [int]$Limit = 0) {
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $true
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
    try {
        $response = $client.GetAsync($RequestUri, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        $body = ''
        if ($Limit -gt 0 -and $response.Content) {
            $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $reader = [System.IO.StreamReader]::new($stream)
            $buffer = [char[]]::new($Limit)
            $read = $reader.Read($buffer, 0, $buffer.Length)
            if ($read -gt 0) { $body = -join $buffer[0..($read - 1)] }
            $reader.Dispose()
        }
        [pscustomobject]@{ Response=$response; Body=$body }
    } finally { $client.Dispose(); $handler.Dispose() }
}

Write-Section 'DNS addresses'
try {
    [System.Net.Dns]::GetHostAddresses($uri.DnsSafeHost) |
        ForEach-Object IPAddressToString | Sort-Object -Unique
} catch { Write-Output '[DNS lookup failed]' }

Write-Section 'HTTP response and security headers'
try {
    $result = Get-Response -RequestUri $uri
    $response = $result.Response
    Write-Output "HTTP $([int]$response.StatusCode) $($response.ReasonPhrase)"
    foreach ($name in @('Location','Server','Strict-Transport-Security','Content-Security-Policy',
            'X-Content-Type-Options','X-Frame-Options','Referrer-Policy','Permissions-Policy','Alt-Svc')) {
        $value = $null
        if ($response.Headers.TryGetValues($name, [ref]$value)) { Write-Output ("{0}: {1}" -f $name, ($value -join ', ')) }
        elseif ($response.Content.Headers.Contains($name)) { Write-Output ("{0}: {1}" -f $name, ($response.Content.Headers.GetValues($name) -join ', ')) }
    }
} catch { Write-Output ("[HTTP request failed: {0}]" -f $_.Exception.Message) }

Write-Section 'TLS certificate'
if ($uri.Scheme -eq 'https') {
    $tcp = $null
    $ssl = $null
    try {
        $tcp = [System.Net.Sockets.TcpClient]::new()
        $connect = $tcp.BeginConnect($uri.DnsSafeHost, $uri.Port, $null, $null)
        if (-not $connect.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000)) { throw 'Connection timed out.' }
        $tcp.EndConnect($connect)
        $tcp.ReceiveTimeout = $TimeoutSeconds * 1000
        $ssl = [System.Net.Security.SslStream]::new($tcp.GetStream(), $false)
        $ssl.AuthenticateAsClient($uri.DnsSafeHost)
        $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($ssl.RemoteCertificate)
        Write-Output "Subject: $($cert.Subject)"
        Write-Output "Issuer: $($cert.Issuer)"
        Write-Output "Valid: $($cert.NotBefore.ToString('u')) through $($cert.NotAfter.ToString('u'))"
    } catch { Write-Output ("[TLS query failed: {0}]" -f $_.Exception.Message) }
    finally { if ($ssl) { $ssl.Dispose() }; if ($tcp) { $tcp.Dispose() } }
} else { Write-Output '[not HTTPS]' }

if (-not $NoPathChecks) {
    foreach ($path in @('/robots.txt','/sitemap.xml','/.well-known/security.txt')) {
        Write-Section "Public metadata: $path"
        $builder = [UriBuilder]::new($uri)
        $builder.Path = $path
        $builder.Query = ''
        $builder.Fragment = ''
        try {
            $result = Get-Response -RequestUri $builder.Uri -Limit 4096
            Write-Output "HTTP $([int]$result.Response.StatusCode) $($result.Response.ReasonPhrase)"
            if ($result.Body) { Write-Output $result.Body }
        } catch { Write-Output ("[Request failed: {0}]" -f $_.Exception.Message) }
    }
}
Write-Output "`nWebsite inventory complete. No forms, brute-force checks, or vulnerability tests are performed."
