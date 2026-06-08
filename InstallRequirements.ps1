param(
    [switch]$SkipPortableTools,
    [switch]$SkipDevkitPro
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$sourceDir = Join-Path $root ".gsmplayer-gba"
$toolsDir = Join-Path $root ".tools"
$repoUrl = "https://github.com/benwiley4000/gsmplayer-gba.git"
$branch = "new-ui"

function Ensure-Dir {
    param([string]$Path)
    New-Item -ItemType Directory -Force -Path $Path | Out-Null
}

function Find-Tool {
    param([string]$Name)

    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    $portable = Get-ChildItem -LiteralPath $toolsDir -Recurse -Filter $Name -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($portable) {
        return $portable.FullName
    }

    return $null
}

function Install-PortableFfmpeg {
    if (Find-Tool "ffmpeg.exe") {
        Write-Host "FFmpeg found."
        return
    }

    Ensure-Dir $toolsDir
    $zip = Join-Path $toolsDir "ffmpeg-release-essentials.zip"
    Write-Host "Downloading portable FFmpeg..."
    Invoke-WebRequest `
        -Uri "https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip" `
        -OutFile $zip `
        -UseBasicParsing
    Expand-Archive -LiteralPath $zip -DestinationPath $toolsDir -Force
}

function Install-PortableNode {
    if (Find-Tool "node.exe") {
        Write-Host "Node.js found."
        return
    }

    Ensure-Dir $toolsDir
    Write-Host "Finding latest Node.js LTS..."
    $index = Invoke-RestMethod -Uri "https://nodejs.org/dist/index.json" -UseBasicParsing
    $release = $index |
        Where-Object { $_.lts -and ($_.files -contains "win-x64") } |
        Select-Object -First 1
    if (-not $release) {
        throw "Could not find a Windows x64 LTS Node.js release."
    }

    $version = $release.version
    $zipName = "node-$version-win-x64.zip"
    $zipPath = Join-Path $toolsDir $zipName
    Write-Host "Downloading Node.js $version..."
    Invoke-WebRequest `
        -Uri "https://nodejs.org/dist/$version/$zipName" `
        -OutFile $zipPath `
        -UseBasicParsing
    Expand-Archive -LiteralPath $zipPath -DestinationPath $toolsDir -Force
}

function Install-PortableImageMagick {
    if (Find-Tool "magick.exe") {
        Write-Host "ImageMagick found."
        return
    }

    Ensure-Dir $toolsDir
    Write-Host "Finding portable ImageMagick..."
    $downloadPage = Invoke-WebRequest -Uri "https://imagemagick.org/download/" -UseBasicParsing
    $match = [regex]::Match(
        $downloadPage.Content,
        'href="(?<url>[^"]*ImageMagick-[^"]*-portable-Q16-x64\.7z)"',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if (-not $match.Success) {
        throw "Could not find a portable Windows x64 ImageMagick download link."
    }

    $url = $match.Groups["url"].Value
    if ($url.StartsWith("//")) {
        $url = "https:$url"
    } elseif ($url.StartsWith("/")) {
        $url = "https://imagemagick.org$url"
    }

    $archiveName = Split-Path -Leaf ([uri]$url).AbsolutePath
    $archivePath = Join-Path $toolsDir $archiveName
    $extractRoot = Join-Path $toolsDir ([IO.Path]::GetFileNameWithoutExtension($archiveName))
    $windowsTar = Join-Path $env:SystemRoot "System32\tar.exe"
    if (-not (Test-Path $windowsTar)) {
        throw "Windows tar.exe was not found. Install ImageMagick manually."
    }

    Write-Host "Downloading portable ImageMagick..."
    Invoke-WebRequest -Uri $url -OutFile $archivePath -UseBasicParsing
    Ensure-Dir $extractRoot
    & $windowsTar -xf $archivePath -C $extractRoot
}

function Install-DevkitProLauncher {
    if ($SkipDevkitPro) {
        return
    }

    if (Test-Path "C:\devkitPro\devkitARM") {
        Write-Host "devkitPro found at C:\devkitPro."
        return
    }

    Write-Host "devkitPro was not found. Downloading official updater..."
    Ensure-Dir $toolsDir
    $release = Invoke-RestMethod `
        -Uri "https://api.github.com/repos/devkitPro/installer/releases/latest" `
        -UseBasicParsing
    $asset = $release.assets |
        Where-Object { $_.name -match '^devkitProUpdater-.*\.exe$' } |
        Select-Object -First 1
    if (-not $asset) {
        throw "Could not find devkitProUpdater.exe in the latest devkitPro installer release."
    }

    $installerPath = Join-Path $toolsDir $asset.name
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $installerPath -UseBasicParsing

    Write-Host "Launching devkitPro updater."
    Write-Host "Choose GBA/devkitARM packages, including libgba."
    Start-Process -FilePath $installerPath -Wait
}

function Ensure-GsmSource {
    $git = Get-Command git -ErrorAction SilentlyContinue
    if (-not $git) {
        throw "Git was not found. Install Git for Windows first."
    }

    if (-not (Test-Path $sourceDir)) {
        Write-Host "Cloning GSM Player UI fork..."
        git clone --branch $branch $repoUrl $sourceDir
        if ($LASTEXITCODE -ne 0) {
            throw "Could not clone GSM Player UI fork."
        }
        return
    }

    if (-not (Test-Path (Join-Path $sourceDir ".git"))) {
        throw "$sourceDir exists, but it is not a Git repository. Move it away and run this again."
    }

    Write-Host "Updating GSM Player UI fork..."
    git -C $sourceDir fetch origin
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Could not contact GitHub. Using the existing GSM source in $sourceDir."
        return
    }

    git -C $sourceDir checkout $branch
    if ($LASTEXITCODE -ne 0) {
        throw "Could not switch GSM source to branch '$branch'."
    }

    git -C $sourceDir pull --ff-only origin $branch
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Could not fast-forward the GSM source. Using the existing checkout."
    }
}

function Test-Environment {
    $devkitPro = $null
    if ($env:DEVKITPRO -and (Test-Path $env:DEVKITPRO)) {
        $devkitPro = $env:DEVKITPRO
    } elseif (Test-Path "C:\devkitPro") {
        $devkitPro = "C:\devkitPro"
    }

    $devkitArm = $null
    if ($env:DEVKITARM -and (Test-Path $env:DEVKITARM)) {
        $devkitArm = $env:DEVKITARM
    } elseif ($devkitPro -and (Test-Path (Join-Path $devkitPro "devkitARM"))) {
        $devkitArm = Join-Path $devkitPro "devkitARM"
    }

    $libgba = $null
    if ($env:LIBGBA -and (Test-Path $env:LIBGBA)) {
        $libgba = $env:LIBGBA
    } elseif ($devkitPro -and (Test-Path (Join-Path $devkitPro "libgba"))) {
        $libgba = Join-Path $devkitPro "libgba"
    }

    $checks = @(
        [pscustomobject]@{ Name = "GSM source"; Ok = Test-Path (Join-Path $sourceDir "Makefile") },
        [pscustomobject]@{ Name = "Node.js"; Ok = [bool](Find-Tool "node.exe") },
        [pscustomobject]@{ Name = "ImageMagick"; Ok = [bool](Find-Tool "magick.exe") },
        [pscustomobject]@{ Name = "FFmpeg"; Ok = [bool](Find-Tool "ffmpeg.exe") },
        [pscustomobject]@{ Name = "FFprobe"; Ok = [bool](Find-Tool "ffprobe.exe") },
        [pscustomobject]@{ Name = "DEVKITPRO"; Ok = [bool]$devkitPro },
        [pscustomobject]@{ Name = "DEVKITARM"; Ok = [bool]$devkitArm },
        [pscustomobject]@{ Name = "LIBGBA"; Ok = [bool]$libgba },
        [pscustomobject]@{ Name = "libgba headers"; Ok = $libgba -and (Test-Path (Join-Path $libgba "include\gba_video.h")) },
        [pscustomobject]@{ Name = "make"; Ok = [bool](Get-Command make -ErrorAction SilentlyContinue) -or ($devkitPro -and (Test-Path (Join-Path $devkitPro "msys2\usr\bin\make.exe"))) },
        [pscustomobject]@{ Name = "grit"; Ok = [bool](Get-Command grit -ErrorAction SilentlyContinue) -or ($devkitPro -and (Test-Path (Join-Path $devkitPro "tools\bin\grit.exe"))) }
    )

    Write-Host ""
    Write-Host "Environment check"
    foreach ($check in $checks) {
        $status = if ($check.Ok) { "OK " } else { "MISS" }
        Write-Host "[$status] $($check.Name)"
    }

    $missing = $checks | Where-Object { -not $_.Ok }
    if ($missing.Count -gt 0) {
        Write-Host ""
        Write-Host "Missing items remain. If devkitPro items are missing, run this again after selecting GBA/devkitARM/libgba in the updater."
        exit 1
    }
}

Ensure-Dir $toolsDir
Ensure-GsmSource

if (-not $SkipPortableTools) {
    Install-PortableFfmpeg
    Install-PortableNode
    Install-PortableImageMagick
}

Install-DevkitProLauncher
Test-Environment

Write-Host ""
Write-Host "Ready. Build an album with:"
Write-Host '.\BuildAlbum.ps1 "C:\Path\To\Album Folder"'
