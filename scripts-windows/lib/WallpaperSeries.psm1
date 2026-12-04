# WallpaperSeries.psm1
# Wallpaper "series" selection shared by install-Windows.ps1 (checklist in the terminal) and
# Install-Windows-GUI.ps1 (checkbox matrix). A series is a folder name under
#   <root>\sfw\<aspect-ratio>\<series>   or   <root>\nsfw\<aspect-ratio>\<series>
# Keep this file ASCII-only (the GUI script that imports it must stay parseable by Windows PowerShell 5.1).

function Get-WallpaperSeries {
    <#
    .SYNOPSIS
      The distinct series available for the chosen aspect ratios.
    .DESCRIPTION
      A series that exists in several ratios is listed once. NSFW-only series are included only with
      -IncludeNsfw. Returns objects with Name and Kind (sfw | nsfw = only in the NSFW folders | both),
      sorted by name. Wrap the call in @() when you need an array.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ratios,
        [switch]$IncludeNsfw
    )
    $found = @{}                                  # case-insensitive, like the file system
    foreach ($ratio in $Ratios) {
        foreach ($kind in 'sfw', 'nsfw') {
            if ($kind -eq 'nsfw' -and -not $IncludeNsfw) { continue }
            $dir = Join-Path (Join-Path $Root $kind) $ratio
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
            foreach ($d in @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue)) {
                if ($d.Name.StartsWith('.')) { continue }
                if (-not $found.ContainsKey($d.Name)) { $found[$d.Name] = @{ Sfw = $false; Nsfw = $false } }
                if ($kind -eq 'sfw') { $found[$d.Name].Sfw = $true } else { $found[$d.Name].Nsfw = $true }
            }
        }
    }
    foreach ($name in @($found.Keys | Sort-Object)) {
        $f = $found[$name]
        $k = if ($f.Sfw -and $f.Nsfw) { 'both' } elseif ($f.Nsfw) { 'nsfw' } else { 'sfw' }
        [pscustomobject]@{ Name = [string]$name; Kind = $k }
    }
}

function Resolve-SeriesTokens {
    <#
    .SYNOPSIS
      Turns what the user typed (or passed as -Series) into series names.
    .DESCRIPTION
      Tokens are exact names (case-insensitive), or with -AllowNumbers also 1-based list numbers and
      ranges such as 3-7. 'all' selects everything. Returns @{ Names = string[]; Unknown = string[] }.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Available,
        [string[]]$Tokens,
        [switch]$AllowNumbers
    )
    $picked = [System.Collections.Generic.List[string]]::new()
    $unknown = [System.Collections.Generic.List[string]]::new()
    $take = { param($n) if (-not $picked.Contains($n)) { $picked.Add($n) } }
    foreach ($tok in @($Tokens)) {
        if ([string]::IsNullOrWhiteSpace($tok)) { continue }
        $t = $tok.Trim()
        if ($t -ieq 'all') { return @{ Names = @($Available); Unknown = @() } }
        if ($AllowNumbers -and $t -match '^\d+$' -and [int]$t -ge 1 -and [int]$t -le $Available.Count) { & $take $Available[[int]$t - 1]; continue }
        if ($AllowNumbers -and $t -match '^(\d+)-(\d+)$' -and [int]$Matches[1] -ge 1 -and [int]$Matches[2] -le $Available.Count -and [int]$Matches[1] -le [int]$Matches[2]) {
            foreach ($i in [int]$Matches[1]..[int]$Matches[2]) { & $take $Available[$i - 1] }
            continue
        }
        $hit = $Available | Where-Object { $_ -ieq $t } | Select-Object -First 1
        if ($hit) { & $take $hit } else { $unknown.Add($t) }
    }
    @{ Names = $picked.ToArray(); Unknown = $unknown.ToArray() }
}

function Select-Series {
    <#
    .SYNOPSIS
      Which series to install: a numbered checklist in the terminal, like the aspect-ratio one.
    .DESCRIPTION
      Nothing is asked when there is only one series (or none), with -All, with -NonInteractive, or when
      -Requested names at least one valid series (unknown names are reported and ignored). Otherwise the
      series are listed in columns; answer with numbers, ranges (3-7), names or 'all' (the default).
      Returns the chosen names.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Available,
        [string[]]$Requested,
        [switch]$All,
        [switch]$NonInteractive
    )
    $names = @($Available | ForEach-Object { [string]$_.Name })
    if ($names.Count -le 1 -or $All -or $NonInteractive) { return $names }

    $req = @($Requested | ForEach-Object { $_ -split ',' } | Where-Object { $_ -and $_.Trim() })
    if ($req.Count -gt 0) {
        $r = Resolve-SeriesTokens -Available $names -Tokens $req
        foreach ($u in $r.Unknown) { Write-Host "  Unknown series: $u" -ForegroundColor Yellow }
        if ($r.Names.Count -gt 0) { return @($r.Names) }
        Write-Host '  None of the requested series exist here, asking instead.' -ForegroundColor Yellow
    }

    $labels = for ($i = 0; $i -lt $Available.Count; $i++) {
        '{0,3}) {1}{2}' -f ($i + 1), $Available[$i].Name, $(if ($Available[$i].Kind -eq 'nsfw') { ' [nsfw only]' } else { '' })
    }
    $width = 100
    try { if ($Host.UI.RawUI.WindowSize.Width -gt 20) { $width = $Host.UI.RawUI.WindowSize.Width } } catch { }
    $colW = (($labels | Measure-Object -Property Length -Maximum).Maximum) + 3
    $cols = [Math]::Max(1, [Math]::Floor($width / $colW))
    Write-Host ''
    Write-Host "Wallpaper series available ($($names.Count)):"
    for ($i = 0; $i -lt $labels.Count; $i += $cols) {
        $row = $labels[$i..([Math]::Min($i + $cols, $labels.Count) - 1)]
        Write-Host (($row | ForEach-Object { $_.PadRight($colW) }) -join '').TrimEnd()
    }
    while ($true) {
        $reply = Read-Host "Series to install (numbers, ranges like 3-7, or names; 'all' for everything) [all]"
        if ([string]::IsNullOrWhiteSpace($reply)) { return $names }
        $r = Resolve-SeriesTokens -Available $names -Tokens @($reply -split '[,\s]+') -AllowNumbers
        foreach ($u in $r.Unknown) { Write-Host "  Unknown series: $u" -ForegroundColor Yellow }
        if ($r.Unknown.Count -eq 0 -and $r.Names.Count -gt 0) { return @($r.Names) }
        Write-Host 'Pick at least one valid series.'
    }
}

function Get-SeriesGridColumns {
    # Number of columns of the checkbox matrix for a given width: as many as fit, never more than tiles.
    param([int]$Width, [int]$Count, [int]$MinTileWidth = 210, [int]$Gap = 10)
    if ($Count -le 0) { return 1 }
    [Math]::Max(1, [Math]::Min($Count, [Math]::Floor(($Width + $Gap) / ($MinTileWidth + $Gap))))
}

Export-ModuleMember -Function Get-WallpaperSeries, Resolve-SeriesTokens, Select-Series, Get-SeriesGridColumns
