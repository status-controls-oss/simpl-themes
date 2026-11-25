# ThemeStore.ps1
# Loads and saves theme JSON files from the themes/ folder.
#
# Schema v2:
# {
#   "schema": 2,
#   "id": "kebab-case-id",
#   "name": "Display Name",
#   "description": "...",
#   "author": "Built-in" | "<user>",
#   "builtin": true|false,
#   "palette": ["#RRGGBB", ... exactly 16 entries ...],
#   "simplWindows": {
#     "BackgroundIdx": 0, "TextIdx": 5,
#     "NoDrivingIdx": 8, "NoDestinationIdx": 10
#   },
#   "simplPlus": {
#     "BackgroundIdx": 0, "TextIdx": 5,
#     "CommentIdx": 2, "StringIdx": 14, "ReservedWordIdx": 15,
#     "PreprocessorIdx": 13, "FunctionsIdx": 8,
#     "font": { "name": "Consolas", "size": 11, "bold": false, "italic": false }
#   }
# }
#
# Roles store an INDEX into the shared palette. Editing a swatch updates
# every role pointing at it. Custom colors are created by editing a swatch,
# not by assigning a free-form color to a role.

$script:SmpwinRoles = @('BackgroundIdx','TextIdx','NoDrivingIdx','NoDestinationIdx')
$script:SplusRoles  = @('BackgroundIdx','TextIdx','CommentIdx','StringIdx',
                        'ReservedWordIdx','PreprocessorIdx','FunctionsIdx')

function Get-ThemesRoot {
    param([string]$ProjectRoot)
    Join-Path $ProjectRoot 'themes'
}

function Get-BuiltinThemesDir {
    param([string]$ProjectRoot)
    Join-Path $ProjectRoot 'themes\builtin'
}

function Get-UserThemesDir {
    param([string]$ProjectRoot)
    Join-Path $ProjectRoot 'themes\user'
}

function Get-ThemeList {
    param([string]$ProjectRoot)
    $folders = @(
        @{ Dir = (Get-BuiltinThemesDir $ProjectRoot); Builtin = $true  }
        @{ Dir = (Get-UserThemesDir    $ProjectRoot); Builtin = $false }
    )
    $themes = foreach ($f in $folders) {
        if (-not (Test-Path $f.Dir)) { continue }
        Get-ChildItem -Path $f.Dir -Filter '*.json' -File | ForEach-Object {
            try {
                $obj = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
                $group = if ($f.Builtin) {
                    if ($obj.group) { $obj.group } else { 'Other' }
                } else {
                    'Your Themes'
                }
                [pscustomobject]@{
                    Id          = if ($obj.id) { $obj.id } else { [IO.Path]::GetFileNameWithoutExtension($_.Name) }
                    Name        = if ($obj.name) { $obj.name } else { $_.BaseName }
                    Description = $obj.description
                    Author      = $obj.author
                    # Builtin status is determined by FOLDER, not the JSON flag.
                    Builtin     = $f.Builtin
                    Group       = $group
                    Path        = $_.FullName
                    Theme       = $obj
                }
            } catch {
                Write-Warning "Skipped malformed theme '$($_.FullName)': $_"
            }
        }
    }
    # Sort: Crestron group first (the install default), Your Themes last,
    # other groups alphabetically. Within a group, names alphabetical.
    return $themes | Sort-Object `
        @{Expression={
            if ($_.Group -eq 'Crestron')    { 0 }
            elseif ($_.Group -eq 'Your Themes') { 2 }
            else                            { 1 }
        }},
        Group, Name
}

function Read-Theme {
    param([string]$Path)
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}

function Save-Theme {
    param(
        [Parameter(Mandatory)] $Theme,
        [Parameter(Mandatory)] [string]$Path
    )
    $json = $Theme | ConvertTo-Json -Depth 10
    Set-Content -LiteralPath $Path -Value $json -Encoding UTF8
}

# --- v1 -> v2 migration ----------------------------------------------------
# Folds the old hex-per-role schema into a palette + indices. Role colors
# that aren't in CustomColors are appended; if the resulting palette would
# exceed 16, unused slots are reused (or, last resort, role colors snap to
# the closest existing palette entry).
function Convert-LegacyTheme {
    param($Theme)

    $palette = @()
    if ($Theme.simplWindows -and $Theme.simplWindows.CustomColors) {
        $palette = @($Theme.simplWindows.CustomColors)
    }
    while ($palette.Count -lt 16) { $palette += '#000000' }

    $newSw = [ordered]@{}
    if ($Theme.simplWindows) {
        $map = @{
            BackgroundIdx     = $Theme.simplWindows.BackgroundColor
            TextIdx           = $Theme.simplWindows.TextColor
            NoDrivingIdx      = $Theme.simplWindows.NoDrivingColor
            NoDestinationIdx  = $Theme.simplWindows.NoDestinationColor
        }
        foreach ($k in $script:SmpwinRoles) {
            $newSw[$k] = (Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $map[$k])
        }
    }

    $newSp = [ordered]@{}
    if ($Theme.simplPlus) {
        $colors = $Theme.simplPlus.colors
        if ($colors) {
            $newSp['BackgroundIdx']    = Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $colors.Background
            $newSp['TextIdx']          = Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $colors.Text
            $newSp['CommentIdx']       = Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $colors.Comment
            $newSp['StringIdx']        = Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $colors.String
            $newSp['ReservedWordIdx']  = Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $colors.ReservedWord
            $newSp['PreprocessorIdx']  = Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $colors.Preprocessor
            $newSp['FunctionsIdx']     = Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $colors.Functions
        }
        if ($Theme.simplPlus.font) { $newSp['font'] = $Theme.simplPlus.font }
    }

    $out = [ordered]@{
        schema      = 2
        id          = $Theme.id
        name        = $Theme.name
        description = $Theme.description
        author      = $Theme.author
        builtin     = [bool]$Theme.builtin
        palette     = $palette
    }
    if ($newSw.Count) { $out['simplWindows'] = [pscustomobject]$newSw }
    if ($newSp.Count) { $out['simplPlus']    = [pscustomobject]$newSp }
    return [pscustomobject]$out
}

# Returns an index into the palette where $Hex lives. If not present, picks
# the first index not yet referenced by any role being migrated (a "free"
# slot) and overwrites it. If no truly free slot exists, snaps to the
# closest existing entry by Euclidean RGB distance.
function Find-OrInsertSwatch {
    param([ref]$Palette, [string]$Hex)
    if (-not $Hex) { return 0 }
    $hexN = $Hex.ToUpper()
    $p = $Palette.Value
    for ($i = 0; $i -lt $p.Count; $i++) {
        if (($p[$i]).ToUpper() -eq $hexN) { return $i }
    }
    # Insert into first all-black slot beyond what's already populated.
    for ($i = 0; $i -lt $p.Count; $i++) {
        if (($p[$i]).ToUpper() -eq '#000000') {
            $p[$i] = $Hex
            $Palette.Value = $p
            return $i
        }
    }
    # Fallback: nearest palette entry
    $target = ConvertFrom-HexColor $Hex
    $best = 0; $bestD = [int]::MaxValue
    for ($i = 0; $i -lt $p.Count; $i++) {
        $c = ConvertFrom-HexColor $p[$i]
        $d = (($c.R - $target.R) * ($c.R - $target.R)) +
             (($c.G - $target.G) * ($c.G - $target.G)) +
             (($c.B - $target.B) * ($c.B - $target.B))
        if ($d -lt $bestD) { $bestD = $d; $best = $i }
    }
    return $best
}

# Returns a resolved view: each role replaced with its actual hex.
function Resolve-ThemeColors {
    param($Theme)
    $p = $Theme.palette
    $sw = $null
    if ($Theme.simplWindows) {
        $sw = [pscustomobject]@{
            BackgroundColor    = $p[[int]$Theme.simplWindows.BackgroundIdx]
            TextColor          = $p[[int]$Theme.simplWindows.TextIdx]
            NoDrivingColor     = $p[[int]$Theme.simplWindows.NoDrivingIdx]
            NoDestinationColor = $p[[int]$Theme.simplWindows.NoDestinationIdx]
            CustomColors       = @($p)
        }
    }
    $sp = $null
    if ($Theme.simplPlus) {
        $sp = [pscustomobject]@{
            colors = [pscustomobject]@{
                Background   = $p[[int]$Theme.simplPlus.BackgroundIdx]
                Text         = $p[[int]$Theme.simplPlus.TextIdx]
                Comment      = $p[[int]$Theme.simplPlus.CommentIdx]
                String       = $p[[int]$Theme.simplPlus.StringIdx]
                ReservedWord = $p[[int]$Theme.simplPlus.ReservedWordIdx]
                Preprocessor = $p[[int]$Theme.simplPlus.PreprocessorIdx]
                Functions    = $p[[int]$Theme.simplPlus.FunctionsIdx]
            }
            font = $Theme.simplPlus.font
        }
    }
    return [pscustomobject]@{ simplWindows = $sw; simplPlus = $sp }
}

# Project the resolved smpwin colors into the @{KEY = @{R;G;B}} shape that
# Set-SmpwinColors expects.
function Get-SmpwinValuesFromTheme {
    param($Theme)
    $r = (Resolve-ThemeColors $Theme).simplWindows
    if (-not $r) { return $null }
    $out = @{}
    foreach ($k in 'BackgroundColor','TextColor','NoDrivingColor','NoDestinationColor') {
        $rgb = ConvertFrom-HexColor $r.$k
        $out[$k] = @{ R = $rgb.R; G = $rgb.G; B = $rgb.B }
    }
    for ($i = 0; $i -lt 16; $i++) {
        $rgb = ConvertFrom-HexColor $r.CustomColors[$i]
        $out["CustomColor$i"] = @{ R = $rgb.R; G = $rgb.G; B = $rgb.B }
    }
    return $out
}

# Build a v2 theme object from the current live settings.
function New-ThemeFromCurrent {
    param(
        [string]$Id,
        [string]$Name,
        [string]$Description = '',
        [string]$Author = $env:USERNAME
    )
    $sw    = Get-SmpwinColors
    $splus = Get-SplusEditorSettings

    # Palette = SIMPL Windows custom colors, padded.
    $palette = @()
    for ($i = 0; $i -lt 16; $i++) {
        $key = "CustomColor$i"
        if ($sw.Contains($key)) {
            $c = $sw[$key]
            $palette += (ConvertTo-HexColor -R $c.R -G $c.G -B $c.B)
        } else {
            $palette += '#000000'
        }
    }

    $theme = [ordered]@{
        schema = 2; id = $Id; name = $Name; description = $Description
        author = $Author; builtin = $false; palette = $palette
    }

    if ($sw.Count -gt 0) {
        $swObj = [ordered]@{}
        $roleMap = @{
            BackgroundIdx    = 'BackgroundColor'
            TextIdx          = 'TextColor'
            NoDrivingIdx     = 'NoDrivingColor'
            NoDestinationIdx = 'NoDestinationColor'
        }
        foreach ($k in $script:SmpwinRoles) {
            $sourceKey = $roleMap[$k]
            if ($sw.Contains($sourceKey)) {
                $c = $sw[$sourceKey]
                $hex = ConvertTo-HexColor -R $c.R -G $c.G -B $c.B
                $swObj[$k] = (Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $hex)
            } else {
                $swObj[$k] = 0
            }
        }
        $theme.simplWindows = [pscustomobject]$swObj
        $theme.palette = $palette
    }

    if ($splus.Available -and ($splus.Colors.Count -gt 0 -or $splus.Font.Count -gt 0)) {
        $spObj = [ordered]@{}
        $roleMap = @{
            BackgroundIdx   = 'Background';   TextIdx         = 'Text'
            CommentIdx      = 'Comment';      StringIdx       = 'String'
            ReservedWordIdx = 'ReservedWord'; PreprocessorIdx = 'Preprocessor'
            FunctionsIdx    = 'Functions'
        }
        foreach ($k in $script:SplusRoles) {
            $sourceKey = $roleMap[$k]
            if ($splus.Colors.Contains($sourceKey)) {
                $c = $splus.Colors[$sourceKey]
                $hex = ConvertTo-HexColor -R $c.R -G $c.G -B $c.B
                $spObj[$k] = (Find-OrInsertSwatch -Palette ([ref]$palette) -Hex $hex)
            } else {
                $spObj[$k] = 0
            }
        }
        if ($splus.Font.Count) {
            $font = [ordered]@{}
            if ($splus.Font.Contains('FontName'))   { $font.name = $splus.Font['FontName'] }
            if ($splus.Font.Contains('FontSize'))   { $font.size = [int]$splus.Font['FontSize'] }
            if ($splus.Font.Contains('FontBold'))   { $font.bold = [bool]([int]$splus.Font['FontBold']) }
            if ($splus.Font.Contains('FontItalic')) { $font.italic = [bool]([int]$splus.Font['FontItalic']) }
            $spObj.font = [pscustomobject]$font
        }
        $theme.simplPlus = [pscustomobject]$spObj
        $theme.palette = $palette
    }

    return [pscustomobject]$theme
}
