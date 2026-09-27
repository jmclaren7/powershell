<#
.SYNOPSIS
    Downloads and installs Brother iPrint&Scan.

.DESCRIPTION
    Downloads the Brother iPrint&Scan bootstrapper (WiX Burn), then runs it with
    /install /quiet /norestart. Returns the installer's exit code so an RMM can
    interpret the result (0 = success, 3010/1641 = success, reboot required).

.PARAMETER Interactive
    Show the installer UI instead of running silently.

.PARAMETER Force
    Install even if iPrint&Scan is already detected.

.EXAMPLE
    .\Install-BrotherIPrintScan.ps1

.EXAMPLE
    .\Install-BrotherIPrintScan.ps1 -Interactive -KeepInstaller
#>
[CmdletBinding()]
param(
    #[string]$Url        = 'https://download.brother.com/welcome/dlf106359/iPrintScan-Setup-17_0_20_2.exe',
    [string]$Url        = 'https://support.brother.com/g/b/downloadhowto.aspx?c=us&lang=en&prod=mfcj4355dw_us_as&os=10068&dlid=dlf106359_000&flang=4&type3=10272',
    [string]$WorkDir    = (Join-Path $env:TEMP 'BrotherIPrintScan'),
    [string]$LogPath    = (Join-Path $env:WINDIR 'Temp\iPrintScan-Install.log'),
    [switch]$Interactive,
    [switch]$Force,
    [switch]$KeepInstaller
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'   # ~10x faster Invoke-WebRequest

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    Write-Host ("[{0}] [{1}] {2}" -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message)
}

function Get-InstalledIPrintScan {
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Brother iPrint*Scan*' } |
        Select-Object -First 1 DisplayName, DisplayVersion
}

function Resolve-BrotherDownloadUrl {
    param([Parameter(Mandatory)][string]$PageUrl)

    $sourceUri = [Uri]$PageUrl
    if ($sourceUri.AbsolutePath -match '\.exe$') {
        return $sourceUri.AbsoluteUri
    }

    Write-Log "Finding installer link on $PageUrl"
    $response = Invoke-WebRequest -Uri $sourceUri -UseBasicParsing
    $downloadLinkPattern = '(?is)<a\b(?=[^>]*\bid\s*=\s*["'']downloadfile["''])[^>]*\bhref\s*=\s*["''](?<href>[^"'']+)["'']'
    $match = [regex]::Match($response.Content, $downloadLinkPattern)
    if (-not $match.Success) {
        throw 'Brother download page did not contain the expected downloadfile link.'
    }

    $href = [Net.WebUtility]::HtmlDecode($match.Groups['href'].Value)
    $downloadUri = New-Object Uri($sourceUri, $href)
    if ($downloadUri.Scheme -ne 'https' -or $downloadUri.Host -ne 'download.brother.com' -or
        $downloadUri.AbsolutePath -notmatch '\.exe$') {
        throw "Brother page returned an unexpected download URL: $downloadUri"
    }

    return $downloadUri.AbsoluteUri
}

# --- Preflight -------------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal] `
            [Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Log 'This script must run elevated (or as SYSTEM via RMM).' 'ERROR'
    exit 5
}

$existing = Get-InstalledIPrintScan
if ($existing -and -not $Force) {
    Write-Log ("Already installed: {0} {1}. Use -Force to reinstall." -f `
               $existing.DisplayName, $existing.DisplayVersion)
    exit 0
}

# --- Download --------------------------------------------------------------
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if (-not (Test-Path $WorkDir)) { New-Item -Path $WorkDir -ItemType Directory -Force | Out-Null }
$installer = Join-Path $WorkDir ("iPrintScan-Setup.exe")

try {
    $downloadUrl = Resolve-BrotherDownloadUrl -PageUrl $Url
    Write-Log "Downloading $downloadUrl"
    Invoke-WebRequest -Uri $downloadUrl -OutFile $installer -UseBasicParsing
} catch {
    Write-Log "Download failed: $($_.Exception.Message)" 'ERROR'
    exit 1
}

$sizeMB = [math]::Round((Get-Item $installer).Length / 1MB, 1)
if ($sizeMB -lt 1) {
    Write-Log "Downloaded file is only ${sizeMB}MB - likely an error page, not the installer." 'ERROR'
    exit 1
}
Write-Log "Downloaded $sizeMB MB to $installer"

# Optional sanity check: confirm it's actually signed by Brother
$sig = Get-AuthenticodeSignature -FilePath $installer
if ($sig.Status -ne 'Valid') {
    Write-Log "Authenticode status: $($sig.Status). Aborting." 'ERROR'
    exit 2
}
Write-Log "Signature OK: $($sig.SignerCertificate.Subject.Split(',')[0])"

# --- Install ---------------------------------------------------------------
$argList = if ($Interactive) { @('/install', '/log', "`"$LogPath`"") }
           else              { @('/install', '/quiet', '/norestart', '/log', "`"$LogPath`"") }

Write-Log ("Running: {0} {1}" -f $installer, ($argList -join ' '))
$proc = Start-Process -FilePath $installer -ArgumentList $argList -Wait -PassThru
$code = $proc.ExitCode

switch ($code) {
    0     { Write-Log 'Installation completed successfully.' }
    3010  { Write-Log 'Installation succeeded - reboot required (3010).' 'WARN' }
    1641  { Write-Log 'Installation succeeded - reboot initiated (1641).' 'WARN' }
    default { Write-Log "Installer returned exit code $code. See $LogPath" 'ERROR' }
}

if (-not $KeepInstaller) {
    Remove-Item $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
}

exit $code
