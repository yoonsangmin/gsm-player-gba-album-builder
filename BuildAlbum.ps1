param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$MusicFolder,

    [string]$OutputFolder = "dist",

    [switch]$SkipArtworkSearch
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$sourceDir = Join-Path $root ".gsmplayer-gba"
$toolsDir = Join-Path $root ".tools"

function Find-Tool {
    param([string]$Name)

    $portable = Get-ChildItem -LiteralPath $toolsDir -Recurse -Filter $Name -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($portable) {
        return $portable.FullName
    }

    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    return $null
}

function Invoke-NativeUtf8Output {
    param(
        [string]$FilePath,
        [string[]]$Arguments
    )

    $originalConsoleOutputEncoding = [Console]::OutputEncoding
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false

    try {
        [Console]::OutputEncoding = $utf8NoBom
        $output = & $FilePath @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw "Command failed with exit code $LASTEXITCODE."
        }
        return ($output -join [Environment]::NewLine)
    } finally {
        [Console]::OutputEncoding = $originalConsoleOutputEncoding
    }
}

function Add-ToolPaths {
    $devkitPro = $null
    if ($env:DEVKITPRO -and (Test-Path $env:DEVKITPRO)) {
        $devkitPro = $env:DEVKITPRO
    } elseif (Test-Path "C:\devkitPro") {
        $devkitPro = "C:\devkitPro"
    }

    if ($devkitPro) {
        $devkitProMake = $devkitPro -replace '\\', '/'
        $env:DEVKITPRO = $devkitProMake
        $env:DEVKITARM = "$devkitProMake/devkitARM"
        $env:LIBGBA = "$devkitProMake/libgba"
        $env:PATH = (Join-Path $devkitPro "devkitARM\bin") + ";" +
            (Join-Path $devkitPro "tools\bin") + ";" +
            (Join-Path $devkitPro "msys2\usr\bin") + ";" +
            $env:PATH
    }

    foreach ($dir in Get-ChildItem -LiteralPath $toolsDir -Directory -ErrorAction SilentlyContinue) {
        if ($dir.Name -like "node-v*-win-x64") {
            $env:PATH = $dir.FullName + ";" + $env:PATH
        }
        if ($dir.Name -like "ffmpeg-*") {
            $bin = Join-Path $dir.FullName "bin"
            if (Test-Path $bin) {
                $env:PATH = $bin + ";" + $env:PATH
            }
        }
        if ($dir.Name -like "ImageMagick*") {
            $env:PATH = $dir.FullName + ";" + $env:PATH
        }
    }
}

function Limit-GbaText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return "Unknown"
    }
    $clean = ($Text -replace '[\r\n\t]+', ' ').Trim()
    if ($clean.Length -gt 27) {
        return $clean.Substring(0, 27)
    }
    return $clean
}

function Escape-CString {
    param([string]$Text)
    return (($Text -replace '\\', '\\') -replace '"', '\"')
}

function ConvertTo-SafeFileName {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ""
    }

    $safe = ($Text -replace '[\\/:*?"<>|]', '_').Trim()
    $safe = $safe -replace '\s+', ' '
    return $safe.TrimEnd(". ")
}

function Test-KnownArtistName {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $false
    }

    $normalized = $Text.Trim().ToLowerInvariant()
    return @("unknown", "unknown artist", "various", "various artists") -notcontains $normalized
}

function Normalize-SearchText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ""
    }
    return ($Text -replace '[^\p{L}\p{Nd}]', '').ToLowerInvariant()
}

function Remove-SearchQualifierText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ""
    }

    $clean = $Text -replace '\s*[\(\[\{\uFF08\uFF3B\u3010].*?[\)\]\}\uFF09\uFF3D\u3011]\s*', ' '
    $clean = $clean -replace '\s+', ' '
    return $clean.Trim()
}

function Get-TagValue {
    param(
        [object]$Tags,
        [string[]]$Names
    )

    if (-not $Tags) {
        return $null
    }

    foreach ($name in $Names) {
        $normalizedName = $name -replace '[^A-Za-z0-9]', ''
        $property = $Tags.PSObject.Properties |
            Where-Object { ($_.Name -replace '[^A-Za-z0-9]', '') -eq $normalizedName } |
            Select-Object -First 1

        if ($property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            return [string]$property.Value
        }
    }

    return $null
}

function Get-AudioMetadataCandidate {
    param(
        [object[]]$AudioFiles,
        [string]$FfprobePath
    )

    if (-not $FfprobePath) {
        return $null
    }

    foreach ($file in ($AudioFiles | Select-Object -First 8)) {
        try {
            $tagEntries = "format_tags=album,ALBUM,album_artist,ALBUMARTIST,artist,ARTIST,composer,COMPOSER,performer,PERFORMER"
            $json = Invoke-NativeUtf8Output -FilePath $FfprobePath -Arguments @(
                "-v", "quiet",
                "-print_format", "json",
                "-show_entries", $tagEntries,
                $file.FullName
            )
            if (-not $json) {
                continue
            }

            $metadata = $json | ConvertFrom-Json
            $tags = $metadata.format.tags
            $album = Get-TagValue -Tags $tags -Names @("album", "collection")
            $artist = Get-TagValue -Tags $tags -Names @("album_artist", "albumartist", "album artist", "artist")

            if (-not [string]::IsNullOrWhiteSpace($album)) {
                $query = $album
                if (-not [string]::IsNullOrWhiteSpace($artist)) {
                    $query = "$artist $album"
                }

                return [pscustomobject]@{
                    query = $query
                    artist = $artist
                    album = $album
                    source = "audio metadata"
                }
            }
        } catch {
            Write-Warning "Could not read metadata from '$($file.Name)'. $($_.Exception.Message)"
        }
    }

    return $null
}

function Get-SimplifiedMetadataCandidate {
    param([object]$Candidate)

    if (-not $Candidate) {
        return $null
    }

    $album = Remove-SearchQualifierText $Candidate.album
    $artist = Remove-SearchQualifierText $Candidate.artist
    if ([string]::IsNullOrWhiteSpace($album)) {
        return $null
    }

    $query = $album
    if ((Test-KnownArtistName $artist) -and ((Normalize-SearchText $artist) -ne (Normalize-SearchText $album))) {
        $query = "$artist $album"
    }

    if ((Normalize-SearchText $query) -eq (Normalize-SearchText $Candidate.query)) {
        return $null
    }

    return [pscustomobject]@{
        query = $query
        artist = if (Test-KnownArtistName $artist) { $artist } else { $Candidate.artist }
        album = $album
        source = "audio metadata simplified"
    }
}

function Get-AlbumInfo {
    param(
        [string]$Query,
        [string]$FallbackArtist = "Unknown Artist",
        [string]$FallbackAlbum = $Query
    )

    $fallback = @{
        artist = $FallbackArtist
        album = $FallbackAlbum
        artworkUrl = $null
        found = $false
    }

    if ($SkipArtworkSearch) {
        return $fallback
    }

    $encodedQuery = [uri]::EscapeDataString($Query)
    $url = "https://itunes.apple.com/search?term=$encodedQuery&media=music&entity=album&country=US&limit=10"

    try {
        $response = Invoke-RestMethod -Uri $url -UseBasicParsing
        if (-not $response.results -or $response.resultCount -lt 1) {
            return $fallback
        }

        $normalizedQuery = Normalize-SearchText $Query
        $ranked = for ($i = 0; $i -lt $response.results.Count; $i++) {
            $item = $response.results[$i]
            $collection = Normalize-SearchText $item.collectionName
            $candidate = Normalize-SearchText ($item.artistName + " " + $item.collectionName)

            $score = 3
            if ($collection -eq $normalizedQuery) {
                $score = 0
            } elseif ($collection.StartsWith($normalizedQuery)) {
                $score = 1
            } elseif ($candidate.Contains($normalizedQuery)) {
                $score = 2
            }

            [pscustomobject]@{
                score = $score
                index = $i
                item = $item
            }
        }

        $best = ($ranked | Sort-Object score, index | Select-Object -First 1).item
        return @{
            artist = $best.artistName
            album = $best.collectionName
            artworkUrl = $best.artworkUrl100
            found = $true
        }
    } catch {
        Write-Warning "Album lookup failed. $($_.Exception.Message)"
        return $fallback
    }
}

function Get-BestAlbumInfo {
    param([object[]]$Candidates)

    foreach ($candidate in $Candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate.query)) {
            continue
        }

        Write-Host "Album lookup ($($candidate.source)): $($candidate.query)"
        $info = Get-AlbumInfo `
            -Query $candidate.query `
            -FallbackArtist $candidate.artist `
            -FallbackAlbum $candidate.album

        if ($info.found -or $SkipArtworkSearch) {
            return $info
        }
    }

    $last = $Candidates | Where-Object { -not [string]::IsNullOrWhiteSpace($_.query) } | Select-Object -Last 1
    if ($last) {
        return @{
            artist = $last.artist
            album = $last.album
            artworkUrl = $null
            found = $false
        }
    }

    return @{
        artist = "Unknown Artist"
        album = "Album Folder"
        artworkUrl = $null
        found = $false
    }
}

function Reset-FolderContents {
    param([string]$Path)

    New-Item -ItemType Directory -Force -Path $Path | Out-Null
    Get-ChildItem -LiteralPath $Path -Force |
        Where-Object { $_.Name -ne ".gitignore" } |
        Remove-Item -Recurse -Force
}

Add-ToolPaths

if (-not (Test-Path (Join-Path $sourceDir "Makefile"))) {
    throw "GSM source was not found. Run '.\InstallRequirements.ps1' first."
}

$source = Resolve-Path -LiteralPath $MusicFolder
$folderName = Split-Path -Leaf $source.Path
$parentFolderName = Split-Path -Leaf (Split-Path -Parent $source.Path)

$supportedAudio = @(".wav", ".wave", ".mp3", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wma")
$audioFiles = Get-ChildItem -LiteralPath $source.Path -File |
    Where-Object { $supportedAudio -contains $_.Extension.ToLowerInvariant() } |
    Sort-Object Name

if ($audioFiles.Count -lt 1) {
    throw "No supported audio files found in '$($source.Path)'. Supported: $($supportedAudio -join ', ')"
}

$nodePath = Find-Tool "node.exe"
$magickPath = Find-Tool "magick.exe"
$ffmpegPath = Find-Tool "ffmpeg.exe"
$ffprobePath = Find-Tool "ffprobe.exe"
$makePath = Find-Tool "make.exe"
$gritPath = Find-Tool "grit.exe"
$soxPath = Join-Path $sourceDir "sox.exe"
$gbfsPath = Join-Path $sourceDir "gbfs64\gbfs.exe"

if (-not $nodePath) { throw "Node.js was not found. Run '.\InstallRequirements.ps1'." }
if (-not $magickPath) { throw "ImageMagick was not found. Run '.\InstallRequirements.ps1'." }
if (-not $makePath) { throw "make was not found. Install devkitPro through '.\InstallRequirements.ps1'." }
if (-not $gritPath) { throw "grit was not found. Install devkitPro through '.\InstallRequirements.ps1'." }
if (-not (Test-Path $env:LIBGBA)) { throw "libgba was not found. Install libgba through devkitPro, then run '.\InstallRequirements.ps1'." }
if (-not (Test-Path (Join-Path $env:LIBGBA "include\gba_video.h"))) { throw "libgba headers were not found at '$env:LIBGBA'. Install libgba through devkitPro." }
if (-not (Test-Path $soxPath)) { throw "sox.exe was not found in GSM source. Run '.\InstallRequirements.ps1'." }
if (-not (Test-Path $gbfsPath)) { throw "gbfs.exe was not found in GSM source. Run '.\InstallRequirements.ps1'." }

$hasNonWav = $audioFiles | Where-Object { @(".wav", ".wave") -notcontains $_.Extension.ToLowerInvariant() } | Select-Object -First 1
if ($hasNonWav -and -not $ffmpegPath) {
    throw "Found non-WAV files, but FFmpeg was not found. Run '.\InstallRequirements.ps1'."
}

$metadataCandidate = Get-AudioMetadataCandidate -AudioFiles $audioFiles -FfprobePath $ffprobePath
$folderCandidates = @()
if (-not [string]::IsNullOrWhiteSpace($parentFolderName)) {
    $folderCandidates += [pscustomobject]@{
        query = "$parentFolderName $folderName"
        artist = $parentFolderName
        album = $folderName
        source = "parent folder + album folder"
    }
}
$folderCandidates += [pscustomobject]@{
    query = $folderName
    artist = "Unknown Artist"
    album = $folderName
    source = "album folder"
}

$searchCandidates = @()
if ($metadataCandidate) {
    $searchCandidates += $metadataCandidate
    $simplifiedMetadataCandidate = Get-SimplifiedMetadataCandidate $metadataCandidate
    if ($simplifiedMetadataCandidate) {
        $searchCandidates += $simplifiedMetadataCandidate
    }
}
foreach ($candidate in $folderCandidates) {
    $normalizedCandidate = Normalize-SearchText $candidate.query
    $alreadyAdded = $searchCandidates | Where-Object { (Normalize-SearchText $_.query) -eq $normalizedCandidate } | Select-Object -First 1
    if (-not $alreadyAdded) {
        $searchCandidates += $candidate
    }
}

$wavsDir = Join-Path $sourceDir "wavs"
$gsmsDir = Join-Path $sourceDir "gsms"
$artDir = Join-Path $sourceDir "art"
Reset-FolderContents $wavsDir
Reset-FolderContents $gsmsDir
Reset-FolderContents $artDir

$albumInfo = Get-BestAlbumInfo -Candidates $searchCandidates
$artistName = Limit-GbaText $albumInfo.artist
$albumName = Limit-GbaText $albumInfo.album

$albumHeader = @"
// make sure to keep these vars under 28 chars
char artistName[] = "$(Escape-CString $artistName)";
char albumName[] = "$(Escape-CString $albumName)";
"@
Set-Content -Path (Join-Path $sourceDir "src\album_info.h") -Value $albumHeader -Encoding ASCII

$albumJpg = Join-Path $artDir "album.jpg"
if ($albumInfo.artworkUrl) {
    $artworkUrl = $albumInfo.artworkUrl -replace '100x100bb\.jpg$', '600x600bb.jpg'
    try {
        Invoke-WebRequest -Uri $artworkUrl -OutFile $albumJpg -UseBasicParsing
    } catch {
        Write-Warning "Artwork download failed. Using generated placeholder art. $($_.Exception.Message)"
    }
}

if (-not (Test-Path $albumJpg)) {
    & $magickPath -size 600x600 "xc:#202020" -fill "#f4d35e" -gravity center -pointsize 48 -annotate 0 $albumName $albumJpg
}

$index = 1
foreach ($file in $audioFiles) {
    $safeBase = [IO.Path]::GetFileNameWithoutExtension($file.Name)
    $safeBase = $safeBase -replace '^\s*\d+[\s._-]+', ''
    $safeBase = $safeBase -replace '[^A-Za-z0-9 .()-]', '_'
    $safeBase = ($safeBase -replace '_+', '_').Trim(" _.-")
    if ([string]::IsNullOrWhiteSpace($safeBase)) {
        $safeBase = "Track $index"
    }

    $targetName = "{0:D2} {1}.wav" -f $index, $safeBase
    $targetPath = Join-Path $wavsDir $targetName

    if (@(".wav", ".wave") -contains $file.Extension.ToLowerInvariant()) {
        Copy-Item -LiteralPath $file.FullName -Destination $targetPath
    } else {
        & $ffmpegPath -hide_banner -loglevel error -y -i $file.FullName -ac 1 -ar 44100 $targetPath
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $targetPath)) {
            throw "FFmpeg failed to convert '$($file.FullName)' to '$targetPath'."
        }
    }

    $index++
}

Push-Location $sourceDir
try {
    Write-Host "Resizing album art..."
    & $magickPath $albumJpg -resize 128x128 (Join-Path $artDir "leopard.jpeg")

    Write-Host "Creating GBA album art tiles..."
    & $nodePath (Join-Path $sourceDir "img2gba") (Join-Path $artDir "leopard.jpeg") (Join-Path $sourceDir "src")

    Write-Host "Converting audio to GSM..."
    foreach ($wav in (Get-ChildItem -LiteralPath $wavsDir -Filter *.wav | Sort-Object Name)) {
        $gsmPath = Join-Path $gsmsDir ([IO.Path]::ChangeExtension($wav.Name, ".gsm"))
        & $soxPath $wav.FullName -r 18157 -c 1 $gsmPath
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $gsmPath)) {
            throw "SoX failed to convert '$($wav.FullName)' to '$gsmPath'."
        }
    }

    Write-Host "Packing GSM files..."
    $wavCount = (Get-ChildItem -LiteralPath $wavsDir -Filter *.wav).Count
    $gsmFileItems = Get-ChildItem -LiteralPath $gsmsDir -Filter *.gsm | Sort-Object Name
    if ($gsmFileItems.Count -ne $wavCount) {
        throw "Track count mismatch: $wavCount WAV files but $($gsmFileItems.Count) GSM files. Aborting to avoid a ROM with missing songs."
    }
    $gsmFiles = $gsmFileItems | ForEach-Object { $_.FullName }
    & $gbfsPath (Join-Path $sourceDir "gsmsongs.gbfs") $gsmFiles

    Write-Host "Building ROM..."
    $buildDir = Join-Path $sourceDir "build"
    if (Test-Path $buildDir) {
        Remove-Item -LiteralPath $buildDir -Recurse -Force
    }
    & $makePath -j8
    if ($LASTEXITCODE -ne 0) {
        throw "make failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$outputRoot = Join-Path $root $OutputFolder
New-Item -ItemType Directory -Force -Path $outputRoot | Out-Null
$fullArtistName = ConvertTo-SafeFileName $albumInfo.artist
$fullAlbumName = ConvertTo-SafeFileName $albumInfo.album

if ([string]::IsNullOrWhiteSpace($fullAlbumName)) {
    $fullAlbumName = "allnewgsm"
}

if (Test-KnownArtistName $fullArtistName) {
    $outputFileName = "$fullArtistName - $fullAlbumName"
} else {
    $outputFileName = $fullAlbumName
}

$outputRom = Join-Path $outputRoot "$outputFileName.gba"
Copy-Item -LiteralPath (Join-Path $sourceDir "allnewgsm.gba") -Destination $outputRom -Force

Write-Host ""
Write-Host "Built ROM: $outputRom"
Write-Host "Album: $albumName"
Write-Host "Artist: $artistName"
Write-Host "Tracks: $($audioFiles.Count)"
