# SimplBridge.ps1
# Reads and writes Crestron SIMPL Windows and SIMPL+ theme settings.
#
# SIMPL Windows: <InstallDir>\smpwin.ini  [Colors]   (typically Program Files (x86)\Crestron\Simpl)
# SIMPL+      : HKLM:\Software\WOW6432Node\Crestron Electronics Inc.\SIMPL+\EditorSettings
#
# The install dir is resolved at load time via Get-SimplPaths; users on
# non-default installs can override via %APPDATA%\simpl-themes\config.json.

# Populated lazily by Get-SimplPaths.
$script:SmpwinIniPath = $null
$script:SplusRegPath  = $null
$script:CachedPaths   = $null

# --- Path resolution -------------------------------------------------------
function Get-SimplConfigPath {
    return (Join-Path $env:APPDATA 'simpl-themes\config.json')
}

function Read-SimplConfig {
    $p = Get-SimplConfigPath
    if (-not (Test-Path $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json) } catch { return $null }
}

function Save-SimplConfig {
    param($Config)
    $p = Get-SimplConfigPath
    $dir = Split-Path -Parent $p
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $Config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $p -Encoding UTF8
}

# Returns @{ InstallDir; SmpwinIniPath; SplusRegPath; Source }
# Source: 'argument' | 'config' | 'registry' | 'default' | 'missing'
# -InstallDir pins the install for this session without touching config.json.
# The GUI uses it to hand its resolved path to the elevated apply, which may run
# as a different account (with a different %APPDATA%) when UAC asked for an
# admin's credentials.
function Get-SimplPaths {
    param([switch]$Refresh, [string]$InstallDir)
    if (-not $Refresh -and -not $InstallDir -and $script:CachedPaths) { return $script:CachedPaths }

    $splusReg = 'HKLM:\Software\WOW6432Node\Crestron Electronics Inc.\SIMPL+\EditorSettings'
    $set = {
        param([string]$Dir, [string]$Source)
        $p = [pscustomobject]@{
            InstallDir    = $Dir
            SmpwinIniPath = if ($Dir) { Join-Path $Dir 'smpwin.ini' } else { $null }
            SplusRegPath  = $splusReg
            Source        = $Source
        }
        $script:CachedPaths   = $p
        $script:SmpwinIniPath = $p.SmpwinIniPath
        $script:SplusRegPath  = $p.SplusRegPath
        return $p
    }

    # 0. Explicit install dir from the caller
    if ($InstallDir) {
        if (-not (Test-Path -LiteralPath (Join-Path $InstallDir 'smpwin.ini'))) {
            throw "smpwin.ini not found in: $InstallDir"
        }
        return (& $set $InstallDir 'argument')
    }

    # 1. User override via %APPDATA%\simpl-themes\config.json
    $cfg = Read-SimplConfig
    if ($cfg -and $cfg.installDir -and (Test-Path (Join-Path $cfg.installDir 'smpwin.ini'))) {
        return (& $set $cfg.installDir 'config')
    }

    # 2. Windows uninstall registry entries for "SIMPL Windows"
    foreach ($root in 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
                       'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
        if (-not (Test-Path $root)) { continue }
        $hits = Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
            try { Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue } catch {}
        } | Where-Object { $_.DisplayName -match 'SIMPL\s*Windows' -or $_.DisplayName -match 'Crestron.*SIMPL' }
        foreach ($h in $hits) {
            if ($h.InstallLocation -and (Test-Path (Join-Path $h.InstallLocation 'smpwin.ini'))) {
                return (& $set $h.InstallLocation 'registry')
            }
        }
    }

    # 3. Standard candidate locations
    $candidates = @(
        "${env:ProgramFiles(x86)}\Crestron\Simpl",
        "$env:ProgramFiles\Crestron\Simpl",
        'C:\Program Files (x86)\Crestron\Simpl',
        'C:\Program Files\Crestron\Simpl'
    ) | Where-Object { $_ }
    foreach ($dir in $candidates) {
        if (Test-Path (Join-Path $dir 'smpwin.ini')) {
            return (& $set $dir 'default')
        }
    }

    # 4. Not found
    return (& $set $null 'missing')
}

function Set-SimplInstallDirOverride {
    param([Parameter(Mandatory)] [string]$Dir)
    $ini = Join-Path $Dir 'smpwin.ini'
    if (-not (Test-Path $ini)) {
        throw "smpwin.ini not found in: $Dir"
    }
    $cfg = Read-SimplConfig
    if (-not $cfg) { $cfg = [pscustomobject]@{} }
    if ($cfg.PSObject.Properties['installDir']) {
        $cfg.installDir = $Dir
    } else {
        $cfg | Add-Member -NotePropertyName installDir -NotePropertyValue $Dir -Force
    }
    Save-SimplConfig $cfg
    Get-SimplPaths -Refresh | Out-Null
}

# Resolve once at module load so functions can use $script:SmpwinIniPath.
[void](Get-SimplPaths)

# --- COLORREF helpers ------------------------------------------------------
# Windows COLORREF: 0x00BBGGRR  (low byte is red).
function ConvertTo-ColorRef {
    param([int]$R,[int]$G,[int]$B)
    return ([int]$R) -bor (([int]$G) -shl 8) -bor (([int]$B) -shl 16)
}
function ConvertFrom-ColorRef {
    param([int]$Value)
    [pscustomobject]@{
        R = $Value -band 0xFF
        G = ($Value -shr 8)  -band 0xFF
        B = ($Value -shr 16) -band 0xFF
    }
}
function ConvertTo-HexColor {
    param([int]$R,[int]$G,[int]$B)
    return ('#{0:X2}{1:X2}{2:X2}' -f $R,$G,$B)
}
function ConvertFrom-HexColor {
    param([string]$Hex)
    $h = $Hex.TrimStart('#')
    if ($h.Length -ne 6) { throw "Hex color must be #RRGGBB: '$Hex'" }
    [pscustomobject]@{
        R = [Convert]::ToInt32($h.Substring(0,2),16)
        G = [Convert]::ToInt32($h.Substring(2,2),16)
        B = [Convert]::ToInt32($h.Substring(4,2),16)
    }
}

# --- Running editors -------------------------------------------------------
# SIMPL Windows and SIMPL+ load their colors at startup and write their own
# copy back when they exit, so applying while either is open gets undone.
# SPlusCC.exe (the compiler) holds no editor settings, so it isn't listed.
$script:SimplEditorProcesses = [ordered]@{
    'smpwin'      = 'SIMPL Windows'
    'S3_SPls'     = 'SIMPL+'
    'S3_SPls.orig' = 'SIMPL+'
}

# Returns the display names of any running editors, e.g. @('SIMPL Windows').
function Get-RunningSimplEditors {
    $names = foreach ($p in $script:SimplEditorProcesses.Keys) {
        if (Get-Process -Name $p -ErrorAction SilentlyContinue) { $script:SimplEditorProcesses[$p] }
    }
    return @($names | Select-Object -Unique)
}

# --- Admin detection -------------------------------------------------------
function Test-IsAdmin {
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object System.Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

# --- INI parsing (preserves comments, blank lines, ordering) ---------------
function Read-IniFile {
    param([string]$Path)
    $sections = [ordered]@{}
    $current  = $null
    if (-not (Test-Path $Path)) { return $sections }
    foreach ($line in Get-Content -LiteralPath $Path) {
        $trim = $line.Trim()
        if ($trim -match '^\[(.+)\]$') {
            $current = $Matches[1]
            if (-not $sections.Contains($current)) { $sections[$current] = [ordered]@{} }
        } elseif ($current -and $trim -match '^([^;=][^=]*?)=(.*)$') {
            $sections[$current][$Matches[1].Trim()] = $Matches[2]
        }
    }
    return $sections
}

# Writes updated values for a single section, preserving every other section
# and the original line ordering for keys that already exist.
function Write-IniSection {
    param(
        [string]$Path,
        [string]$Section,
        [hashtable]$Values
    )
    $lines    = if (Test-Path $Path) { Get-Content -LiteralPath $Path } else { @() }
    $out      = New-Object System.Collections.Generic.List[string]
    $inTarget = $false
    $written  = @{}

    foreach ($line in $lines) {
        $trim = $line.Trim()
        if ($trim -match '^\[(.+)\]$') {
            if ($inTarget) {
                foreach ($k in $Values.Keys) {
                    if (-not $written.ContainsKey($k)) { $out.Add("$k=$($Values[$k])") }
                }
            }
            $inTarget = ($Matches[1] -eq $Section)
            $written  = @{}
            $out.Add($line)
            continue
        }
        if ($inTarget -and $trim -match '^([^;=][^=]*?)=(.*)$') {
            $key = $Matches[1].Trim()
            if ($Values.ContainsKey($key)) {
                $out.Add("$key=$($Values[$key])")
                $written[$key] = $true
                continue
            }
        }
        $out.Add($line)
    }

    if ($inTarget) {
        foreach ($k in $Values.Keys) {
            if (-not $written.ContainsKey($k)) { $out.Add("$k=$($Values[$k])") }
        }
    } elseif (-not ($lines | Where-Object { $_ -match "^\[$([regex]::Escape($Section))\]$" })) {
        $out.Add("[$Section]")
        foreach ($k in $Values.Keys) { $out.Add("$k=$($Values[$k])") }
    }

    # 'Default' = the system ANSI code page, which is what Get-Content read the
    # file as (and what SIMPL writes). ASCII would turn any non-ASCII character
    # elsewhere in the file (e.g. accented MRU paths) into '?'.
    Set-Content -LiteralPath $Path -Value $out -Encoding Default
}

# --- SIMPL Windows ---------------------------------------------------------
# Field set: BackgroundColor, TextColor, NoDrivingColor, NoDestinationColor,
# CustomColor0..CustomColor15 - all stored as decimal COLORREF.

$script:SmpwinColorKeys = @(
    'BackgroundColor','TextColor','NoDrivingColor','NoDestinationColor'
) + (0..15 | ForEach-Object { "CustomColor$_" })

function Get-SmpwinColors {
    if (-not $script:SmpwinIniPath -or -not (Test-Path $script:SmpwinIniPath)) { return [ordered]@{} }
    $ini = Read-IniFile -Path $script:SmpwinIniPath
    $result = [ordered]@{}
    if ($ini.Contains('Colors')) {
        foreach ($k in $script:SmpwinColorKeys) {
            if ($ini['Colors'].Contains($k)) {
                $v = [int]$ini['Colors'][$k]
                $rgb = ConvertFrom-ColorRef $v
                $result[$k] = $rgb
            }
        }
    }
    return $result
}

function Set-SmpwinColors {
    param([hashtable]$Colors)  # key -> @{R;G;B}
    if (-not $script:SmpwinIniPath) {
        throw "SIMPL Windows install not found. Use the GUI's 'Locate SIMPL install...' button or set %APPDATA%\simpl-themes\config.json."
    }
    $values = @{}
    foreach ($k in $Colors.Keys) {
        $c = $Colors[$k]
        $values[$k] = (ConvertTo-ColorRef -R $c.R -G $c.G -B $c.B).ToString()
    }
    Write-IniSection -Path $script:SmpwinIniPath -Section 'Colors' -Values $values
}

# --- SIMPL+ ----------------------------------------------------------------
# Color fields (DWORD COLORREF): Background, Text, ReservedWord,
# Preprocessor, Comment, String, Functions
# Font fields: FontName (string), FontSize (DWORD), FontBold (0|1),
# FontItalic (0|1)

$script:SplusColorKeys = @(
    'Background','Text','ReservedWord','Preprocessor','Comment','String','Functions'
)
$script:SplusFontKeys = @('FontName','FontSize','FontBold','FontItalic')

function Get-SplusEditorSettings {
    $out = [pscustomobject]@{
        Colors = [ordered]@{}
        Font   = [ordered]@{}
        Available = $false
    }
    if (-not (Test-Path $script:SplusRegPath)) { return $out }
    $out.Available = $true
    $props = Get-ItemProperty -Path $script:SplusRegPath -ErrorAction SilentlyContinue
    foreach ($k in $script:SplusColorKeys) {
        if ($null -ne $props.$k) {
            $out.Colors[$k] = ConvertFrom-ColorRef ([int]$props.$k)
        }
    }
    foreach ($k in $script:SplusFontKeys) {
        if ($null -ne $props.$k) { $out.Font[$k] = $props.$k }
    }
    return $out
}

function Set-SplusEditorSettings {
    param(
        [hashtable]$Colors,   # key -> @{R;G;B}
        [hashtable]$Font      # FontName/FontSize/FontBold/FontItalic
    )
    if (-not (Test-IsAdmin)) {
        throw "Writing to HKLM requires Administrator. Run elevated, or use the GUI's Apply button (it prompts for UAC)."
    }
    if (-not (Test-Path $script:SplusRegPath)) {
        New-Item -Path $script:SplusRegPath -Force | Out-Null
    }
    # IMPORTANT: SIMPL+ stores ALL its EditorSettings values as REG_SZ (string),
    # including the numeric COLORREFs and FontSize. If we write REG_DWORD,
    # SIMPL+ silently fails to read the value, falls back to 0 (= black), and
    # eventually overwrites our REG_DWORDs with REG_SZ "0" on its next save.
    # So everything goes in as String. Set-ItemProperty doesn't change an
    # existing value's type, so we Remove-then-Create to guarantee REG_SZ.
    $writeRegSz = {
        param([string]$Name, [string]$Value)
        $key = Get-Item -LiteralPath $script:SplusRegPath
        if ($key.GetValueNames() -contains $Name) {
            Remove-ItemProperty -LiteralPath $script:SplusRegPath -Name $Name -Force
        }
        New-ItemProperty -LiteralPath $script:SplusRegPath -Name $Name -Value $Value -PropertyType String | Out-Null
    }
    if ($Colors) {
        foreach ($k in $Colors.Keys) {
            $c = $Colors[$k]
            $v = ConvertTo-ColorRef -R $c.R -G $c.G -B $c.B
            & $writeRegSz -Name $k -Value ([string]$v)
        }
    }
    if ($Font) {
        foreach ($k in $Font.Keys) {
            $raw = $Font[$k]
            $v = if ($k -eq 'FontName') {
                [string]$raw
            } elseif ($raw -is [bool]) {
                if ($raw) { '1' } else { '0' }
            } else {
                [string]([int]$raw)
            }
            & $writeRegSz -Name $k -Value $v
        }
    }
}

# --- Backup ----------------------------------------------------------------
function Backup-CurrentSettings {
    param([string]$BackupRoot,[string]$Label = (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $dir = Join-Path $BackupRoot $Label
    New-Item -ItemType Directory -Force -Path $dir | Out-Null

    # Either editor may be absent (e.g. a SIMPL+-only machine); back up what exists.
    if ($script:SmpwinIniPath -and (Test-Path -LiteralPath $script:SmpwinIniPath)) {
        Copy-Item -LiteralPath $script:SmpwinIniPath -Destination (Join-Path $dir 'smpwin.ini')
    }

    if ($script:SplusRegPath -and (Test-Path -LiteralPath $script:SplusRegPath)) {
        $reg = Join-Path $dir 'SIMPL+EditorSettings.reg'
        # reg.exe export wants the native registry path (no PSDrive colon).
        $native = 'HKLM\Software\WOW6432Node\Crestron Electronics Inc.\SIMPL+\EditorSettings'
        & reg.exe export $native $reg /y | Out-Null
    }

    return $dir
}
