# GSM Player GBA Album Builder

Turn a music album folder into a Game Boy Advance ROM using the GSM Player UI fork.

## Files

- `InstallRequirements.ps1`: downloads or updates the required GSM Player source repo and portable tools.
- `BuildAlbum.ps1`: builds one `.gba` ROM from a music folder.
- `README.md`: this guide.

## First Setup

Open PowerShell in this folder and run:

```powershell
.\InstallRequirements.ps1
```

This creates:

- `.gsmplayer-gba/`: the GSM Player UI fork, cloned from GitHub.
- `.tools/`: portable FFmpeg, Node.js, and ImageMagick when they are missing.

If devkitPro is missing, the installer downloads and launches the official devkitPro updater.
Choose the GBA/devkitARM packages, including libgba, then run `.\InstallRequirements.ps1` again.

## Build A ROM

```powershell
.\BuildAlbum.ps1 "C:\Path\To\Artist\Album"
```

The final ROM appears in:

```text
dist\
```

When an artist name is detected, the output file is named:

```text
Artist - Album.gba
```

If the artist is unknown, it falls back to:

```text
Album.gba
```

## Album Lookup

Album art and metadata are searched in this order:

1. Audio file metadata: `album_artist`/`artist` + `album`
2. Parent folder + album folder
3. Album folder only

Use this if you want to skip online artwork search:

```powershell
.\BuildAlbum.ps1 "C:\Path\To\Album" -SkipArtworkSearch
```

## Supported Audio

WAV works directly. MP3, FLAC, M4A, AAC, OGG, OPUS, and WMA are converted through FFmpeg.

## Credits

This project is a small PowerShell wrapper around existing tools and projects:

- GSM Player GBA UI fork: `benwiley4000/gsmplayer-gba`
- Original GSM Player/GSM GBA work: Damian Yerrick / pinobatch
- FFmpeg for audio conversion
- Node.js for the bundled artwork conversion script used by the GSM Player fork
- ImageMagick for album artwork resizing
- devkitPro/devkitARM/libgba for GBA builds

This repository does not vendor those upstream projects. `InstallRequirements.ps1` downloads
or updates them into local ignored folders such as `.gsmplayer-gba/` and `.tools/`.

## Update

Run this again whenever you want to update the GSM source fork or repair missing tools:

```powershell
.\InstallRequirements.ps1
```
