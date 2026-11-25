# Checks the scripts parse and the built-in themes are valid. CI and the release
# workflow run it under Windows PowerShell 5.1, the version the app targets:
#   powershell -NoProfile -File tests\Test-Repo.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.Generic.List[string]

# Every script parses.
foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' -File) {
    $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errs)
    foreach ($e in $errs) { $failures.Add("$($f.Name):$($e.Extent.StartLineNumber): $($e.Message)") }
}

# The window's XAML is well-formed.
try { [void][xml](Get-Content -LiteralPath (Join-Path $root 'src\UI.xaml') -Raw) }
catch { $failures.Add("UI.xaml: $($_.Exception.Message)") }

# Built-in themes: schema 2, a 16-24 colour palette, every role index in range, a font.
$roles = @{
    simplWindows = 'BackgroundIdx','TextIdx','NoDrivingIdx','NoDestinationIdx'
    simplPlus    = 'BackgroundIdx','TextIdx','CommentIdx','StringIdx','ReservedWordIdx','PreprocessorIdx','FunctionsIdx'
}
$ids = @{}
$themes = @(Get-ChildItem -LiteralPath (Join-Path $root 'themes\builtin') -Filter '*.json' -File)
foreach ($f in $themes) {
    $n = $f.Name
    try { $t = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json }
    catch { $failures.Add("${n}: invalid JSON: $($_.Exception.Message)"); continue }

    if ([int]$t.schema -ne 2) { $failures.Add("${n}: schema is '$($t.schema)', expected 2") }
    if (-not $t.id -or -not $t.name) { $failures.Add("${n}: missing id or name") }
    if ($t.id -ne $f.BaseName) { $failures.Add("${n}: id '$($t.id)' doesn't match the file name") }
    if ($ids.ContainsKey([string]$t.id)) { $failures.Add("${n}: duplicate id '$($t.id)'") }
    $ids[[string]$t.id] = $true

    $p = @($t.palette)
    if ($p.Count -lt 16 -or $p.Count -gt 24) { $failures.Add("${n}: palette has $($p.Count) colours, expected 16-24") }
    for ($i = 0; $i -lt $p.Count; $i++) {
        if ($p[$i] -notmatch '^#[0-9A-Fa-f]{6}$') { $failures.Add("${n}: palette[$i] '$($p[$i])' isn't #RRGGBB") }
    }
    foreach ($section in $roles.Keys) {
        if (-not $t.$section) { $failures.Add("${n}: missing $section"); continue }
        foreach ($k in $roles[$section]) {
            $v = $t.$section.$k
            if ($null -eq $v -or $v -isnot [int] -or $v -lt 0 -or $v -ge $p.Count) {
                $failures.Add("${n}: $section.$k is '$v', expected 0-$($p.Count - 1)")
            }
        }
    }
    $font = $t.simplPlus.font
    if (-not $font -or -not $font.name -or [int]$font.size -le 0) { $failures.Add("${n}: simplPlus.font needs a name and a size") }
}

if ($failures.Count) {
    $failures | ForEach-Object { Write-Host "FAIL $_" }
    exit 1
}
Write-Host "OK: scripts parse, UI.xaml is valid, $($themes.Count) built-in themes pass."
