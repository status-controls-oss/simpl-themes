# simpl-themes.ps1
# Entry point. Run without arguments for the GUI, or in headless apply mode:
#   simpl-themes.ps1 -ApplyTheme <path.json> [-IncludeSimplWindows] [-IncludeSimplPlus]

[CmdletBinding(DefaultParameterSetName = 'Gui')]
param(
    [Parameter(ParameterSetName = 'Apply', Mandatory)]
    [string]$ApplyTheme,

    [Parameter(ParameterSetName = 'Apply')]
    [switch]$IncludeSimplWindows,

    [Parameter(ParameterSetName = 'Apply')]
    [switch]$IncludeSimplPlus,

    [Parameter(ParameterSetName = 'Apply')]
    [string]$BackupLabel,

    # Where to write the apply log. The GUI passes this so it can show the log
    # if the (hidden) elevated apply fails. Defaults to backups\apply-<ts>.log.
    [Parameter(ParameterSetName = 'Apply')]
    [string]$LogPath,

    # SIMPL Windows install folder (the one containing smpwin.ini). Overrides
    # auto-detection and config.json. The GUI passes the folder it resolved,
    # because an elevated apply can run as another account with its own
    # %APPDATA% (and so never see the user's "Locate SIMPL..." choice).
    [Parameter(ParameterSetName = 'Apply')]
    [string]$InstallDir
)

$ErrorActionPreference = 'Stop'
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$IsGuiMode  = $PSCmdlet.ParameterSetName -ne 'Apply'

# The GUI runs without a visible console, so an error before the window is up
# would otherwise vanish silently. Surface it in a message box instead.
trap {
    $msg = "simpl-themes failed to start:`n`n$($_.Exception.Message)`n`n$($_.ScriptStackTrace)"
    Write-Host $msg
    if ($IsGuiMode) {
        try {
            Add-Type -AssemblyName PresentationFramework
            [System.Windows.MessageBox]::Show($msg, 'SIMPL Themes', 'OK', 'Error') | Out-Null
        } catch {}
    }
    exit 1
}

. (Join-Path $ScriptRoot 'src\SimplBridge.ps1')
. (Join-Path $ScriptRoot 'src\ThemeStore.ps1')

# --- Headless apply mode ---------------------------------------------------
function Invoke-ApplyTheme {
    param(
        [string]$Path,
        [switch]$Sw,
        [switch]$Sp,
        [string]$Label
    )
    $theme = Read-Theme -Path $Path
    if (-not $Label) { $Label = "$([IO.Path]::GetFileNameWithoutExtension($Path))-$(Get-Date -Format 'yyyyMMdd-HHmmss')" }
    $backupDir = Backup-CurrentSettings -BackupRoot (Join-Path $ScriptRoot 'backups') -Label "pre-$Label"
    Write-ApplyStep "Backed up current settings to: $backupDir"

    # Auto-migrate legacy themes before resolving.
    if (-not $theme.schema -or [int]$theme.schema -lt 2 -or -not $theme.palette) {
        $theme = Convert-LegacyTheme $theme
    }
    $resolved = Resolve-ThemeColors $theme

    if ($Sw -and $resolved.simplWindows) {
        $vals = Get-SmpwinValuesFromTheme -Theme $theme
        Set-SmpwinColors -Colors $vals
        Write-ApplyStep "SIMPL Windows: wrote $($vals.Count) values to smpwin.ini"
    }

    if ($Sp -and $resolved.simplPlus) {
        $colors = @{}
        foreach ($p in $resolved.simplPlus.colors.PSObject.Properties) {
            $rgb = ConvertFrom-HexColor $p.Value
            $colors[$p.Name] = @{ R = $rgb.R; G = $rgb.G; B = $rgb.B }
        }
        $font = @{}
        if ($resolved.simplPlus.font) {
            if ($null -ne $resolved.simplPlus.font.name)   { $font.FontName   = $resolved.simplPlus.font.name }
            if ($null -ne $resolved.simplPlus.font.size)   { $font.FontSize   = [int]$resolved.simplPlus.font.size }
            if ($null -ne $resolved.simplPlus.font.bold)   { $font.FontBold   = [int][bool]$resolved.simplPlus.font.bold }
            if ($null -ne $resolved.simplPlus.font.italic) { $font.FontItalic = [int][bool]$resolved.simplPlus.font.italic }
        }
        if ($colors.Count -or $font.Count) {
            Set-SplusEditorSettings -Colors $colors -Font $font
            Write-ApplyStep "SIMPL+: wrote $($colors.Count) color(s) and $($font.Count) font value(s) to registry"
        }
    }
}

if ($PSCmdlet.ParameterSetName -eq 'Apply') {
    $logPath = $LogPath
    if (-not $logPath) {
        $logPath = Join-Path (Join-Path $ScriptRoot 'backups') ("apply-" + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + ".log")
    }
    $logDir = Split-Path -Parent $logPath
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    function Write-ApplyLog {
        param([string]$Line)
        Add-Content -LiteralPath $logPath -Value $Line -Encoding UTF8
        Write-Host $Line
    }
    # A step line stamped with seconds since start, so a slow apply's log shows
    # which step took the time.
    $applyClock = [System.Diagnostics.Stopwatch]::StartNew()
    function Write-ApplyStep {
        param([string]$Line)
        Write-ApplyLog ("[{0,6:N2}s] {1}" -f $applyClock.Elapsed.TotalSeconds, $Line)
    }

    Write-ApplyLog "=== simpl-themes apply ==="
    Write-ApplyLog "Time:      $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff')"
    Write-ApplyLog "Script:    $ScriptRoot"
    Write-ApplyLog "Theme arg: $ApplyTheme"
    Write-ApplyLog "Switches:  -IncludeSimplWindows=$($IncludeSimplWindows.IsPresent)  -IncludeSimplPlus=$($IncludeSimplPlus.IsPresent)"
    Write-ApplyLog "IsAdmin:   $(Test-IsAdmin)"
    Write-ApplyLog ""

    if (-not (Test-IsAdmin)) {
        Write-ApplyLog "ABORT: not running as Administrator."
        exit 1
    }

    $running = Get-RunningSimplEditors
    if ($running.Count) {
        Write-ApplyLog "ABORT: close $($running -join ' and ') first. They save their own settings when they exit, which would undo the theme."
        exit 1
    }
    Write-ApplyStep "Checked SIMPL Windows and SIMPL+ are closed"

    try {
        if ($InstallDir) { [void](Get-SimplPaths -InstallDir $InstallDir) }
        $paths = Get-SimplPaths
        Write-ApplyLog "SIMPL:     $($paths.InstallDir)  ($($paths.Source))"
        Write-ApplyLog ""

        $rawTheme = Read-Theme -Path $ApplyTheme
        Write-ApplyLog "--- raw theme JSON ---"
        Write-ApplyLog ($rawTheme | ConvertTo-Json -Depth 10)
        Write-ApplyLog ""

        if ($rawTheme.schema -and [int]$rawTheme.schema -ge 2 -and $rawTheme.palette) {
            $r = Resolve-ThemeColors $rawTheme
            Write-ApplyLog "--- resolved simplPlus.colors ---"
            foreach ($p in $r.simplPlus.colors.PSObject.Properties) {
                Write-ApplyLog ("  {0,-14} = {1}" -f $p.Name, $p.Value)
            }
            Write-ApplyLog ""
        }

        Write-ApplyStep "Read the theme"
        Invoke-ApplyTheme -Path $ApplyTheme -Sw:$IncludeSimplWindows -Sp:$IncludeSimplPlus -Label $BackupLabel

        # Read the registry back so we can confirm what actually landed. This is
        # diagnostic only: a missing key/value must not turn a successful apply
        # into a failure (the GUI trusts our exit code).
        $splusKey = (Get-SimplPaths).SplusRegPath
        if ($IncludeSimplPlus -and (Test-Path -LiteralPath $splusKey)) {
            Write-ApplyLog ""
            Write-ApplyLog "--- post-apply SIMPL+ EditorSettings ---"
            $key   = Get-Item -LiteralPath $splusKey
            $names = $key.GetValueNames()
            foreach ($name in 'Background','Text','Comment','String','ReservedWord','Preprocessor','Functions','FontName','FontSize','FontBold','FontItalic') {
                if ($names -notcontains $name) { Write-ApplyLog ("  {0,-14} (not set)" -f $name); continue }
                Write-ApplyLog ("  {0,-14} {1,-10} = {2}" -f $name, $key.GetValueKind($name), $key.GetValue($name))
            }
        }

        Write-ApplyLog ""
        Write-ApplyStep "Done. Log saved to: $logPath"
        exit 0
    } catch {
        Write-ApplyLog ""
        Write-ApplyLog "ERROR: $($_.Exception.Message)"
        Write-ApplyLog $_.ScriptStackTrace
        exit 1
    }
}

# --- GUI mode --------------------------------------------------------------
# If we were started with a visible console we own (e.g. Explorer's "Run with
# PowerShell"), hide it. Skip when other processes share the console: that's
# a terminal the user launched us from, and hiding it would be rude.
Add-Type -Namespace SimplThemes -Name ConsoleWin -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow();
[DllImport("kernel32.dll")] public static extern uint GetConsoleProcessList(uint[] list, uint count);
[DllImport("user32.dll")]   public static extern bool ShowWindow(System.IntPtr hWnd, int nCmdShow);
'@
$consoleHwnd = [SimplThemes.ConsoleWin]::GetConsoleWindow()
if ($consoleHwnd -ne [IntPtr]::Zero -and [SimplThemes.ConsoleWin]::GetConsoleProcessList((New-Object uint32[] 8), 8) -le 1) {
    [void][SimplThemes.ConsoleWin]::ShowWindow($consoleHwnd, 0)   # SW_HIDE
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$xamlPath = Join-Path $ScriptRoot 'src\UI.xaml'
$xaml = [xml](Get-Content -LiteralPath $xamlPath -Raw)
$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

# Resolve named controls
$ctl = @{}
foreach ($name in 'AdminBanner','ElevateBtn','StatusText','PathsText','LocateBtn',
                  'NudgeBanner','NudgeSaveBtn',
                  'ThemeList','ThemeMetaText',
                  'ApplyBtn','CaptureBtn','ImportBtn','ExportBtn','OpenFolderBtn','BackupBtn',
                  'SaveBtn','SaveAsBtn','RevertBtn','DeleteBtn',
                  'EditingTitle','EditingHint',
                  'SwPreview','SwTextSample','SwTextSample2',
                  'SwNoDriving','SwNoDrivingText','SwNoDestination','SwNoDestinationText',
                  'SwSwatchGrid','CustomSwatchSection','CustomSwatchGrid','AddCustomSwatchBtn',
                  'SplusPreview','SplusCode',
                  'FontBtn','FontDisplay','RoleChipsPanel') {
    $ctl[$name] = $window.FindName($name)
}

# Global unhandled-exception trap. Any throw from a WPF event handler
# (clicks, etc.) lands here so the user gets a readable error instead of a
# silent app exit.
$window.Dispatcher.add_UnhandledException({
    param($s, $e)
    try {
        $msg = $e.Exception.ToString()
        [System.Windows.MessageBox]::Show($msg, 'Unhandled exception', 'OK', 'Error') | Out-Null
    } catch {}
    $e.Handled = $true
})

# --- Editing state ---------------------------------------------------------
$script:CurrentEntry   = $null    # the ThemeList tag from disk (read-only source)
$script:CurrentTheme   = $null    # mutable working copy
$script:IsDirty        = $false
$script:Suppress       = $false   # set during list-refresh to suppress handlers
$script:GroupExpanded  = @{}      # group name -> bool (collapse state, session memory)
$script:GroupItems     = @{}      # group name -> @{ Arrow; Swatches; ThemeItems }
$script:ActiveThemeId  = $null    # id of the theme whose colors match live settings
$script:LiveEntry      = $null    # synthetic "Current SIMPL settings" entry when nothing matches

$script:ArrowCollapsed = [string][char]0x25B6   # right-pointing triangle
$script:ArrowExpanded  = [string][char]0x25BC   # down-pointing triangle

# Tokenized SIMPL+ sample. Each entry is (role, text). Roles: T=Text,
# C=Comment, S=String, K=ReservedWord, P=Preprocessor, F=Functions.
# The leading `,` on each line forces PS to preserve the nested array
# rather than flattening every (role,text) pair into one big flat list.
$SplusSample = @(
    ,('C', "/*******************************************************************`n   AVENGER - Audio matrix controller`n*******************************************************************/`n")
    ,('P', "#SYMBOL_NAME ")
    ,('S', '"AV Matrix Router"')
    ,('T', "`n")
    ,('P', "#DEFAULT_VOLATILE`n")
    ,('P', "#ENABLE_STACK_CHECKING`n")
    ,('T', "`n")
    ,('K', "DIGITAL_INPUT")
    ,('T', " _SKIP_, Mute_FB;`n")
    ,('K', "ANALOG_OUTPUT")
    ,('T', " Volume_FB;`n")
    ,('K', "STRING_PARAMETER")
    ,('T', " Device_Name[32];`n`n")
    ,('K', "INTEGER")
    ,('T', " current_input;`n`n")
    ,('K', "FUNCTION")
    ,('T', " ")
    ,('F', "RouteInput")
    ,('T', "(")
    ,('K', "INTEGER")
    ,('T', " src, ")
    ,('K', "INTEGER")
    ,('T', " dst)`n{`n    ")
    ,('C', "// route src to dst`n")
    ,('T', "    current_input = src;`n    ")
    ,('F', "PRINT")
    ,('T', "(")
    ,('S', '"Routing %d -> %d\n"')
    ,('T', ", src, dst);`n}`n`n")
    ,('K', "PUSH")
    ,('T', " Mute_FB`n{`n    ")
    ,('F', "RouteInput")
    ,('T', "(1, 2);`n}`n")
)

function New-Brush {
    param([string]$Hex)
    $rgb = ConvertFrom-HexColor $Hex
    $c = [System.Windows.Media.Color]::FromRgb($rgb.R, $rgb.G, $rgb.B)
    [System.Windows.Media.SolidColorBrush]::new($c)
}

function Get-ContrastColor {
    param([string]$Hex)
    $rgb = ConvertFrom-HexColor $Hex
    $lum = (0.299*$rgb.R + 0.587*$rgb.G + 0.114*$rgb.B) / 255
    if ($lum -gt 0.55) { '#000000' } else { '#FFFFFF' }
}

function Get-HexFromTheme {
    param($Section, [string]$Key)
    if (-not $Section) { return $null }
    $v = $Section.$Key
    if (-not $v) { return $null }
    return $v
}

function Set-Prop {
    param($Obj, [string]$Name, $Value)
    if ($Obj.PSObject.Properties[$Name]) {
        $Obj.$Name = $Value
    } else {
        $Obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
    }
}

function Clone-Theme {
    param($Theme)
    return ($Theme | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
}

# Ensure a theme matches schema v2 with every section/key filled in so the
# editor can mutate anything. Older themes are migrated through
# Convert-LegacyTheme first.
function Ensure-EditableTheme {
    param($Theme)
    if (-not $Theme.schema -or [int]$Theme.schema -lt 2 -or -not $Theme.palette) {
        $Theme = Convert-LegacyTheme $Theme
    }

    # Palette: at least 16 entries (core), optionally up to 8 more customs
    # for a max of 24. Anything past 24 is truncated.
    $p = @()
    if ($Theme.palette) { $p = @($Theme.palette) }
    while ($p.Count -lt 16) { $p += '#000000' }
    if ($p.Count -gt 24)    { $p = $p[0..23] }
    Set-Prop $Theme 'palette' $p
    $maxIdx = $p.Count - 1

    # SIMPL Windows section. Role indices can point at any palette entry
    # (core OR custom). The 16 SW CustomColor slots come from palette[0..15],
    # but BackgroundColor / TextColor etc. are written as direct hex values
    # so they're allowed to reference indices 16-23 too.
    if (-not $Theme.PSObject.Properties['simplWindows']) {
        Set-Prop $Theme 'simplWindows' ([pscustomobject]@{
            BackgroundIdx = 0; TextIdx = 1; NoDrivingIdx = 0; NoDestinationIdx = 0
        })
    }
    foreach ($k in 'BackgroundIdx','TextIdx','NoDrivingIdx','NoDestinationIdx') {
        if (-not $Theme.simplWindows.PSObject.Properties[$k]) {
            Set-Prop $Theme.simplWindows $k 0
        } else {
            $v = [int]$Theme.simplWindows.$k
            if ($v -lt 0 -or $v -gt $maxIdx) { Set-Prop $Theme.simplWindows $k 0 }
        }
    }

    # SIMPL+ section.
    if (-not $Theme.PSObject.Properties['simplPlus']) {
        Set-Prop $Theme 'simplPlus' ([pscustomobject]@{})
    }
    foreach ($k in 'BackgroundIdx','TextIdx','CommentIdx','StringIdx','ReservedWordIdx','PreprocessorIdx','FunctionsIdx') {
        if (-not $Theme.simplPlus.PSObject.Properties[$k]) {
            Set-Prop $Theme.simplPlus $k 0
        } else {
            $v = [int]$Theme.simplPlus.$k
            if ($v -lt 0 -or $v -gt $maxIdx) { Set-Prop $Theme.simplPlus $k 0 }
        }
    }
    if (-not $Theme.simplPlus.PSObject.Properties['font']) {
        Set-Prop $Theme.simplPlus 'font' ([pscustomobject]@{ name=''; size=0; bold=$false; italic=$false })
    }
    foreach ($k in 'name','size','bold','italic') {
        if (-not $Theme.simplPlus.font.PSObject.Properties[$k]) {
            $default = if ($k -eq 'name') { '' } elseif ($k -eq 'size') { 0 } else { $false }
            Set-Prop $Theme.simplPlus.font $k $default
        }
    }
    Set-Prop $Theme 'schema' 2
    return $Theme
}

function Pick-Color {
    param([string]$CurrentHex)
    $dlg = New-Object System.Windows.Forms.ColorDialog
    $dlg.FullOpen = $true
    $dlg.AnyColor = $true
    if ($CurrentHex) {
        try {
            $rgb = ConvertFrom-HexColor $CurrentHex
            $dlg.Color = [System.Drawing.Color]::FromArgb($rgb.R, $rgb.G, $rgb.B)
        } catch {}
    }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        return (ConvertTo-HexColor -R $dlg.Color.R -G $dlg.Color.G -B $dlg.Color.B)
    }
    return $null
}

function Pick-Font {
    param([string]$Name, [int]$Size, [bool]$Bold, [bool]$Italic)
    $dlg = New-Object System.Windows.Forms.FontDialog
    $dlg.ShowEffects = $false
    $dlg.FontMustExist = $true
    # SIMPL+'s own Editor Preferences only offers monospaced fonts, so list
    # just those (also far fewer to load than every installed font).
    $dlg.FixedPitchOnly = $true
    $dlg.AllowVerticalFonts = $false
    $style = [System.Drawing.FontStyle]::Regular
    if ($Bold)   { $style = $style -bor [System.Drawing.FontStyle]::Bold }
    if ($Italic) { $style = $style -bor [System.Drawing.FontStyle]::Italic }
    try {
        $faceName = if ($Name) { $Name } else { 'Consolas' }
        $sizeVal  = if ($Size -gt 0) { [single]$Size } else { [single]10 }
        $dlg.Font = New-Object System.Drawing.Font ($faceName, $sizeVal, $style)
    } catch {}
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        return [pscustomobject]@{
            name   = $dlg.Font.Name
            size   = [int][Math]::Round($dlg.Font.Size)
            bold   = [bool]$dlg.Font.Bold
            italic = [bool]$dlg.Font.Italic
        }
    }
    return $null
}

function Set-Dirty {
    param([bool]$Value = $true)
    $script:IsDirty = $Value
    Refresh-EditingUI
}

function Refresh-EditingUI {
    if (-not $script:CurrentEntry) {
        $ctl.EditingTitle.Text = '(no selection)'
        $ctl.EditingHint.Text  = ''
        $ctl.SaveBtn.IsEnabled = $false
        $ctl.SaveAsBtn.IsEnabled = $false
        $ctl.RevertBtn.IsEnabled = $false
        $ctl.DeleteBtn.IsEnabled = $false
        return
    }
    if ($script:CurrentEntry.Id -eq '__current__') {
        $ctl.EditingTitle.Text   = 'Current SIMPL settings'
        $ctl.EditingHint.Text    = 'Live settings, not saved as a theme. Use "Save As..." (or the banner button) to keep them.'
        $ctl.SaveBtn.IsEnabled   = $false
        $ctl.SaveAsBtn.IsEnabled = $true
        $ctl.RevertBtn.IsEnabled = $false
        $ctl.DeleteBtn.IsEnabled = $false
        return
    }
    $isBuiltin = [bool]$script:CurrentEntry.Builtin
    $marker = if ($script:IsDirty) { ' *' } elseif ($isBuiltin) { '  (read-only)' } else { '' }
    $title = $script:CurrentTheme.name
    if (-not $title) { $title = $script:CurrentEntry.Name }
    $ctl.EditingTitle.Text = "$title$marker"
    $ctl.EditingHint.Text  = if ($isBuiltin) {
        "Built-in theme - locked. Editing any color will prompt to duplicate as a new user theme."
    } else {
        "Click any color in the previews below to edit it."
    }
    # Save / Revert / Delete don't apply to built-ins. Save As is always
    # available (it's also the duplicate path for built-ins).
    $ctl.SaveBtn.IsEnabled   = (-not $isBuiltin) -and $script:IsDirty
    $ctl.SaveAsBtn.IsEnabled = $true
    $ctl.RevertBtn.IsEnabled = (-not $isBuiltin) -and $script:IsDirty
    $ctl.DeleteBtn.IsEnabled = (-not $isBuiltin)
}

# Ensures the current theme is writable. If it's a built-in, prompts to
# duplicate. Returns $true if the caller can proceed with an edit on
# $script:CurrentTheme, $false if the user cancelled.
function Ensure-WritableTheme {
    if (-not $script:CurrentEntry) { return $false }
    if (-not $script:CurrentEntry.Builtin) { return $true }
    $r = [System.Windows.MessageBox]::Show(
        "'$($script:CurrentTheme.name)' is a built-in theme and can't be edited directly.`n`nDuplicate it as a new user theme so you can edit it?",
        "Built-in theme", 'YesNo', 'Question')
    if ($r -ne [System.Windows.MessageBoxResult]::Yes) { return $false }
    return (Invoke-SaveAs)
}

# Builds a tooltip line describing every role using a given palette index.
function Get-SwatchUsedBy {
    param([int]$Idx)
    if (-not $script:CurrentTheme) { return '' }
    $labels = @{
        'BackgroundIdx'='Window BG';     'TextIdx'='Window Text'
        'NoDrivingIdx'='No-Driving';     'NoDestinationIdx'='No-Destination'
    }
    $splusLabels = @{
        'BackgroundIdx'='S+ BG';             'TextIdx'='S+ Text'
        'CommentIdx'='S+ Comments';          'StringIdx'='S+ Strings'
        'ReservedWordIdx'='S+ Keywords';     'PreprocessorIdx'='S+ Symbol Help'
        'FunctionsIdx'='S+ Functions/Events'
    }
    $hits = @()
    foreach ($k in $labels.Keys) {
        if ([int]$script:CurrentTheme.simplWindows.$k -eq $Idx) { $hits += $labels[$k] }
    }
    foreach ($k in $splusLabels.Keys) {
        if ([int]$script:CurrentTheme.simplPlus.$k -eq $Idx) { $hits += $splusLabels[$k] }
    }
    if ($hits.Count -eq 0) { return '(unused)' }
    return ($hits -join ', ')
}

# Modal swatch picker. Returns the chosen index, or $null if cancelled.
function Show-SwatchPicker {
    param([string]$Title, [string[]]$Palette, [int]$CurrentIdx = -1, [string]$Subtitle = '')

    $count   = $Palette.Count
    $hasCustom = $count -gt 16
    $coreRows = 2
    $customExtra = if ($hasCustom) { 100 } else { 0 }
    $dlgHeight = 130 + ($coreRows * 70) + $customExtra

    $dlg = New-Object System.Windows.Window
    $dlg.Title  = $Title
    $dlg.Width  = 540
    $dlg.Height = $dlgHeight
    $dlg.WindowStartupLocation = 'CenterOwner'
    $dlg.Owner       = $window
    $dlg.WindowStyle = 'ToolWindow'
    $dlg.ResizeMode  = 'NoResize'
    $dlg.Background  = (New-Brush '#1F1F23')

    $root = New-Object Windows.Controls.DockPanel
    $root.Margin = '14'
    $root.LastChildFill = $true
    $dlg.Content = $root

    if ($Subtitle) {
        $hint = New-Object Windows.Controls.TextBlock
        $hint.Text = $Subtitle
        $hint.Foreground = New-Brush '#9CA3AF'
        $hint.Margin = '0,0,0,10'
        [Windows.Controls.DockPanel]::SetDock($hint,'Top')
        [void]$root.Children.Add($hint)
    }

    $buttons = New-Object Windows.Controls.StackPanel
    $buttons.Orientation = 'Horizontal'
    $buttons.HorizontalAlignment = 'Right'
    $buttons.Margin = '0,12,0,0'
    [Windows.Controls.DockPanel]::SetDock($buttons,'Bottom')
    $cancelBtn = New-Object Windows.Controls.Button
    $cancelBtn.Content  = 'Cancel'
    $cancelBtn.Padding  = '14,5'
    $cancelBtn.MinWidth = 80
    $cancelBtn.Add_Click({ $dlg.DialogResult = $false })
    [void]$buttons.Children.Add($cancelBtn)
    [void]$root.Children.Add($buttons)

    $script:SwatchPickerResult = $null
    $makeSw = {
        param([int]$Index, [string]$Hex)
        $sw = New-Object Windows.Controls.Border
        $sw.Background    = New-Brush $Hex
        $sw.Margin        = '3'
        $sw.CornerRadius  = '4'
        $sw.MinHeight     = 56
        $sw.Cursor        = 'Hand'
        $sw.Tag           = $Index
        $sw.ToolTip       = "Swatch $Index  $Hex"
        if ($Index -eq $CurrentIdx) {
            $sw.BorderBrush = New-Brush '#FFFFFF'
            $sw.BorderThickness = '3'
        } else {
            $sw.BorderBrush = New-Brush '#3F3F46'
            $sw.BorderThickness = '1'
        }
        $lbl = New-Object Windows.Controls.TextBlock
        $lbl.Text = "$Index`n$Hex"
        $lbl.FontSize = 10
        $lbl.FontWeight = 'SemiBold'
        $lbl.HorizontalAlignment = 'Center'
        $lbl.VerticalAlignment   = 'Center'
        $lbl.TextAlignment       = 'Center'
        $lbl.Foreground          = New-Brush (Get-ContrastColor $Hex)
        $sw.Child = $lbl
        $sw.Add_MouseLeftButtonDown({
            $args[1].Handled = $true
            $script:SwatchPickerResult = [int]$args[0].Tag
            $dlg.DialogResult = $true
        })
        return $sw
    }

    $coreGrid = New-Object Windows.Controls.Primitives.UniformGrid
    $coreGrid.Rows = $coreRows
    $coreGrid.Columns = 8
    for ($i = 0; $i -lt [Math]::Min(16, $count); $i++) {
        [void]$coreGrid.Children.Add((& $makeSw $i $Palette[$i]))
    }

    if ($hasCustom) {
        $stack = New-Object Windows.Controls.StackPanel
        [void]$stack.Children.Add($coreGrid)

        $sep = New-Object Windows.Controls.TextBlock
        $sep.Text = "CUSTOM"
        $sep.FontSize = 9
        $sep.FontWeight = 'Bold'
        $sep.Foreground = New-Brush '#6B7280'
        $sep.Margin = '3,8,3,2'
        [void]$stack.Children.Add($sep)

        $customGrid = New-Object Windows.Controls.Primitives.UniformGrid
        $customGrid.Rows = 1
        $customGrid.Columns = 8
        for ($i = 16; $i -lt $count; $i++) {
            [void]$customGrid.Children.Add((& $makeSw $i $Palette[$i]))
        }
        [void]$stack.Children.Add($customGrid)

        [void]$root.Children.Add($stack)
    } else {
        [void]$root.Children.Add($coreGrid)
    }

    if ($dlg.ShowDialog() -eq $true) { return $script:SwatchPickerResult }
    return $null
}

# Click on a palette swatch -> standard color picker -> mutate palette.
function Edit-Swatch {
    param([int]$Idx)
    if (-not $script:CurrentTheme) { return }
    if (-not (Ensure-WritableTheme)) { return }
    $cur = $script:CurrentTheme.palette[$Idx]
    $new = Pick-Color -CurrentHex $cur
    if (-not $new) { return }
    $script:CurrentTheme.palette[$Idx] = $new
    Set-Dirty $true
    Update-Preview
}

# Append a new custom swatch (palette index >= 16, max total 24).
function Add-CustomSwatch {
    if (-not $script:CurrentTheme) { return }
    if (-not (Ensure-WritableTheme)) { return }
    if ($script:CurrentTheme.palette.Count -ge 24) {
        [System.Windows.MessageBox]::Show("Maximum of 8 custom swatches reached (palette is full at 24).",
            "Palette full",'OK','Information') | Out-Null
        return
    }
    $hex = Pick-Color -CurrentHex '#808080'
    if (-not $hex) { return }
    $newPalette = @($script:CurrentTheme.palette) + $hex
    $script:CurrentTheme.palette = $newPalette
    Set-Dirty $true
    Update-Preview
}

# Remove a custom swatch (index >= 16). Refuses if any role still points
# at it; the user must reassign first.
function Remove-CustomSwatch {
    param([int]$Idx)
    if (-not $script:CurrentTheme) { return }
    if ($Idx -lt 16) { return }       # core swatches can't be removed
    $usedBy = Get-SwatchUsedBy -Idx $Idx
    if ($usedBy -ne '(unused)') {
        [System.Windows.MessageBox]::Show(
            "Custom swatch $Idx is still in use by: $usedBy`n`nReassign those roles to a different swatch first, then try again.",
            "Swatch in use",'OK','Warning') | Out-Null
        return
    }
    # Remove and shift higher indices down to keep the palette contiguous.
    $newPalette = @($script:CurrentTheme.palette[0..($Idx-1)])
    if ($Idx + 1 -lt $script:CurrentTheme.palette.Count) {
        $newPalette += $script:CurrentTheme.palette[($Idx+1)..($script:CurrentTheme.palette.Count - 1)]
    }
    $script:CurrentTheme.palette = $newPalette

    # Decrement any role index > $Idx by 1 (so it still points at the same color).
    foreach ($k in 'BackgroundIdx','TextIdx','NoDrivingIdx','NoDestinationIdx') {
        $v = [int]$script:CurrentTheme.simplWindows.$k
        if ($v -gt $Idx) { $script:CurrentTheme.simplWindows.$k = $v - 1 }
    }
    foreach ($k in 'BackgroundIdx','TextIdx','CommentIdx','StringIdx','ReservedWordIdx','PreprocessorIdx','FunctionsIdx') {
        $v = [int]$script:CurrentTheme.simplPlus.$k
        if ($v -gt $Idx) { $script:CurrentTheme.simplPlus.$k = $v - 1 }
    }

    Set-Dirty $true
    Update-Preview
}

# Click on a role -> swatch picker -> mutate the role's index.
function Pick-RoleSwatch {
    param(
        [ValidateSet('sw','sp')] [string]$Section,
        [string]$RoleKey,   # e.g. 'BackgroundIdx'
        [string]$RoleLabel  # e.g. 'Background'
    )
    if (-not $script:CurrentTheme) { return }
    if (-not (Ensure-WritableTheme)) { return }
    $sectionObj = if ($Section -eq 'sw') { $script:CurrentTheme.simplWindows }
                  else                  { $script:CurrentTheme.simplPlus }
    $cur = [int]$sectionObj.$RoleKey
    $sectionName = if ($Section -eq 'sw') { 'SIMPL Windows' } else { 'SIMPL+' }
    $picked = Show-SwatchPicker -Title "Pick swatch for $sectionName / $RoleLabel" `
                                -Subtitle "Currently swatch $cur ($($script:CurrentTheme.palette[$cur])). Click a swatch to assign." `
                                -Palette $script:CurrentTheme.palette `
                                -CurrentIdx $cur
    if ($null -eq $picked) { return }
    $sectionObj.$RoleKey = $picked
    Set-Dirty $true
    Update-Preview
}

function Edit-Font {
    if (-not $script:CurrentTheme) { return }
    if (-not (Ensure-WritableTheme)) { return }
    $f = $script:CurrentTheme.simplPlus.font
    # Windows' font dialog lists every installed font before it appears, which
    # can take several seconds with hundreds installed. Say so, and draw the
    # message before the dialog blocks the window.
    $prevStatus = $ctl.StatusText.Text
    $ctl.StatusText.Text = "Loading the font list - this can take a few seconds..."
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)
    try {
        $picked = Pick-Font -Name $f.name -Size ([int]$f.size) -Bold ([bool]$f.bold) -Italic ([bool]$f.italic)
    } finally {
        $window.Cursor = $null
        $ctl.StatusText.Text = $prevStatus
    }
    if (-not $picked) { return }
    $f.name   = $picked.name
    $f.size   = $picked.size
    $f.bold   = $picked.bold
    $f.italic = $picked.italic
    Set-Dirty $true
    Update-Preview
}

function Update-Preview {
    if (-not $script:CurrentTheme) { return }
    $Theme    = $script:CurrentTheme
    $resolved = Resolve-ThemeColors $Theme
    $palette  = $Theme.palette

    # ---- Palette grid -----------------------------------------------------
    $ctl.SwSwatchGrid.Children.Clear()
    $ctl.CustomSwatchGrid.Children.Clear()

    $makeSwatch = {
        param([int]$Index, [bool]$IsCustom)
        $hex    = $palette[$Index]
        $usedBy = Get-SwatchUsedBy -Idx $Index

        $b = New-Object Windows.Controls.Border
        $b.Background   = New-Brush $hex
        $b.Margin       = '3'
        $b.CornerRadius = '3'
        $b.MinHeight    = 48
        $b.Cursor       = 'Hand'
        $b.Tag          = $Index
        $tip = if ($IsCustom) {
            "Custom swatch $Index  $hex`n$usedBy`n(right-click to remove)"
        } else {
            "Swatch $Index  $hex`n$usedBy"
        }
        $b.ToolTip = $tip

        $lbl = New-Object Windows.Controls.TextBlock
        $lbl.Text                = "$Index`n$hex"
        $lbl.FontSize            = 10
        $lbl.FontWeight          = 'SemiBold'
        $lbl.TextAlignment       = 'Center'
        $lbl.HorizontalAlignment = 'Center'
        $lbl.VerticalAlignment   = 'Center'
        $lbl.Foreground          = New-Brush (Get-ContrastColor $hex)
        $b.Child = $lbl

        $b.Add_MouseLeftButtonDown({
            $args[1].Handled = $true
            Edit-Swatch -Idx ([int]$args[0].Tag)
        })
        if ($IsCustom) {
            $b.Add_MouseRightButtonUp({
                $args[1].Handled = $true
                Remove-CustomSwatch -Idx ([int]$args[0].Tag)
            })
        }
        return $b
    }

    # Core 16 (always)
    for ($i = 0; $i -lt 16; $i++) {
        [void]$ctl.SwSwatchGrid.Children.Add((& $makeSwatch $i $false))
    }

    # Custom (16+) only shown for user themes; hidden entirely for builtins.
    $isBuiltin = $script:CurrentEntry -and [bool]$script:CurrentEntry.Builtin
    if ($isBuiltin) {
        $ctl.CustomSwatchSection.Visibility = 'Collapsed'
    } else {
        $ctl.CustomSwatchSection.Visibility = 'Visible'
        for ($i = 16; $i -lt $palette.Count; $i++) {
            [void]$ctl.CustomSwatchGrid.Children.Add((& $makeSwatch $i $true))
        }
        $ctl.AddCustomSwatchBtn.IsEnabled = ($palette.Count -lt 24)
    }

    # ---- SIMPL Windows preview --------------------------------------------
    $sw = $resolved.simplWindows
    $bgIdx = [int]$Theme.simplWindows.BackgroundIdx
    $txIdx = [int]$Theme.simplWindows.TextIdx
    $ndIdx = [int]$Theme.simplWindows.NoDrivingIdx
    $nxIdx = [int]$Theme.simplWindows.NoDestinationIdx

    # SIMPL Windows colors the SIGNAL TEXT itself (no chip / highlight) when
    # a signal has no driver or no destination. Render accordingly.
    $ctl.SwPreview.Background           = New-Brush $sw.BackgroundColor
    $ctl.SwPreview.ToolTip              = "Background = swatch $bgIdx ($($sw.BackgroundColor)). Click to pick a different swatch."
    $ctl.SwTextSample.Foreground        = New-Brush $sw.TextColor
    $ctl.SwTextSample.ToolTip           = "Text = swatch $txIdx ($($sw.TextColor)). Click to pick a different swatch."
    $ctl.SwTextSample2.Foreground       = New-Brush $sw.TextColor
    $ctl.SwTextSample2.ToolTip          = $ctl.SwTextSample.ToolTip
    $ctl.SwNoDriving.ToolTip            = "No-Driving = swatch $ndIdx ($($sw.NoDrivingColor)). Click to pick a different swatch."
    $ctl.SwNoDrivingText.Foreground     = New-Brush $sw.NoDrivingColor
    $ctl.SwNoDestination.ToolTip        = "No-Destination = swatch $nxIdx ($($sw.NoDestinationColor)). Click to pick a different swatch."
    $ctl.SwNoDestinationText.Foreground = New-Brush $sw.NoDestinationColor

    # ---- SIMPL+ preview ---------------------------------------------------
    $spColors = $resolved.simplPlus.colors
    $spFont   = $resolved.simplPlus.font
    $spBgIdx  = [int]$Theme.simplPlus.BackgroundIdx

    $ctl.SplusPreview.Background = New-Brush $spColors.Background
    $ctl.SplusPreview.ToolTip    = "SIMPL+ Background = swatch $spBgIdx ($($spColors.Background)). Click to pick a different swatch."
    $ctl.SplusCode.Foreground    = New-Brush $spColors.Text

    $faceName = if ($spFont.name) { $spFont.name } else { 'Consolas' }
    try { $ctl.SplusCode.FontFamily = [System.Windows.Media.FontFamily]::new($faceName) } catch {
        $ctl.SplusCode.FontFamily = [System.Windows.Media.FontFamily]::new('Consolas')
    }
    if ([int]$spFont.size -gt 0) {
        $ctl.SplusCode.FontSize = [int]$spFont.size + 2
    } else {
        $ctl.SplusCode.FontSize = 13
    }
    $ctl.SplusCode.FontWeight = if ($spFont.bold)   { 'Bold' }   else { 'Normal' }
    $ctl.SplusCode.FontStyle  = if ($spFont.italic) { 'Italic' } else { 'Normal' }

    $sizeLabel = if ([int]$spFont.size -gt 0) { "$([int]$spFont.size)pt" } else { '(default size)' }
    $styleBits = @()
    if ($spFont.bold)   { $styleBits += 'bold' }
    if ($spFont.italic) { $styleBits += 'italic' }
    $styleSuffix = if ($styleBits) { ' ' + ($styleBits -join ' ') } else { '' }
    $ctl.FontDisplay.Text = "Font: $faceName, $sizeLabel$styleSuffix"

    $roleToHex = @{
        'T' = $spColors.Text;         'C' = $spColors.Comment
        'S' = $spColors.String;       'K' = $spColors.ReservedWord
        'P' = $spColors.Preprocessor; 'F' = $spColors.Functions
    }
    # Map each token role to its theme key + display label so clicking a token
    # in the code picks that role's swatch (mirrors the SIMPL Windows preview,
    # where clicking text edits that text role rather than the background).
    $roleToMeta = @{
        'T' = @{ Key='TextIdx';         Label='Text'             }
        'C' = @{ Key='CommentIdx';      Label='Comments'         }
        'S' = @{ Key='StringIdx';       Label='Strings'          }
        'K' = @{ Key='ReservedWordIdx'; Label='Keywords'         }
        'P' = @{ Key='PreprocessorIdx'; Label='Symbol Help Text' }
        'F' = @{ Key='FunctionsIdx';    Label='Functions/Events' }
    }
    $ctl.SplusCode.Inlines.Clear()
    foreach ($tok in $SplusSample) {
        $r = New-Object Windows.Documents.Run $tok[1]
        $r.Foreground = New-Brush $roleToHex[$tok[0]]
        $meta = $roleToMeta[$tok[0]]
        $r.Cursor  = 'Hand'
        $r.Tag     = $meta
        $r.ToolTip = "$($meta.Label). Click to pick a different swatch."
        $r.Add_MouseLeftButtonDown({
            $args[1].Handled = $true
            $m = $args[0].Tag
            Pick-RoleSwatch -Section 'sp' -RoleKey $m.Key -RoleLabel $m.Label
        })
        [void]$ctl.SplusCode.Inlines.Add($r)
    }

    # ---- SIMPL+ role chips (clickable) ------------------------------------
    # Labels and order mirror SIMPL+'s own Editor Preferences dialog.
    # The Role/Key strings (and underlying registry value names) stay
    # unchanged for theme JSON compatibility.
    $ctl.RoleChipsPanel.Children.Clear()
    $roleOrder = @(
        @{ Role='Background';   Key='BackgroundIdx';   Label='Background'        }
        @{ Role='Comment';      Key='CommentIdx';      Label='Comments'          }
        @{ Role='Functions';    Key='FunctionsIdx';    Label='Functions/Events'  }
        @{ Role='ReservedWord'; Key='ReservedWordIdx'; Label='Keywords'          }
        @{ Role='String';       Key='StringIdx';       Label='Strings'           }
        @{ Role='Preprocessor'; Key='PreprocessorIdx'; Label='Symbol Help Text' }
        @{ Role='Text';         Key='TextIdx';         Label='Text'              }
    )
    foreach ($r in $roleOrder) {
        $hex = $spColors.($r.Role)
        $idx = [int]$Theme.simplPlus.($r.Key)

        $chip = New-Object Windows.Controls.Border
        $chip.Background    = New-Brush $hex
        $chip.CornerRadius  = '3'
        $chip.Padding       = '10,5'
        $chip.Margin        = '0,0,6,6'
        $chip.Cursor        = 'Hand'
        $chip.Tag           = $r
        $chip.ToolTip       = "$($r.Label) = swatch $idx ($hex). Click to pick a different swatch."

        $tb = New-Object Windows.Controls.TextBlock
        $tb.Text       = "$($r.Label): swatch $idx"
        $tb.FontSize   = 11
        $tb.FontWeight = 'SemiBold'
        $tb.Foreground = New-Brush (Get-ContrastColor $hex)
        $chip.Child    = $tb

        $chip.Add_MouseLeftButtonDown({
            $args[1].Handled = $true
            $r = $args[0].Tag
            Pick-RoleSwatch -Section 'sp' -RoleKey $r.Key -RoleLabel $r.Label
        })
        [void]$ctl.RoleChipsPanel.Children.Add($chip)
    }
}

function Set-GroupExpanded {
    param([string]$Group, [bool]$Expanded)
    $script:GroupExpanded[$Group] = $Expanded
    if (-not $script:GroupItems.ContainsKey($Group)) { return }
    $g = $script:GroupItems[$Group]
    $g.Arrow.Text = if ($Expanded) { $script:ArrowExpanded } else { $script:ArrowCollapsed }
    foreach ($it in $g.ThemeItems) {
        $it.Visibility = if ($Expanded) { 'Visible' } else { 'Collapsed' }
    }
}

function Toggle-Group {
    param([string]$Group)
    $cur = $false
    if ($script:GroupExpanded.ContainsKey($Group)) { $cur = $script:GroupExpanded[$Group] }
    Set-GroupExpanded -Group $Group -Expanded (-not $cur)
}

function New-GroupSwatch {
    param([string]$Hex)
    $b = New-Object Windows.Controls.Border
    $b.Width           = 10
    $b.Height          = 10
    $b.Margin          = '1,0,0,0'
    $b.BorderBrush     = New-Brush '#2D2D33'
    $b.BorderThickness = '1'
    try { $b.Background = New-Brush $Hex } catch {}
    return $b
}

# -KeepEditor rebuilds the list without reloading the editor: the row with
# -SelectId is re-selected quietly (or nothing, if it's gone), so the working
# copy and its unsaved edits stay as they are.
function Refresh-ThemeList {
    param([string]$SelectId, [switch]$KeepEditor)
    if (-not $SelectId -and $ctl.ThemeList.SelectedItem -and $ctl.ThemeList.SelectedItem.Tag) {
        $SelectId = $ctl.ThemeList.SelectedItem.Tag.Id
    }
    $script:Suppress = $true
    $ctl.ThemeList.Items.Clear()
    $script:GroupItems = @{}
    $newSel = $null
    $selectedGroup = $null
    $lastGroup = $null
    $currentGroup = $null

    # The synthetic "Current SIMPL settings" entry (set when live settings
    # match no saved theme) is prepended so it leads the list in its own group.
    $entries = @()
    if ($script:LiveEntry) { $entries += $script:LiveEntry }
    $entries += Get-ThemeList -ProjectRoot $ScriptRoot

    $entries | ForEach-Object {
        if ($_.Group -ne $lastGroup) {
            # Group header - click anywhere on it toggles expand/collapse
            $headerContent = New-Object Windows.Controls.StackPanel
            $headerContent.Orientation = 'Horizontal'

            $arrow = New-Object Windows.Controls.TextBlock
            $arrow.Text              = $script:ArrowCollapsed
            $arrow.FontSize          = 9
            $arrow.Foreground        = New-Brush '#6B7280'
            $arrow.Width             = 12
            $arrow.VerticalAlignment = 'Center'

            $label = New-Object Windows.Controls.TextBlock
            $label.Text              = $_.Group.ToUpper()
            $label.FontSize          = 10
            $label.FontWeight        = 'Bold'
            $label.Foreground        = New-Brush '#9CA3AF'
            $label.VerticalAlignment = 'Center'
            $label.Margin            = '2,0,8,0'

            $swatches = New-Object Windows.Controls.StackPanel
            $swatches.Orientation       = 'Horizontal'
            $swatches.VerticalAlignment = 'Center'

            [void]$headerContent.Children.Add($arrow)
            [void]$headerContent.Children.Add($label)
            [void]$headerContent.Children.Add($swatches)

            $header = New-Object Windows.Controls.ListBoxItem
            $header.Content         = $headerContent
            $header.Focusable       = $false
            $header.Padding         = '8,8,8,4'
            $header.BorderThickness = '0'
            $header.Cursor          = 'Hand'
            $header.DataContext     = $_.Group
            $header.Background      = [System.Windows.Media.Brushes]::Transparent
            $header.Tag             = $null
            # Use the tunneling Preview event so the click is intercepted
            # before the ListBox's own selection logic runs.
            $header.Add_PreviewMouseLeftButtonDown({
                $args[1].Handled = $true
                Toggle-Group $args[0].DataContext
            })

            [void]$ctl.ThemeList.Items.Add($header)
            $script:GroupItems[$_.Group] = @{
                Arrow      = $arrow
                Swatches   = $swatches
                ThemeItems = @()
            }
            $lastGroup = $_.Group
            $currentGroup = $_.Group
        }

        $item = New-Object Windows.Controls.ListBoxItem
        $sp = New-Object Windows.Controls.StackPanel
        $sp.Orientation = 'Vertical'
        $t1 = New-Object Windows.Controls.TextBlock
        $t1.Text       = $_.Name
        $t1.FontWeight = 'SemiBold'
        $t2 = New-Object Windows.Controls.TextBlock
        $t2.Text       = if ($_.Builtin) { "Built-in" } elseif ($_.Author) { "by $($_.Author)" } else { "Custom" }
        $t2.FontSize   = 10
        $t2.Foreground = '#9CA3AF'
        [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2)
        if ($script:ActiveThemeId -and $_.Id -eq $script:ActiveThemeId) {
            $act = New-Object Windows.Controls.TextBlock
            $act.Text       = [string][char]0x25CF + ' Active'   # filled dot
            $act.FontSize   = 10
            $act.FontWeight = 'Bold'
            $act.Foreground = '#34D399'
            $act.Margin     = '0,1,0,0'
            [void]$sp.Children.Add($act)
        }
        $item.Content = $sp
        $item.Tag     = $_
        $item.Padding = '24,6,10,6'
        [void]$ctl.ThemeList.Items.Add($item)
        $script:GroupItems[$currentGroup].ThemeItems += $item
        if ($SelectId -and $_.Id -eq $SelectId) {
            $newSel = $item
            $selectedGroup = $currentGroup
        }
    }

    # Populate header swatch previews. Each theme contributes up to 4 curated
    # swatches (from theme.preview if specified, else BG/Text/String/Reserved
    # as a fallback). Themes within a group are sorted lightest-bg-first so
    # light variants appear on the left, with a thin divider between them.
    foreach ($g in $script:GroupItems.Keys) {
        $themesInGroup = @($script:GroupItems[$g].ThemeItems | ForEach-Object { $_.Tag })
        $themesInGroup = $themesInGroup | Sort-Object @{Expression={
            try {
                $th = $_.Theme
                if ($th.palette -and $th.simplWindows -and $null -ne $th.simplWindows.BackgroundIdx) {
                    $hex = $th.palette[[int]$th.simplWindows.BackgroundIdx]
                    $rgb = ConvertFrom-HexColor $hex
                    -(0.299*$rgb.R + 0.587*$rgb.G + 0.114*$rgb.B)
                } else { 0 }
            } catch { 0 }
        }}
        $panel = $script:GroupItems[$g].Swatches
        $first = $true
        foreach ($t in $themesInGroup) {
            $th = $t.Theme
            if (-not $th.palette) { continue }
            $reps = if ($th.preview) {
                @($th.preview)
            } else {
                @($th.simplWindows.BackgroundIdx, $th.simplWindows.TextIdx,
                  $th.simplPlus.StringIdx, $th.simplPlus.ReservedWordIdx)
            }
            $themeSwatches = @()
            foreach ($idx in $reps) {
                if ($null -eq $idx) { continue }
                $i = [int]$idx
                if ($i -lt 0 -or $i -ge $th.palette.Count) { continue }
                $themeSwatches += (New-GroupSwatch $th.palette[$i])
            }
            if ($themeSwatches.Count -eq 0) { continue }
            if (-not $first) {
                $div = New-Object Windows.Controls.Border
                $div.Width           = 1
                $div.Height          = 12
                $div.Margin          = '4,0,3,0'
                $div.Background      = New-Brush '#3F3F46'
                $div.VerticalAlignment = 'Center'
                [void]$panel.Children.Add($div)
            }
            foreach ($sw in $themeSwatches) { [void]$panel.Children.Add($sw) }
            $first = $false
        }
    }

    # Pick the selection target: the requested SelectId if present, otherwise
    # the first theme in the list.
    $foundById = [bool]$newSel
    if (-not $newSel) {
        foreach ($it in $ctl.ThemeList.Items) {
            if ($it.Tag) { $newSel = $it; $selectedGroup = $it.Tag.Group; break }
        }
    }

    # Default state: collapsed. But auto-expand the group containing the
    # selected theme so the user sees what's active.
    if ($selectedGroup) { $script:GroupExpanded[$selectedGroup] = $true }
    foreach ($g in $script:GroupItems.Keys) {
        $expanded = $false
        if ($script:GroupExpanded.ContainsKey($g)) { $expanded = $script:GroupExpanded[$g] }
        Set-GroupExpanded -Group $g -Expanded $expanded
    }

    if ($KeepEditor) {
        if ($foundById) {
            $ctl.ThemeList.SelectedItem = $newSel
            $script:CurrentEntry = $newSel.Tag
        }
        $script:Suppress = $false
        return
    }
    $script:Suppress = $false
    if ($newSel) { $ctl.ThemeList.SelectedItem = $newSel }
}

function Get-SelectedThemeEntry {
    $item = $ctl.ThemeList.SelectedItem
    if (-not $item) { return $null }
    return $item.Tag
}

function Confirm-DiscardChanges {
    if (-not $script:IsDirty) { return $true }
    $r = [System.Windows.MessageBox]::Show(
        "You have unsaved changes to '$($script:CurrentTheme.name)'. Discard them?",
        "Unsaved changes", 'YesNo', 'Warning')
    return ($r -eq [System.Windows.MessageBoxResult]::Yes)
}

function Load-SelectedTheme {
    $entry = Get-SelectedThemeEntry
    if (-not $entry) {
        $script:CurrentEntry = $null
        $script:CurrentTheme = $null
        $script:IsDirty = $false
        Refresh-EditingUI
        return
    }
    $script:CurrentEntry = $entry
    $script:CurrentTheme = Ensure-EditableTheme (Clone-Theme $entry.Theme)
    $script:IsDirty = $false
    $ctl.ThemeMetaText.Text = if ($entry.Description) { $entry.Description } else { '' }
    Update-Preview
    Refresh-EditingUI
}

# --- Wire up handlers ------------------------------------------------------
$ctl.ThemeList.Add_SelectionChanged({
    if ($script:Suppress) { return }
    $item = $ctl.ThemeList.SelectedItem
    # Headers have no Tag - restore previous selection so the GUI never shows
    # nothing as selected.
    if (-not $item -or -not $item.Tag) {
        if ($script:CurrentEntry) {
            $script:Suppress = $true
            foreach ($it in $ctl.ThemeList.Items) {
                if ($it.Tag -and $it.Tag.Id -eq $script:CurrentEntry.Id) {
                    $ctl.ThemeList.SelectedItem = $it; break
                }
            }
            $script:Suppress = $false
        }
        return
    }
    if (-not (Confirm-DiscardChanges)) {
        # Revert selection back to the current entry
        $script:Suppress = $true
        foreach ($it in $ctl.ThemeList.Items) {
            if ($it.Tag -and $it.Tag.Id -eq $script:CurrentEntry.Id) {
                $ctl.ThemeList.SelectedItem = $it; break
            }
        }
        $script:Suppress = $false
        return
    }
    Load-SelectedTheme
})

# --- Save / SaveAs / Revert / Delete ---------------------------------------
function Save-CurrentTheme {
    param([string]$ForcePath)  # if set, write here regardless
    $path = $ForcePath
    if (-not $path) {
        if ($script:CurrentEntry.Builtin) {
            # Forking: invoke Save As flow
            return (Invoke-SaveAs)
        }
        $path = $script:CurrentEntry.Path
    }
    # Drop the `builtin` flag on saved user copies
    Set-Prop $script:CurrentTheme 'builtin' $false
    Save-Theme -Theme $script:CurrentTheme -Path $path
    $script:IsDirty = $false
    $newId = $script:CurrentTheme.id
    Refresh-ThemeList -SelectId $newId
    $ctl.StatusText.Text = "Saved to $(Split-Path -Leaf $path)"
    return $true
}

function Invoke-SaveAs {
    $defaultName = "$($script:CurrentTheme.name) (copy)"
    $name = Read-InputBox -Prompt "Save theme as:" -Default $defaultName
    if (-not $name) { return $false }
    $id = ($name.ToLower() -replace '[^a-z0-9]+','-').Trim('-')
    if (-not $id) { $id = 'custom-' + (Get-Date -Format 'yyyyMMddHHmmss') }
    $userDir = Get-UserThemesDir $ScriptRoot
    if (-not (Test-Path $userDir)) { New-Item -ItemType Directory -Path $userDir -Force | Out-Null }
    $path = Join-Path $userDir "$id.json"
    if (Test-Path $path) {
        $r = [System.Windows.MessageBox]::Show(
            "A theme named '$id.json' already exists. Overwrite?",
            "Confirm overwrite",'YesNo','Warning')
        if ($r -ne [System.Windows.MessageBoxResult]::Yes) { return $false }
    }
    $script:CurrentTheme.id   = $id
    $script:CurrentTheme.name = $name
    Set-Prop $script:CurrentTheme 'author' $env:USERNAME
    return (Save-CurrentTheme -ForcePath $path)
}

$ctl.SaveBtn.Add_Click({ [void](Save-CurrentTheme) })
$ctl.SaveAsBtn.Add_Click({ [void](Invoke-SaveAs) })

$ctl.RevertBtn.Add_Click({
    if (-not $script:CurrentEntry) { return }
    if (-not $script:IsDirty) { return }
    $r = [System.Windows.MessageBox]::Show(
        "Discard all unsaved edits and reload '$($script:CurrentEntry.Name)' from disk?",
        "Revert",'YesNo','Question')
    if ($r -ne [System.Windows.MessageBoxResult]::Yes) { return }
    Load-SelectedTheme
})

$ctl.DeleteBtn.Add_Click({
    if (-not $script:CurrentEntry) { return }
    if ($script:CurrentEntry.Builtin) { return }
    $r = [System.Windows.MessageBox]::Show(
        "Delete the theme file '$($script:CurrentEntry.Path)'? This cannot be undone.",
        "Delete theme",'YesNo','Warning')
    if ($r -ne [System.Windows.MessageBoxResult]::Yes) { return }
    Remove-Item -LiteralPath $script:CurrentEntry.Path -Force
    $script:IsDirty = $false
    Refresh-ThemeList
    Load-SelectedTheme
    $ctl.StatusText.Text = "Deleted."
})

$ctl.FontBtn.Add_Click({ Edit-Font })
$ctl.AddCustomSwatchBtn.Add_Click({ Add-CustomSwatch })

# --- Click-to-pick on preview elements -------------------------------------
$ctl.SwPreview.Add_MouseLeftButtonDown({
    if (-not $script:CurrentTheme) { return }
    if ($args[1].Handled) { return }
    Pick-RoleSwatch -Section 'sw' -RoleKey 'BackgroundIdx' -RoleLabel 'Background'
})
$ctl.SwTextSample.Add_MouseLeftButtonDown({
    $args[1].Handled = $true
    Pick-RoleSwatch -Section 'sw' -RoleKey 'TextIdx' -RoleLabel 'Text'
})
$ctl.SwTextSample2.Add_MouseLeftButtonDown({
    $args[1].Handled = $true
    Pick-RoleSwatch -Section 'sw' -RoleKey 'TextIdx' -RoleLabel 'Text'
})
$ctl.SwNoDriving.Add_MouseLeftButtonDown({
    $args[1].Handled = $true
    Pick-RoleSwatch -Section 'sw' -RoleKey 'NoDrivingIdx' -RoleLabel 'No-Driving'
})
$ctl.SwNoDestination.Add_MouseLeftButtonDown({
    $args[1].Handled = $true
    Pick-RoleSwatch -Section 'sw' -RoleKey 'NoDestinationIdx' -RoleLabel 'No-Destination'
})
$ctl.SplusPreview.Add_MouseLeftButtonDown({
    if ($args[1].Handled) { return }
    Pick-RoleSwatch -Section 'sp' -RoleKey 'BackgroundIdx' -RoleLabel 'Background'
})

# --- Apply / Capture / Import / Export / Folder / Backup -------------------
# Starts powershell.exe elevated with a hidden window and returns the process.
# Uses Process.Start rather than Start-Process because in PowerShell 5.1
# Start-Process drops the Win32 error, which Test-UacCancelled needs.
function Start-ElevatedPowerShell {
    param([string[]]$Arguments)   # each already quoted where needed
    $psi = New-Object System.Diagnostics.ProcessStartInfo 'powershell.exe'
    $psi.Arguments       = $Arguments -join ' '
    $psi.Verb            = 'runas'
    $psi.UseShellExecute = $true
    $psi.WindowStyle     = [System.Diagnostics.ProcessWindowStyle]::Hidden
    return [System.Diagnostics.Process]::Start($psi)
}

# True when an error record means the user answered No at the UAC prompt
# (Win32 ERROR_CANCELLED, 1223): a choice, not a failure.
function Test-UacCancelled {
    param($ErrorRecord)
    for ($x = $ErrorRecord.Exception; $x; $x = $x.InnerException) {
        if ($x -is [System.ComponentModel.Win32Exception] -and $x.NativeErrorCode -eq 1223) { return $true }
    }
    return $false
}

# Returns $true once neither editor is running. While one is, asks the user to
# close it: OK checks again, Cancel gives up.
function Confirm-EditorsClosed {
    while ($true) {
        $running = Get-RunningSimplEditors
        if (-not $running.Count) { return $true }
        $list = $running -join ' and '
        $r = [System.Windows.MessageBox]::Show(
            "Close $list before applying.`n`n$list saves its own settings when it exits, which would undo the theme.`n`nClose it, then click OK to apply. Save any work first.",
            "Close SIMPL first", 'OKCancel', 'Warning')
        if ($r -ne [System.Windows.MessageBoxResult]::OK) { return $false }
    }
}

$ctl.ApplyBtn.Add_Click({
    if (-not $script:CurrentTheme) { return }
    if (-not (Confirm-EditorsClosed)) {
        $ctl.StatusText.Text = "Apply cancelled - close SIMPL Windows and SIMPL+ first."
        return
    }
    # Always apply the in-memory working copy, so unsaved edits are respected.
    $tempPath = Join-Path $env:TEMP ("simpl-themes-apply-" + [Guid]::NewGuid().ToString('N') + ".json")
    Save-Theme -Theme $script:CurrentTheme -Path $tempPath
    $sw = [bool]$script:CurrentTheme.simplWindows
    $sp = [bool]$script:CurrentTheme.simplPlus
    $name = $script:CurrentTheme.name
    $ctl.StatusText.Text = "Applying '$name'..."

    # The apply always runs as a separate, hidden PowerShell process in
    # headless apply mode, so every apply writes a log and reports through its
    # exit code. If we're not admin this shows the UAC prompt; if we already
    # are, it starts elevated without one.
    $logPath = Join-Path (Join-Path $ScriptRoot 'backups') ("apply-" + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + ".log")
    $entryPath = Join-Path $ScriptRoot 'simpl-themes.ps1'
    $argList = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden',
                 '-File',('"' + $entryPath + '"'),
                 '-ApplyTheme',('"' + $tempPath + '"'),
                 '-LogPath',('"' + $logPath + '"'))
    # Hand over the install folder we resolved (see -InstallDir). Trim a
    # trailing '\' so it can't escape the closing quote.
    $installDir = (Get-SimplPaths).InstallDir
    if ($installDir) { $argList += @('-InstallDir',('"' + $installDir.TrimEnd('\') + '"')) }
    if ($sw) { $argList += '-IncludeSimplWindows' }
    if ($sp) { $argList += '-IncludeSimplPlus' }

    try {
        $proc = Start-ElevatedPowerShell -Arguments $argList
    } catch {
        Remove-Item -LiteralPath $tempPath -ErrorAction SilentlyContinue
        # Answering No at the UAC prompt surfaces as Win32 error 1223
        # (ERROR_CANCELLED). That's a choice, not a failure, so no error dialog.
        if (Test-UacCancelled $_) {
            $ctl.StatusText.Text = "Apply cancelled - nothing was changed."
        } else {
            $ctl.StatusText.Text = "Apply failed: $($_.Exception.Message)"
            [System.Windows.MessageBox]::Show($_.Exception.Message,"Apply failed",'OK','Error') | Out-Null
        }
        return
    }

    # Don't block the window while the apply runs (normally ~1s, but it has
    # taken 10s+ when the system was busy): poll for it on a timer instead.
    $script:ApplyJob = [pscustomobject]@{
        Proc = $proc; LogPath = $logPath; TempPath = $tempPath; Name = $name
        Started = [DateTime]::Now
    }
    $ctl.ApplyBtn.IsEnabled = $false
    $window.Cursor = [System.Windows.Input.Cursors]::AppStarting
    $script:ApplyTimer.Start()
})

# Ticks while an apply runs; finishes it once the apply process has exited.
$script:ApplyJob   = $null
$script:ApplyTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ApplyTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:ApplyTimer.Add_Tick({
    $job = $script:ApplyJob
    if (-not $job) { $script:ApplyTimer.Stop(); return }
    if (-not $job.Proc.HasExited) {
        $secs = [int]([DateTime]::Now - $job.Started).TotalSeconds
        if ($secs -ge 3) { $ctl.StatusText.Text = "Applying '$($job.Name)'... ($($secs)s)" }
        return
    }
    $script:ApplyTimer.Stop()
    $script:ApplyJob = $null
    try {
        if ($job.Proc.ExitCode -ne 0) {
            $detail = if (Test-Path -LiteralPath $job.LogPath) {
                (Get-Content -LiteralPath $job.LogPath -Tail 15) -join "`n"
            } else { "(no log was written)" }
            throw "Apply exited with code $($job.Proc.ExitCode).`n`nLog: $($job.LogPath)`n`n$detail"
        }
        # Live settings changed, so re-check which theme is active. Keep the
        # theme being edited (and any unsaved edits) as they are.
        if ($script:CurrentEntry) { Update-LiveState -PreferSelectId $script:CurrentEntry.Id -KeepEditor }
        else                      { Update-LiveState }
        $ctl.StatusText.Text = "Applied '$($job.Name)'. Open SIMPL Windows / SIMPL+ to see it."
    } catch {
        $ctl.StatusText.Text = "Apply failed: $($_.Exception.Message)"
        [System.Windows.MessageBox]::Show($_.Exception.Message,"Apply failed",'OK','Error') | Out-Null
    } finally {
        Remove-Item -LiteralPath $job.TempPath -ErrorAction SilentlyContinue
        $window.Cursor = $null
        Refresh-PathsUI   # re-enables Apply if the SIMPL install is still found
    }
})

$ctl.CaptureBtn.Add_Click({ Invoke-CaptureCurrent })
$ctl.NudgeSaveBtn.Add_Click({ Invoke-CaptureCurrent })

$ctl.ImportBtn.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'Theme JSON (*.json)|*.json'
    $dlg.Title  = 'Import theme'
    if ($dlg.ShowDialog()) {
        $userDir = Get-UserThemesDir $ScriptRoot
        if (-not (Test-Path $userDir)) { New-Item -ItemType Directory -Path $userDir -Force | Out-Null }
        $dest = Join-Path $userDir ([IO.Path]::GetFileName($dlg.FileName))
        Copy-Item -LiteralPath $dlg.FileName -Destination $dest -Force
        Refresh-ThemeList
        $ctl.StatusText.Text = "Imported $(Split-Path -Leaf $dest)"
    }
})

$ctl.ExportBtn.Add_Click({
    if (-not $script:CurrentEntry) { return }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter   = 'Theme JSON (*.json)|*.json'
    $dlg.FileName = "$($script:CurrentTheme.id).json"
    $dlg.Title    = 'Export theme'
    if ($dlg.ShowDialog()) {
        Save-Theme -Theme $script:CurrentTheme -Path $dlg.FileName
        $ctl.StatusText.Text = "Exported to $($dlg.FileName)"
    }
})

$ctl.OpenFolderBtn.Add_Click({
    $userDir = Get-UserThemesDir $ScriptRoot
    if (-not (Test-Path $userDir)) { New-Item -ItemType Directory -Path $userDir -Force | Out-Null }
    Start-Process explorer.exe $userDir
})

$ctl.BackupBtn.Add_Click({
    $dir = Backup-CurrentSettings -BackupRoot (Join-Path $ScriptRoot 'backups')
    $ctl.StatusText.Text = "Backed up current settings to $dir"
})

function Refresh-PathsUI {
    $paths = Get-SimplPaths
    if ($paths.Source -eq 'missing') {
        $ctl.PathsText.Text       = "SIMPL install: NOT FOUND"
        $ctl.PathsText.Foreground = New-Brush '#F87171'
        $ctl.ApplyBtn.IsEnabled   = $false
        $ctl.BackupBtn.IsEnabled  = $false
    } else {
        $ctl.PathsText.Text       = "SIMPL: $($paths.InstallDir)  ($($paths.Source))"
        $ctl.PathsText.Foreground = New-Brush '#9CA3AF'
        $ctl.ApplyBtn.IsEnabled   = $true
        $ctl.BackupBtn.IsEnabled  = $true
    }
}

$ctl.LocateBtn.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Select the SIMPL install directory (the one containing smpwin.ini).'
    $dlg.ShowNewFolderButton = $false
    $current = (Get-SimplPaths).InstallDir
    if ($current -and (Test-Path $current)) { $dlg.SelectedPath = $current }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        try {
            Set-SimplInstallDirOverride -Dir $dlg.SelectedPath
            Refresh-PathsUI
            $ctl.StatusText.Text = "SIMPL install set to $($dlg.SelectedPath)"
        } catch {
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Invalid folder', 'OK', 'Error') | Out-Null
        }
    }
})

$ctl.ElevateBtn.Add_Click({
    $entryPath = Join-Path $ScriptRoot 'simpl-themes.ps1'
    try {
        # Hidden console; the GUI's own startup also hides it if a window appears.
        [void](Start-ElevatedPowerShell -Arguments @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"' + $entryPath + '"')))
    } catch {
        if (Test-UacCancelled $_) { $ctl.StatusText.Text = "Still read-only - the administrator prompt was declined."; return }
        throw
    }
    $window.Close()
})

function Read-InputBox {
    param([string]$Prompt,[string]$Default = '')
    Add-Type -AssemblyName Microsoft.VisualBasic
    return [Microsoft.VisualBasic.Interaction]::InputBox($Prompt, "SIMPL Themes", $Default)
}

# --- Active-theme detection ------------------------------------------------
# Reads the live SIMPL Windows + SIMPL+ settings and figures out whether they
# match a saved theme. If so, that theme is flagged "active"; if not, the live
# settings are surfaced as a synthetic entry with a nudge to save them.

function Test-RgbEqual {
    param($A, $B)
    return ($A -and $B -and [int]$A.R -eq [int]$B.R -and [int]$A.G -eq [int]$B.G -and [int]$A.B -eq [int]$B.B)
}

# Live role colors, normalized to @{R;G;B}. Sw / Sp are $null when that editor
# isn't installed/available (SIMPL+ lives in the registry, independent of the
# SIMPL Windows install dir, so the two are detected separately).
function Get-LiveColorSnapshot {
    $swRaw = Get-SmpwinColors
    $spAll = Get-SplusEditorSettings

    $sw = $null
    foreach ($k in 'BackgroundColor','TextColor','NoDrivingColor','NoDestinationColor') {
        if ($swRaw.Contains($k)) {
            if (-not $sw) { $sw = @{} }
            $sw[$k] = $swRaw[$k]
        }
    }
    $sp = $null
    if ($spAll.Available) {
        foreach ($k in 'Background','Text','Comment','String','ReservedWord','Preprocessor','Functions') {
            if ($spAll.Colors.Contains($k)) {
                if (-not $sp) { $sp = @{} }
                $sp[$k] = $spAll.Colors[$k]
            }
        }
    }
    return [pscustomobject]@{ Sw = $sw; Sp = $sp }
}

# A theme is "active" when every live role color it defines matches. Font is
# deliberately ignored: a theme's identity is its colors, and applying it would
# bring the font along anyway.
function Test-ThemeMatchesLive {
    param($Theme, $Live)
    $resolved = Resolve-ThemeColors $Theme
    $compared = $false

    if ($Live.Sw -and $resolved.simplWindows) {
        $map = @{
            BackgroundColor    = $resolved.simplWindows.BackgroundColor
            TextColor          = $resolved.simplWindows.TextColor
            NoDrivingColor     = $resolved.simplWindows.NoDrivingColor
            NoDestinationColor = $resolved.simplWindows.NoDestinationColor
        }
        foreach ($k in $map.Keys) {
            if (-not $Live.Sw.ContainsKey($k)) { continue }
            $compared = $true
            if (-not (Test-RgbEqual (ConvertFrom-HexColor $map[$k]) $Live.Sw[$k])) { return $false }
        }
    }
    if ($Live.Sp -and $resolved.simplPlus) {
        $c = $resolved.simplPlus.colors
        $map = @{
            Background = $c.Background; Text = $c.Text; Comment = $c.Comment; String = $c.String
            ReservedWord = $c.ReservedWord; Preprocessor = $c.Preprocessor; Functions = $c.Functions
        }
        foreach ($k in $map.Keys) {
            if (-not $Live.Sp.ContainsKey($k)) { continue }
            $compared = $true
            if (-not (Test-RgbEqual (ConvertFrom-HexColor $map[$k]) $Live.Sp[$k])) { return $false }
        }
    }
    return $compared
}

# Returns the first theme entry whose colors match live, or $null.
function Find-ActiveTheme {
    param($Live)
    if (-not $Live.Sw -and -not $Live.Sp) { return $null }
    foreach ($entry in (Get-ThemeList -ProjectRoot $ScriptRoot)) {
        $t = Ensure-EditableTheme (Clone-Theme $entry.Theme)
        if (Test-ThemeMatchesLive -Theme $t -Live $Live) { return $entry }
    }
    return $null
}

# A read-only pseudo-entry that wraps the live settings as a theme. Builtin is
# $true so the editor offers only "Save As" (Save/Revert/Delete don't apply).
function New-LiveEntry {
    $theme = New-ThemeFromCurrent -Id '__current__' -Name 'Current SIMPL settings' `
                 -Description 'Live settings, not saved as a theme.'
    return [pscustomobject]@{
        Id          = '__current__'
        Name        = 'Current SIMPL settings'
        Description = 'These are your live SIMPL settings - not saved. Use "Save current as new theme..." to keep them.'
        Author      = $null
        Builtin     = $true
        Group       = 'Current'
        Path        = $null
        Theme       = $theme
    }
}

# Recompute active/live state, rebuild the list, and select the right row.
function Update-LiveState {
    param([string]$PreferSelectId, [switch]$KeepEditor)
    $live   = Get-LiveColorSnapshot
    $active = Find-ActiveTheme -Live $live

    if ($active) {
        $script:ActiveThemeId = $active.Id
        $script:LiveEntry     = $null
        $ctl.NudgeBanner.Visibility = 'Collapsed'
        $ctl.StatusText.Text  = "Active theme: '$($active.Name)' matches your current SIMPL settings."
    } elseif ($live.Sw -or $live.Sp) {
        $script:ActiveThemeId = $null
        $script:LiveEntry     = New-LiveEntry
        $ctl.NudgeBanner.Visibility = 'Visible'
        $ctl.StatusText.Text  = "Current SIMPL settings don't match any saved theme - save them to keep them."
    } else {
        $script:ActiveThemeId = $null
        $script:LiveEntry     = $null
        $ctl.NudgeBanner.Visibility = 'Collapsed'
    }

    $sel = $PreferSelectId
    if (-not $sel) {
        if     ($script:ActiveThemeId) { $sel = $script:ActiveThemeId }
        elseif ($script:LiveEntry)     { $sel = '__current__' }
    }
    Refresh-ThemeList -SelectId $sel -KeepEditor:$KeepEditor
}

function Invoke-CaptureCurrent {
    $name = Read-InputBox -Prompt "Theme display name:" -Default "My Theme"
    if (-not $name) { return }
    $id = ($name.ToLower() -replace '[^a-z0-9]+','-').Trim('-')
    if (-not $id) { $id = 'custom-' + (Get-Date -Format 'yyyyMMddHHmmss') }
    $theme = New-ThemeFromCurrent -Id $id -Name $name -Description "Captured from current settings on $(Get-Date -Format 'yyyy-MM-dd')"
    $userDir = Get-UserThemesDir $ScriptRoot
    if (-not (Test-Path $userDir)) { New-Item -ItemType Directory -Path $userDir -Force | Out-Null }
    $path = Join-Path $userDir "$id.json"
    Save-Theme -Theme $theme -Path $path
    Update-LiveState -PreferSelectId $id
    $ctl.StatusText.Text = "Saved '$name' to $path"
}

# --- Final setup -----------------------------------------------------------
if (-not (Test-IsAdmin)) {
    $ctl.AdminBanner.Visibility = 'Visible'
}

$versionFile = Join-Path $ScriptRoot 'VERSION'
if (Test-Path $versionFile) {
    $ver = (Get-Content -LiteralPath $versionFile -Raw).Trim()
    if ($ver) { $window.Title = "SIMPL Themes v$ver" }
}

Refresh-PathsUI
Update-LiveState
$window.Add_Loaded({ Load-SelectedTheme })
$window.Add_Closing({
    # Closing mid-apply would leave the temp theme behind and hide the result.
    if ($script:ApplyJob -and -not $script:ApplyJob.Proc.HasExited) {
        [System.Windows.MessageBox]::Show("A theme is still being applied. Wait for it to finish, then close.",
            "Apply in progress",'OK','Information') | Out-Null
        $args[1].Cancel = $true
        return
    }
    if ($script:IsDirty) {
        $r = [System.Windows.MessageBox]::Show(
            "You have unsaved changes to '$($script:CurrentTheme.name)'. Close anyway?",
            "Unsaved changes",'YesNo','Warning')
        if ($r -ne [System.Windows.MessageBoxResult]::Yes) { $args[1].Cancel = $true }
    }
})

[void]$window.ShowDialog()
