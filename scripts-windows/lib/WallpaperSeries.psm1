# WallpaperSeries.psm1
# Wallpaper "series" selection shared by install-Windows.ps1 (checklist in the terminal) and
# Install-Windows-GUI.ps1 (checkbox matrix). A series is a folder name under
#   <root>\sfw\<aspect-ratio>\<series>   or   <root>\nsfw\<aspect-ratio>\<series>
# Inside a series a wallpaper is  [nsfw-]<firstCharacter>[-<secondCharacter>...]-<n>.<ext> : digit-only parts
# are numbers, "nsfw-" is the NSFW identifier, everything else is a character. A series with several characters
# can be narrowed to some of them; a wallpaper is then installed only if ALL of its characters are selected.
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

function Get-WallpaperCharacters {
    # 'nsfw-rem-ram-3.png' -> rem, ram   (same rule as WallpaperGui.py: drop the nsfw- identifier and the numbers)
    param([Parameter(Mandatory)][string]$FileName)
    $n = [System.IO.Path]::GetFileNameWithoutExtension($FileName)
    if ($n.StartsWith('nsfw-', [System.StringComparison]::OrdinalIgnoreCase)) { $n = $n.Substring(5) }
    @($n -split '-' | Where-Object { $_ -and $_ -notmatch '^\d+$' })
}

function Get-SeriesCharacters {
    <#
    .SYNOPSIS
      The distinct characters of every series for the chosen aspect ratios (NSFW wallpapers only with -IncludeNsfw).
    .DESCRIPTION
      Returns a hashtable: series name -> sorted string[] of characters (series without characters are absent).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ratios,
        [switch]$IncludeNsfw
    )
    $sets = @{}
    foreach ($ratio in $Ratios) {
        foreach ($kind in 'sfw', 'nsfw') {
            if ($kind -eq 'nsfw' -and -not $IncludeNsfw) { continue }
            $dir = Join-Path (Join-Path $Root $kind) $ratio
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
            foreach ($d in @([System.IO.Directory]::EnumerateDirectories($dir))) {
                $serie = [System.IO.Path]::GetFileName($d)
                if ($serie.StartsWith('.')) { continue }
                if (-not $sets.ContainsKey($serie)) { $sets[$serie] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase) }
                foreach ($f in [System.IO.Directory]::EnumerateFiles($d)) {
                    foreach ($c in (Get-WallpaperCharacters ([System.IO.Path]::GetFileName($f)))) { [void]$sets[$serie].Add($c) }
                }
            }
        }
    }
    $out = @{}
    foreach ($serie in @($sets.Keys)) {
        if ($sets[$serie].Count -gt 0) { $out[$serie] = @($sets[$serie] | Sort-Object { $_.ToLowerInvariant() }) }
    }
    $out
}

function Resolve-SeriesTokens {
    <#
    .SYNOPSIS
      Turns what the user typed (or passed as -Series) into series names and, for some series, characters.
    .DESCRIPTION
      Tokens are exact names (case-insensitive), or with -AllowNumbers also 1-based list numbers and ranges such
      as 3-7. 'all' selects everything. 'series:charA+charB' selects only those characters of the series (with
      -AllowNumbers a character may be its number in that series' list); it needs -Characters, a hashtable
      series -> all its characters. Returns @{ Names; Unknown; Ticked } where Ticked maps a series to the
      characters that stay in, only for series narrowed to some of them.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Available,
        [string[]]$Tokens,
        [hashtable]$Characters = @{},
        [switch]$AllowNumbers
    )
    $picked = [System.Collections.Generic.List[string]]::new()
    $unknown = [System.Collections.Generic.List[string]]::new()
    $ticked = @{}
    $take = { param($n) if (-not $picked.Contains($n)) { $picked.Add($n) }; $ticked.Remove($n) }
    $findSeries = {
        param($t)
        if ($AllowNumbers -and $t -match '^\d+$' -and [int]$t -ge 1 -and [int]$t -le $Available.Count) { return $Available[[int]$t - 1] }
        $Available | Where-Object { $_ -ieq $t } | Select-Object -First 1
    }
    foreach ($tok in @($Tokens)) {
        if ([string]::IsNullOrWhiteSpace($tok)) { continue }
        $t = $tok.Trim()
        if ($t -ieq 'all') { return @{ Names = @($Available); Unknown = @(); Ticked = @{} } }
        $hit = & $findSeries $t
        if ($hit) { & $take $hit; continue }
        if ($AllowNumbers -and $t -match '^(\d+)-(\d+)$' -and [int]$Matches[1] -ge 1 -and [int]$Matches[2] -le $Available.Count -and [int]$Matches[1] -le [int]$Matches[2]) {
            foreach ($i in [int]$Matches[1]..[int]$Matches[2]) { & $take $Available[$i - 1] }
            continue
        }
        if ($t.Contains(':')) {
            $name, $spec = $t.Split(':', 2)
            $serie = & $findSeries $name
            if (-not $serie) { $unknown.Add($name); continue }
            $have = @($Characters[$serie])
            $want = [System.Collections.Generic.List[string]]::new()
            foreach ($c in @($spec -split '\+' | Where-Object { $_ })) {
                if ($AllowNumbers -and $c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $have.Count) { $c = $have[[int]$c - 1] }
                $ch = $have | Where-Object { $_ -ieq $c } | Select-Object -First 1
                if ($ch) { if (-not $want.Contains($ch)) { $want.Add($ch) } } else { $unknown.Add("$serie`:$c") }
            }
            if ($want.Count -eq 0) { continue }
            & $take $serie
            if ($want.Count -lt $have.Count) { $ticked[$serie] = $want.ToArray() }
            continue
        }
        $unknown.Add($t)
    }
    @{ Names = $picked.ToArray(); Unknown = $unknown.ToArray(); Ticked = $ticked }
}

function Select-Series {
    <#
    .SYNOPSIS
      Which series (and characters) to install: a numbered checklist in the terminal, like the aspect-ratio one.
    .DESCRIPTION
      Nothing is asked when there is only one series (or none), with -All, with -NonInteractive, or when
      -Requested names at least one valid series (unknown names are reported and ignored). Otherwise the
      series are listed in columns; answer with numbers, ranges (3-7), names or 'all' (the default), and
      'N:charA+charB' (names or numbers) to take only some characters of series N; '?N' lists them.
      Returns objects with Name and Characters ($null = every character, else only those).
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Available,
        [string[]]$Requested,
        [hashtable]$Characters = @{},
        [switch]$All,
        [switch]$NonInteractive
    )
    $names = @($Available | ForEach-Object { [string]$_.Name })
    $asObjects = {
        param($r)
        foreach ($n in $r.Names) { [pscustomobject]@{ Name = $n; Characters = $(if ($r.Ticked.ContainsKey($n)) { @($r.Ticked[$n]) } else { $null }) } }
    }
    $everything = { foreach ($n in $names) { [pscustomobject]@{ Name = $n; Characters = $null } } }
    if ($names.Count -le 1 -or $All -or $NonInteractive) { return @(& $everything) }

    $req = @($Requested | ForEach-Object { $_ -split ',' } | Where-Object { $_ -and $_.Trim() })
    if ($req.Count -gt 0) {
        $r = Resolve-SeriesTokens -Available $names -Tokens $req -Characters $Characters
        foreach ($u in $r.Unknown) { Write-Host "  Unknown series or character: $u" -ForegroundColor Yellow }
        if ($r.Names.Count -gt 0) { return @(& $asObjects $r) }
        Write-Host '  None of the requested series exist here, asking instead.' -ForegroundColor Yellow
    }

    $labels = for ($i = 0; $i -lt $Available.Count; $i++) {
        $n = @($Characters[$Available[$i].Name]).Count
        '{0,3}) {1}{2}{3}' -f ($i + 1), $Available[$i].Name, $(if ($Available[$i].Kind -eq 'nsfw') { ' [nsfw only]' } else { '' }), $(if ($n -gt 1) { " ($n characters)" } else { '' })
    }
    $width = 100
    try { if ($Host.UI.RawUI.WindowSize.Width -gt 20) { $width = $Host.UI.RawUI.WindowSize.Width } } catch { }
    $show = {
        param($items)
        $colW = (($items | Measure-Object -Property Length -Maximum).Maximum) + 3
        $cols = [Math]::Max(1, [Math]::Floor($width / $colW))
        for ($i = 0; $i -lt $items.Count; $i += $cols) {
            $row = @($items[$i..([Math]::Min($i + $cols, $items.Count) - 1)])
            Write-Host (($row | ForEach-Object { $_.PadRight($colW) }) -join '').TrimEnd()
        }
    }
    Write-Host ''
    Write-Host "Wallpaper series available ($($names.Count)):"
    & $show @($labels)
    while ($true) {
        $reply = Read-Host "Series to install (numbers, ranges like 3-7, names, 3:charA+charB for some characters, ?3 to list them; 'all' for everything) [all]"
        if ([string]::IsNullOrWhiteSpace($reply)) { return @(& $everything) }
        if ($reply.Trim() -match '^\?(\d+)$' -and [int]$Matches[1] -ge 1 -and [int]$Matches[1] -le $names.Count) {
            $serie = $names[[int]$Matches[1] - 1]
            Write-Host "Characters in ${serie}:"
            $list = @($Characters[$serie])
            & $show @(for ($i = 0; $i -lt $list.Count; $i++) { '{0,3}) {1}' -f ($i + 1), $list[$i] })
            continue
        }
        $r = Resolve-SeriesTokens -Available $names -Tokens @($reply -split '[,\s]+') -Characters $Characters -AllowNumbers
        foreach ($u in $r.Unknown) { Write-Host "  Unknown series or character: $u" -ForegroundColor Yellow }
        if ($r.Unknown.Count -eq 0 -and $r.Names.Count -gt 0) { return @(& $asObjects $r) }
        Write-Host 'Pick at least one valid series.'
    }
}

function Get-SeriesGridColumns {
    # Number of columns of the checkbox matrix for a given width: as many as fit, never more than tiles.
    param([int]$Width, [int]$Count, [int]$MinTileWidth = 210, [int]$Gap = 10)
    if ($Count -le 0) { return 1 }
    [Math]::Max(1, [Math]::Min($Count, [Math]::Floor(($Width + $Gap) / ($MinTileWidth + $Gap))))
}

Export-ModuleMember -Function Get-WallpaperSeries, Get-WallpaperCharacters, Get-SeriesCharacters, Resolve-SeriesTokens, Select-Series, Get-SeriesGridColumns