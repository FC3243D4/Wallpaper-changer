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
      Which series (and characters) to install: a keyboard checklist in the terminal, like the aspect-ratio one.
    .DESCRIPTION
      Nothing is asked when there is only one series (or none), with -All, with -NonInteractive, or when
      -Requested names at least one valid series (unknown names are reported and ignored). Otherwise a
      keyboard menu opens (Show-SeriesMenu): arrows and space to tick, right arrow to pick characters.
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

    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Write-Host 'No terminal to ask on: installing every series.'
        return @(& $everything)
    }
    return @(Show-SeriesMenu -Available $Available -Characters $Characters)
}

function Read-MenuKey {
    # One key press as: up down left right pgup pgdn home end space enter esc all other
    $k = [Console]::ReadKey($true)
    switch ($k.Key) {
        'UpArrow' { return 'up' }
        'DownArrow' { return 'down' }
        'LeftArrow' { return 'left' }
        'RightArrow' { return 'right' }
        'PageUp' { return 'pgup' }
        'PageDown' { return 'pgdn' }
        'Home' { return 'home' }
        'End' { return 'end' }
        'Spacebar' { return 'space' }
        'Enter' { return 'enter' }
        'Escape' { return 'esc' }
    }
    switch -CaseSensitive ([string]$k.KeyChar) {
        { $_ -in 'a', 'A' } { return 'all' }
        'k' { return 'up' }
        'j' { return 'down' }
        'l' { return 'right' }
        'h' { return 'left' }
    }
    'other'
}

function Invoke-TuiChecklist {
    # A keyboard checklist: up/down move, space toggles, right opens (Open), a = all/none (All), enter confirms.
    # Mode 'sub' also returns on left / esc. Label, Toggle and Open get the item index; Status gives the header text.
    param(
        [string]$Mode, [string]$Title, [string]$Help, [int]$Count,
        [scriptblock]$Label, [scriptblock]$Toggle, [scriptblock]$Open, [scriptblock]$All, [scriptblock]$Status
    )
    if ($Count -le 0) { return }
    $esc = [char]27
    $vt = $false
    try { $vt = [bool]$Host.UI.SupportsVirtualTerminal } catch { }
    $cur = 0
    $top = 0
    while ($true) {
        $rows = [Math]::Max(8, [Console]::WindowHeight)
        $cols = [Math]::Max(30, [Console]::WindowWidth)
        $view = [Math]::Max(3, $rows - 5)
        if ($cur -lt $top) { $top = $cur }
        if ($cur -ge $top + $view) { $top = $cur - $view + 1 }
        $end = [Math]::Min($Count, $top + $view)
        $head = "$Title  $(& $Status)"
        $help = if ($Help.Length -gt $cols - 1) { $Help.Substring(0, $cols - 1) } else { $Help }
        $lines = for ($i = $top; $i -lt $end; $i++) {
            $text = [string](& $Label $i)
            if ($text.Length -gt $cols - 5) { $text = $text.Substring(0, $cols - 5) }
            if ($vt) { if ($i -eq $cur) { "$esc[7m > $text$esc[0m" } else { "   $text" } }
            else { if ($i -eq $cur) { " > $text" } else { "   $text" } }
        }
        $foot = if ($Count -gt $view) { "   $($top + 1)-$end of $Count" } else { $null }
        if ($vt) {
            $frame = "$esc[H$esc[J$esc[1m$head$esc[0m`n$esc[2m$help$esc[0m`n`n" + (@($lines) -join "`n") + $(if ($foot) { "`n$esc[2m$foot$esc[0m" } else { '' })
            [Console]::Write($frame)
        }
        else {
            Clear-Host
            Write-Host $head -ForegroundColor White
            Write-Host $help -ForegroundColor DarkGray
            Write-Host ''
            foreach ($l in @($lines)) { Write-Host $l }
            if ($foot) { Write-Host $foot -ForegroundColor DarkGray }
        }
        switch (Read-MenuKey) {
            'up' { $cur = if ($cur -gt 0) { $cur - 1 } else { $Count - 1 } }
            'down' { $cur = if ($cur -lt $Count - 1) { $cur + 1 } else { 0 } }
            'pgup' { $cur = [Math]::Max(0, $cur - $view) }
            'pgdn' { $cur = [Math]::Min($Count - 1, $cur + $view) }
            'home' { $cur = 0 }
            'end' { $cur = $Count - 1 }
            'space' { & $Toggle $cur }
            'all' { & $All }
            'right' { if ($Open) { & $Open $cur } }
            'enter' { return }
            { $_ -in 'left', 'esc' } { if ($Mode -eq 'sub') { return } }
        }
    }
}

function Show-SeriesMenu {
    <#
    .SYNOPSIS
      The interactive series menu: [*] everything selected, [-] only some characters, [ ] nothing.
    .DESCRIPTION
      Space toggles a series (all / none of its characters), right arrow opens a second menu with the characters of
      a series that has several, a selects or clears everything, enter confirms. Returns objects with Name and
      Characters ($null = every character, else only those).
    #>
    param([Parameter(Mandatory)][object[]]$Available, [hashtable]$Characters = @{})
    $names = @($Available | ForEach-Object { [string]$_.Name })
    $kinds = @{}
    foreach ($a in $Available) { $kinds[[string]$a.Name] = [string]$a.Kind }
    $chars = @{}
    $sel = @{}
    $csel = @{}
    foreach ($n in $names) {
        $sel[$n] = $true
        if (@($Characters[$n]).Count -gt 1) {
            $chars[$n] = @($Characters[$n])
            $csel[$n] = @{}
            foreach ($c in $chars[$n]) { $csel[$n][$c] = $true }
        }
    }
    $ticked = { param($n) @($chars[$n] | Where-Object { $csel[$n][$_] }).Count }
    $state = {
        param($n)
        if ($chars.ContainsKey($n)) {
            $t = & $ticked $n
            if ($t -eq 0) { 'none' } elseif ($t -eq $chars[$n].Count) { 'all' } else { 'some' }
        }
        elseif ($sel[$n]) { 'all' } else { 'none' }
    }
    $setAll = {
        param($n, [bool]$on)
        if ($chars.ContainsKey($n)) { foreach ($c in $chars[$n]) { $csel[$n][$c] = $on } } else { $sel[$n] = $on }
    }
    $mainLabel = {
        param($i)
        $n = $names[$i]
        $mark = switch (& $state $n) { 'all' { '[*]' } 'some' { '[-]' } default { '[ ]' } }
        $note = ''
        if ($chars.ContainsKey($n)) {
            $t = & $ticked $n
            $note = if ($t -eq $chars[$n].Count) { "  ($t characters)" } else { "  ($t of $($chars[$n].Count) characters)" }
        }
        if ($kinds[$n] -eq 'nsfw') { $note += '  [nsfw only]' }
        "$mark $n$note"
    }
    $mainToggle = { param($i) $n = $names[$i]; & $setAll $n ((& $state $n) -ne 'all') }
    $mainAll = {
        $anyOff = @($names | Where-Object { (& $state $_) -ne 'all' }).Count -gt 0
        foreach ($n in $names) { & $setAll $n $anyOff }
    }
    $mainStatus = { "$(@($names | Where-Object { (& $state $_) -ne 'none' }).Count) of $($names.Count) series selected" }
    $mainOpen = {
        param($i)
        $n = $names[$i]
        if (-not $chars.ContainsKey($n)) { return }
        $list = $chars[$n]
        Invoke-TuiChecklist -Mode sub -Title "Characters in $n" -Help 'up/down move   space toggle   a all/none   left or enter back' -Count $list.Count `
            -Label { param($j) "$(if ($csel[$n][$list[$j]]) { '[*]' } else { '[ ]' }) $($list[$j])" } `
            -Toggle { param($j) $csel[$n][$list[$j]] = -not $csel[$n][$list[$j]] } `
            -All { & $setAll $n ((& $state $n) -ne 'all') } `
            -Status { "$(& $ticked $n) of $($list.Count) characters selected" }
    }

    $esc = [char]27
    $vt = $false
    try { $vt = [bool]$Host.UI.SupportsVirtualTerminal } catch { }
    try {
        if ($vt) { [Console]::Write("$esc[?1049h$esc[?25l") }
        while ($true) {
            Invoke-TuiChecklist -Mode main -Title 'Wallpaper series' -Count $names.Count `
                -Help 'up/down move  space toggle  right open characters  a all/none  enter confirm' `
                -Label $mainLabel -Toggle $mainToggle -Open $mainOpen -All $mainAll -Status $mainStatus
            if (@($names | Where-Object { (& $state $_) -ne 'none' }).Count -gt 0) { break }
            [Console]::Write($(if ($vt) { "$esc[H$esc[J`n  Select at least one series (press any key)..." } else { "`nSelect at least one series (press any key)..." }))
            [void][Console]::ReadKey($true)
        }
    }
    finally {
        if ($vt) { [Console]::Write("$esc[?25h$esc[?1049l") }
    }
    foreach ($n in $names) {
        $s = & $state $n
        if ($s -eq 'none') { continue }
        [pscustomobject]@{ Name = $n; Characters = $(if ($s -eq 'some') { @($chars[$n] | Where-Object { $csel[$n][$_] }) } else { $null }) }
    }
}

function Get-SeriesGridColumns {
    # Number of columns of the checkbox matrix for a given width: as many as fit, never more than tiles.
    param([int]$Width, [int]$Count, [int]$MinTileWidth = 210, [int]$Gap = 10)
    if ($Count -le 0) { return 1 }
    [Math]::Max(1, [Math]::Min($Count, [Math]::Floor(($Width + $Gap) / ($MinTileWidth + $Gap))))
}

Export-ModuleMember -Function Get-WallpaperSeries, Get-WallpaperCharacters, Get-SeriesCharacters, Resolve-SeriesTokens, Select-Series, Show-SeriesMenu, Get-SeriesGridColumns