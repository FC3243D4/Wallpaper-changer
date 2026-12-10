<#
.SYNOPSIS
  Graphical installer for Wallpaper-changer on Windows (a wizard in front of install-Windows.ps1).

.DESCRIPTION
  Double-click Install-Windows-GUI.cmd (or run this file). The wizard asks what to install, then runs the real
  install-Windows.ps1 in a hidden PowerShell and answers its questions for you: through its parameters and through
  the WC_ANSWER_<KEY> variables it understands (see its help). Anything it did not expect shows up as a dialog.

  PowerShell 7 is needed (the repo's modules require it). If it is missing, this script offers to install it with
  winget first, using a normal Windows permission prompt, and restarts itself in it.

.PARAMETER NoUi
  Only load the functions (used by the tests).
#>
[CmdletBinding()]
param([switch]$NoUi)

# NOTE: this file must stay ASCII-only and parseable by Windows PowerShell 5.1: the first part below runs there.

$script:Repo = $PSScriptRoot
$script:InstallerScript = Join-Path $script:Repo 'install-Windows.ps1'
$script:WindowTitle = 'WallpaperChanger installer'

# =====================================================================================================
# 1. PowerShell 7 first (this part runs in whatever PowerShell started the script, usually 5.1)
# =====================================================================================================
function Find-Pwsh {
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($c in @((Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'), (Join-Path $env:LOCALAPPDATA 'Microsoft\powershell\pwsh.exe'))) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Invoke-Pwsh7Bootstrap {
    Add-Type -AssemblyName System.Windows.Forms
    $box = [System.Windows.Forms.MessageBox]
    $pwsh = Find-Pwsh
    if (-not $pwsh) {
        $winget = Get-Command winget -ErrorAction SilentlyContinue
        if (-not $winget) {
            [void]$box::Show('The installer needs PowerShell 7, and winget (which could install it) is not available on this PC. Install PowerShell 7 from https://aka.ms/powershell and start this again.', $script:WindowTitle, 'OK', 'Error')
            exit 1
        }
        $answer = $box::Show('The installer needs PowerShell 7, which is not installed. Install it now with winget? Windows will ask for your permission.', $script:WindowTitle, 'YesNo', 'Question')
        if ($answer -ne 'Yes') { exit 1 }
        $wait = New-Object System.Windows.Forms.Form
        $wait.Text = $script:WindowTitle
        $wait.Size = New-Object System.Drawing.Size(420, 120)
        $wait.StartPosition = 'CenterScreen'
        $wait.ControlBox = $false
        $label = New-Object System.Windows.Forms.Label
        $label.Text = 'Installing PowerShell 7, please wait...'
        $label.AutoSize = $true
        $label.Location = New-Object System.Drawing.Point(16, 16)
        $bar = New-Object System.Windows.Forms.ProgressBar
        $bar.Style = 'Marquee'
        $bar.Size = New-Object System.Drawing.Size(370, 18)
        $bar.Location = New-Object System.Drawing.Point(16, 46)
        $wait.Controls.Add($label)
        $wait.Controls.Add($bar)
        $wait.Show()
        $proc = Start-Process -FilePath $winget.Source -ArgumentList @('install', '--id', 'Microsoft.PowerShell', '--exact', '--accept-package-agreements', '--accept-source-agreements') -WindowStyle Hidden -PassThru
        while (-not $proc.HasExited) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
        $wait.Close()
        $pwsh = Find-Pwsh
        if (-not $pwsh) {
            [void]$box::Show("PowerShell 7 could not be installed (winget exit code $($proc.ExitCode)). Install it from https://aka.ms/powershell and start this again.", $script:WindowTitle, 'OK', 'Error')
            exit 1
        }
    }
    Start-Process -FilePath $pwsh -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"' + $PSCommandPath + '"'))
}

if ($PSVersionTable.PSVersion.Major -lt 7) {
    if (-not $NoUi) { Invoke-Pwsh7Bootstrap }
    return
}

# =====================================================================================================
# 2. Setup (PowerShell 7 from here on): the repo's own modules do the detecting
# =====================================================================================================
$ErrorActionPreference = 'Stop'
function Show-FatalError {
    # Started by double-click the console is hidden, so a startup failure would leave nothing at all: show it and log it.
    param($ErrorRecord)
    $detail = "$($ErrorRecord.Exception.Message)`r`n`r`n$($ErrorRecord.ScriptStackTrace)"
    $log = Join-Path ([System.IO.Path]::GetTempPath()) 'WallpaperChanger-gui-error.log'
    try { Set-Content -LiteralPath $log -Value $detail -Encoding UTF8 } catch { }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show("The installer window could not start:`r`n`r`n$($ErrorRecord.Exception.Message)`r`n`r`nDetails were saved to:`r`n$log", 'Wallpaper Changer installer', 'OK', 'Error')
    }
    catch { }
}
if (-not $NoUi -and -not $IsWindows) { throw 'This installer is for Windows. Use Install-Linux-GUI.py on Linux.' }
$script:IsWin = [bool]$IsWindows
$script:DefaultInstallDir = Join-Path $env:LOCALAPPDATA 'WallpaperChanger'
$env:WALLPAPERCHANGER_HOME = $script:DefaultInstallDir      # so the modules read the real config of an existing install
try {
    foreach ($m in 'WallpaperChanger.Common', 'Matugen', 'Dependencies', 'InstallerUi', 'Monitors', 'WallpaperSeries') {
        $modPath = Join-Path (Join-Path (Join-Path $script:Repo 'scripts-windows') 'lib') "$m.psm1"
        if (-not (Test-Path -LiteralPath $modPath)) { throw "Missing file: $modPath (copy it from the update: scripts-windows\lib\$m.psm1)" }
        Import-Module $modPath -Force -DisableNameChecking
    }
}
catch { if (-not $NoUi) { Show-FatalError $_; exit 1 } else { throw } }

# ---- what is on this machine ------------------------------------------------------------------------
function Get-WizardFacts {
    $paths = Get-WcPaths
    $cfg = Get-WcConfig
    $src = Get-WallpaperSourceInfo -Repo $script:Repo
    $wallDir = [string]$cfg.wallpaperDir
    $hasLibrary = (Test-Path -LiteralPath $wallDir) -and (@(Get-ChildItem -LiteralPath $wallDir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d+-\d+$' }).Count -gt 0)
    [pscustomobject]@{
        InstallDir      = $script:DefaultInstallDir
        ConfigExists    = (Test-Path -LiteralPath $paths.Config)
        WallpaperDir    = $wallDir
        HasLibrary      = $hasLibrary
        PreviousRatios  = @($cfg.aspectRatios | Where-Object { $_ })
        Source          = $src
        Winget          = [bool](Get-Command winget -ErrorAction SilentlyContinue)
        WallpaperEngine = Get-WallpaperEngineExe
        OpenRgb         = Get-OpenRgbExe
        Matugen         = Find-Matugen
        Cargo           = Find-Cargo
        Ahk             = Find-AutoHotkey
        Python          = Find-Python -RequirePyQt6
        PythonBase      = Find-Python
        FilePilot       = [bool](Test-FilePilotInstalled)
    }
}

# ---- choices -> installer command line + answers ------------------------------------------------------
function ConvertTo-ArgumentString {
    # Windows command-line quoting for ProcessStartInfo.Arguments.
    param([string[]]$Arguments)
    $out = foreach ($a in $Arguments) {
        if ($a -eq '') { '""'; continue }
        if ($a -notmatch '[\s"]') { $a; continue }
        $q = $a -replace '(\\*)"', '$1$1\"'
        $q = $q -replace '(\\+)$', '$1$1'
        '"' + $q + '"'
    }
    $out -join ' '
}

function Get-InstallPlan {
    # $c: the wizard's choices (hashtable, see Get-WizardChoices). Returns Args (installer parameters),
    # Env (WC_ANSWER_* presets) and Summary (what will happen, for the last page).
    param([Parameter(Mandatory)][hashtable]$c)
    $yn = { param($b) if ($b) { 'y' } else { 'n' } }
    $a = @()
    if (-not $c.ConfigExists -and $c.WallpaperDir) { $a += '-WallpaperDir'; $a += ([string]$c.WallpaperDir).TrimEnd('\') }
    if ($c.Sync) {
        $a += '-AspectRatios'; $a += (@($c.Ratios) -join ',')
        if ($c.Nsfw) { $a += '-IncludeNsfw' }
        if ($c.SeriesNeeded) {                                    # only when the series page was shown (more than one series)
            if ($c.SeriesAll) { $a += '-AllSeries' }
            else {
                # 'series' = every character, 'series:charA+charB' = only those characters
                $items = foreach ($n in @($c.Series)) { if ($c.SeriesPartial -and $c.SeriesPartial.ContainsKey($n)) { "${n}:" + (@($c.SeriesPartial[$n]) -join '+') } else { $n } }
                $a += '-Series'; $a += (@($items) -join ',')
            }
        }
    }
    else { $a += '-SkipWallpapers' }
    if (-not $c.Hotkeys) { $a += '-NoStartup' }
    if ($c.OpenRgbTask) { $a += '-RegisterOpenRgbServer' }

    $answers = [ordered]@{
        SYNC_WALLPAPERS = & $yn $c.Sync
        NSFW            = & $yn ($c.Sync -and $c.Nsfw)
        MATUGEN         = & $yn $c.Matugen
        RUST            = & $yn $c.Matugen          # only asked when cargo is missing
        BUILDTOOLS      = & $yn $c.Matugen          # only asked when the C++ linker is missing
        AUTOHOTKEY      = & $yn $c.Ahk
        PYTHON          = & $yn $c.Python           # only asked when there is no Python at all
        PYVENV          = & $yn $c.Python
        FILEPILOT       = & $yn $c.FilePilot
        BUILD_CACHE     = & $yn $c.BuildCache
        CACHE_WATCHER   = & $yn $c.CacheWatcher
    }

    $s = @()
    $s += if ($c.Sync) { "- Wallpapers: copy the repo's wallpapers (ratios: $(@($c.Ratios) -join ', ')) into $($c.WallpaperDir)" } else { '- Wallpapers: leave my wallpaper folder alone' }
    if ($c.Sync) {
        if ($c.SeriesNeeded -and -not $c.SeriesAll) {
            $names = @($c.Series)
            $shown = ($names | Select-Object -First 8) -join ', '
            if ($names.Count -gt 8) { $shown += " and $($names.Count - 8) more" }
            $s += "- Series: $($names.Count) of $($c.SeriesTotal) ($shown)"
            if ($c.SeriesPartial -and $c.SeriesPartial.Count -gt 0) {
                $s += "- Characters left out in $($c.SeriesPartial.Count) series (group wallpapers need all their characters)"
            }
            $s += '  WARNING: files in those series folders that are not in the repo will be deleted (nsfw-* files never); other series are left alone'
        }
        else {
            if ($c.SeriesNeeded) { $s += "- Series: all $($c.SeriesTotal)" }
            $s += '  WARNING: files in those ratio folders that are not in the repo will be deleted (nsfw-* files never)'
        }
        if ($c.Nsfw) { $s += '- NSFW wallpapers are added too' }
    }
    $progs = @()
    if ($c.Matugen) { $progs += 'matugen (and Rust and the C++ Build Tools if needed)' }
    if ($c.Ahk) { $progs += 'AutoHotkey v2' }
    if ($c.Python) { $progs += 'Python and the PyQt6 environment' }
    if ($c.FilePilot) { $progs += 'File Pilot' }
    $s += if ($progs.Count -gt 0) { "- Programs to install: $($progs -join ', ')" } else { '- No programs will be installed' }
    $extra = @()
    if ($c.BuildCache) { $extra += 'build thumbnails and colors now' }
    if ($c.CacheWatcher) { $extra += 'keep them updated in the background' }
    if ($c.Hotkeys) { $extra += 'keyboard shortcuts at login' }
    if ($c.OpenRgbTask) { $extra += 'run OpenRGB as administrator at logon (one permission prompt)' }
    if ($extra.Count -gt 0) { $s += "- Also: $($extra -join '; ')" }
    $s += "- Scripts go to $($c.InstallDir)" + $(if ($c.ConfigExists) { ' (updated; your settings and caches are kept)' } else { '' })
    [pscustomobject]@{ Args = $a; Env = $answers; Summary = $s }
}

# ---- reading the installer's output ------------------------------------------------------------------
class TermBuffer {
    # Just enough of a terminal for installer output: strips ANSI/VT, honours \r (progress bars) and \b.
    [string]$Cur = ''
    [bool]$Overwrite = $false
    [string]$Pending = ''
    static [regex]$Ansi = [regex]::new('\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()][A-Z0-9]|\x1b[=>78]')

    [string[]] Feed([string]$text) {
        $t = [TermBuffer]::Ansi.Replace($this.Pending + $text, '')
        $this.Pending = ''
        $esc = $t.LastIndexOf([char]27)               # an escape sequence cut in half by the read: wait for the rest
        if ($esc -ge 0) { $this.Pending = $t.Substring($esc); $t = $t.Substring(0, $esc) }
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($ch in $t.ToCharArray()) {
            if ($ch -eq [char]13) { $this.Overwrite = $true }
            elseif ($ch -eq [char]10) { $lines.Add($this.Cur); $this.Cur = ''; $this.Overwrite = $false }
            elseif ($ch -eq [char]8) { if ($this.Cur.Length -gt 0) { $this.Cur = $this.Cur.Substring(0, $this.Cur.Length - 1) } }
            else {
                if ($this.Overwrite) { $this.Cur = ''; $this.Overwrite = $false }
                $this.Cur += $ch
            }
        }
        return $lines.ToArray()
    }
}

function Get-PromptKind {
    # Is this unfinished line a question waiting for an answer? 'password' | 'yesno' | 'text' | $null
    param([string]$Live)
    if ([string]::IsNullOrWhiteSpace($Live) -or $Live.Trim().Length -lt 6) { return $null }
    if ($Live -match '(?i)(pass(word|phrase)|\bpin\b)[^:]*:\s*$') { return 'password' }
    if ($Live -match '(\d{1,3})\s?%|[\u2588\u2591\u2592\u2593\u25a0]|\[[=>#. -]{5,}\]') { return $null }    # progress bars
    if ($Live -notmatch '[A-Za-z]{3}') { return $null }                                                   # spinners
    if ($Live -match '\[[yY]/[nN]\]|\([yY]/[nN]\)|\([yY]es/[nN]o\)') { return 'yesno' }
    if ($Live -match '[\]?:>)]\s*$') { return 'text' }
    return $null
}

class StepRunner {
    # Runs one process with redirected input/output and is pumped from the UI thread (no background threads, so no
    # runspace trouble): Pump() collects whatever has arrived and says if it ended or is waiting for an answer.
    [System.Diagnostics.Process]$Proc
    [TermBuffer]$Term = [TermBuffer]::new()
    [object]$OutTask
    [object]$ErrTask
    [char[]]$OutBuf = [char[]]::new(4096)
    [char[]]$ErrBuf = [char[]]::new(4096)
    [bool]$OutDone
    [bool]$ErrDone
    [bool]$Waiting
    [datetime]$LastData = [datetime]::UtcNow
    [object]$ExitSeen

    [void] Start([string]$exe, [string]$arguments, [string]$cwd, [hashtable]$envVars) {
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $exe
        $psi.Arguments = $arguments
        $psi.WorkingDirectory = $cwd
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false)
        foreach ($k in $envVars.Keys) { $psi.Environment[[string]$k] = [string]$envVars[$k] }
        $this.Proc = [System.Diagnostics.Process]::Start($psi)
        $this.Proc.StandardInput.AutoFlush = $true
    }

    hidden [string[]] Drain([bool]$isErr) {
        $found = [System.Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt 50; $i++) {
            if ($isErr) { if ($this.ErrDone) { break } } elseif ($this.OutDone) { break }
            # plain assignments on purpose: "$x = if (...) { $array }" would unroll the array into a COPY, and the
            # pending read would then fill a different buffer than the one decoded afterwards
            if ($isErr) { $reader = $this.Proc.StandardError; $buf = $this.ErrBuf; $task = $this.ErrTask }
            else { $reader = $this.Proc.StandardOutput; $buf = $this.OutBuf; $task = $this.OutTask }
            if ($null -eq $task) {
                $task = $reader.ReadAsync($buf, 0, $buf.Length)
                if ($isErr) { $this.ErrTask = $task } else { $this.OutTask = $task }
            }
            if (-not $task.IsCompleted) { break }
            $n = 0
            if (-not $task.IsFaulted -and -not $task.IsCanceled) { $n = $task.Result }
            if ($isErr) { $this.ErrTask = $null } else { $this.OutTask = $null }
            if ($n -le 0) { if ($isErr) { $this.ErrDone = $true } else { $this.OutDone = $true }; break }
            $this.LastData = [datetime]::UtcNow
            $this.Waiting = $false
            foreach ($l in $this.Term.Feed([string]::new($buf, 0, $n))) { $found.Add($l) }
        }
        return $found.ToArray()
    }

    [hashtable] Pump() {
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($l in $this.Drain($false)) { $lines.Add($l) }
        foreach ($l in $this.Drain($true)) { $lines.Add($l) }
        $result = @{ Lines = $lines.ToArray(); Live = $this.Term.Cur; Prompt = $null; Exit = $null }
        if ($this.Proc.HasExited) {
            if ($null -eq $this.ExitSeen) { $this.ExitSeen = [datetime]::UtcNow }
            $grace = ([datetime]::UtcNow - [datetime]$this.ExitSeen).TotalMilliseconds
            if (($this.OutDone -and $this.ErrDone) -or $grace -gt 1500) {
                if ($this.Term.Cur) { $result.Lines = @($result.Lines) + @($this.Term.Cur); $result.Live = ''; $this.Term.Cur = '' }
                $result.Exit = $this.Proc.ExitCode
            }
            return $result
        }
        if (-not $this.Waiting -and ([datetime]::UtcNow - $this.LastData).TotalMilliseconds -gt 800) {
            $kind = Get-PromptKind $this.Term.Cur
            if ($kind) { $this.Waiting = $true; $result.Prompt = @{ Kind = $kind; Text = $this.Term.Cur.Trim() } }
        }
        return $result
    }

    [void] Send([string]$text) {
        $this.Waiting = $false
        $this.Proc.StandardInput.WriteLine($text)
    }

    [void] Cancel() {
        if ($null -eq $this.Proc -or $this.Proc.HasExited) { return }
        try {
            if ($script:IsWin) { & taskkill.exe /PID $this.Proc.Id /T /F 2>&1 | Out-Null } else { $this.Proc.Kill($true) }
        }
        catch { }
    }
}

# =====================================================================================================
# 3. UI facade: every WinForms call lives in these few functions (the tests replace them with a fake)
# =====================================================================================================
function Initialize-UiFacade {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    try {
        if (-not ('Wc.GuiDpi' -as [type])) {
            Add-Type -Namespace Wc -Name GuiDpi -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
        }
        [void][Wc.GuiDpi]::SetProcessDPIAware()          # crisp text on scaled displays (same trick as Monitors.psm1)
    }
    catch { }
    try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch { }
    try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }
}

function New-Size { param([int]$W, [int]$H) New-Object System.Drawing.Size($W, $H) }
function New-Pad { param([int]$All) New-Object System.Windows.Forms.Padding($All) }
function New-Pad4 { param([int]$L, [int]$T, [int]$R, [int]$B) New-Object System.Windows.Forms.Padding($L, $T, $R, $B) }
function New-Point { param([int]$X, [int]$Y) New-Object System.Drawing.Point($X, $Y) }
function New-Rgb { param([int]$R, [int]$G, [int]$B) [System.Drawing.Color]::FromArgb($R, $G, $B) }
function New-UiFont { param([string]$Name, [single]$Size, [bool]$Bold = $false) if ($Bold) { New-Object System.Drawing.Font($Name, $Size, [System.Drawing.FontStyle]::Bold) } else { New-Object System.Drawing.Font($Name, $Size) } }

function New-Ctl {
    # New-Ctl 'Label' @{ Text = 'hi'; AutoSize = $true } [children]. Enum properties are given as strings ('Fill').
    param([Parameter(Mandatory)][string]$Type, [hashtable]$Props = @{}, [object[]]$Children = @())
    $c = New-Object -TypeName "System.Windows.Forms.$Type"
    foreach ($k in @($Props.Keys)) { $c.$k = $Props[$k] }
    foreach ($ch in $Children) { Add-Child $c $ch }
    return $c
}
function Add-Child { param($Parent, $Child) $Parent.Controls.Add($Child) }
function On { param($Ctl, [string]$Event, [scriptblock]$Handler) $Ctl."add_$Event"($Handler) }
function Add-ListItem { param($List, [string]$Text, [bool]$Checked) [void]$List.Items.Add($Text, $Checked) }
function Get-CheckedTexts { param($List) @($List.CheckedItems | ForEach-Object { [string]$_ }) }
function Add-LogLines { param($Box, [string[]]$Lines) if ($Lines.Count -gt 0) { $Box.AppendText((($Lines -join "`r`n") + "`r`n")) } }
function Clear-Log { param($Box) $Box.Clear() }
function Show-Msg { param([string]$Text, [string]$Kind = 'Information') [void][System.Windows.Forms.MessageBox]::Show($Text, $script:WindowTitle, 'OK', $Kind) }
function Ask-YesNo { param([string]$Text) ([System.Windows.Forms.MessageBox]::Show($Text, $script:WindowTitle, 'YesNo', 'Question') -eq 'Yes') }
function Pick-Folder {
    param([string]$Start)
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    if ($Start -and (Test-Path -LiteralPath $Start)) { $d.SelectedPath = $Start }
    if ($d.ShowDialog() -eq 'OK') { return $d.SelectedPath }
    return $null
}
function Ask-Text {
    # Small modal text box (also used masked for passwords). Returns $null when cancelled.
    param([string]$Prompt, [bool]$Secret = $false)
    $f = New-Ctl 'Form' @{ Text = $script:WindowTitle; ClientSize = (New-Size 520 150); StartPosition = 'CenterParent'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false }
    $lbl = New-Ctl 'Label' @{ Text = $Prompt; Location = (New-Point 14 12); Size = (New-Size 492 44) }
    $txt = New-Ctl 'TextBox' @{ Location = (New-Point 14 62); Size = (New-Size 492 24); UseSystemPasswordChar = $Secret }
    $ok = New-Ctl 'Button' @{ Text = 'OK'; Location = (New-Point 334 106); DialogResult = 'OK' }
    $no = New-Ctl 'Button' @{ Text = 'Cancel'; Location = (New-Point 424 106); DialogResult = 'Cancel' }
    foreach ($c in $lbl, $txt, $ok, $no) { Add-Child $f $c }
    $f.AcceptButton = $ok
    $f.CancelButton = $no
    if ($f.ShowDialog() -eq 'OK') { return $txt.Text }
    return $null
}
function New-PumpTimer { param([int]$IntervalMs, [scriptblock]$Tick) $t = New-Object System.Windows.Forms.Timer; $t.Interval = $IntervalMs; $t.add_Tick($Tick); $t }
function Show-Form { param($Form) [void]$Form.ShowDialog() }
function Close-Form { param($Form) $Form.Close() }
function Show-Splash {
    param([string]$Text)
    $f = New-Ctl 'Form' @{ Text = $script:WindowTitle; ClientSize = (New-Size 420 90); StartPosition = 'CenterScreen'; FormBorderStyle = 'FixedDialog'; ControlBox = $false }
    Add-Child $f (New-Ctl 'Label' @{ Text = $Text; AutoSize = $true; Location = (New-Point 16 16) })
    Add-Child $f (New-Ctl 'ProgressBar' @{ Style = 'Marquee'; Size = (New-Size 388 18); Location = (New-Point 16 48) })
    $f.Show()
    $f.Refresh()
    $f
}
function Close-Splash { param($Splash) if ($Splash) { $Splash.Close() } }

# =====================================================================================================
# 4. The wizard
# =====================================================================================================
$script:WrapWidth = 700

function New-Text {
    param([string]$Text, [bool]$Bold = $false, $Color = $null, [int]$Indent = 0)
    $p = @{ Text = $Text; AutoSize = $true; MaximumSize = (New-Size $script:WrapWidth 0); Margin = (New-Pad4 $Indent 2 0 6) }
    if ($Bold) { $p.Font = New-UiFont 'Segoe UI' 9 $true }
    if ($Color) { $p.ForeColor = $Color }
    New-Ctl 'Label' $p
}

function New-SysColor { param([string]$Name) [System.Drawing.Color]::FromName($Name) }
function Refresh-Ctl { param($Ctl) $Ctl.Invalidate() }
function Clear-Children { param($Parent) $Parent.Controls.Clear() }
function Set-HandCursor { param($Ctl) $Ctl.Cursor = [System.Windows.Forms.Cursors]::Hand }
function Enable-DoubleBuffer {
    param($Ctl)
    try { $Ctl.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($Ctl, $true) } catch { }
}
function Set-FlatInvisible {
    # A button-style CheckBox whose own look is invisible (same colour everywhere): the Paint handler draws it all.
    param($Ctl, [string]$Color)
    $c = [System.Drawing.Color]::FromName($Color)
    $Ctl.FlatAppearance.BorderSize = 0
    $Ctl.FlatAppearance.CheckedBackColor = $c
    $Ctl.FlatAppearance.MouseOverBackColor = $c
    $Ctl.FlatAppearance.MouseDownBackColor = $c
    $Ctl.BackColor = $c
}
function Get-ScrollBarWidth { [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth }
function Measure-LabelHeight {
    # Height a label needs for its text when wrapped at $Width (the label keeps AutoSize off, so we size it ourselves).
    param($Label, [int]$Width)
    [int]$Label.GetPreferredSize((New-Size $Width 0)).Height
}
function Enable-Focusable {
    # A Panel cannot take focus by default, so the mouse wheel would not scroll it until something inside was clicked.
    param($Ctl)
    try {
        $Ctl.GetType().GetMethod('SetStyle', [System.Reflection.BindingFlags]'Instance,NonPublic').Invoke($Ctl, @([System.Windows.Forms.ControlStyles]::Selectable, $true))
        $Ctl.TabStop = $true
    }
    catch { }
}
function Set-AntiAlias { param($E) $E.Graphics.SmoothingMode = 'AntiAlias' }
function Draw-RoundRect {
    # Fill and/or outline a rounded rectangle. Colours are names ('Highlight', 'Window', 'White', ...).
    param($E, [string]$Fill, [string]$Border, [double]$BorderWidth, [double]$X, [double]$Y, [double]$W, [double]$H, [double]$R)
    $g = $E.Graphics
    $d = [single]([Math]::Max(1, [Math]::Min($R * 2, [Math]::Min($W, $H))))
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    try {
        $path.AddArc([single]$X, [single]$Y, $d, $d, 180, 90)
        $path.AddArc([single]($X + $W - $d), [single]$Y, $d, $d, 270, 90)
        $path.AddArc([single]($X + $W - $d), [single]($Y + $H - $d), $d, $d, 0, 90)
        $path.AddArc([single]$X, [single]($Y + $H - $d), $d, $d, 90, 90)
        $path.CloseFigure()
        if ($Fill) {
            $brush = New-Object System.Drawing.SolidBrush -ArgumentList ([System.Drawing.Color]::FromName($Fill))
            try { $g.FillPath($brush, $path) } finally { $brush.Dispose() }
        }
        if ($Border) {
            $pen = New-Object System.Drawing.Pen -ArgumentList ([System.Drawing.Color]::FromName($Border)), ([single]$BorderWidth)
            try { $g.DrawPath($pen, $path) } finally { $pen.Dispose() }
        }
    }
    finally { $path.Dispose() }
}
function Draw-Dot {
    param($E, [string]$Fill, [double]$X, [double]$Y, [double]$D)
    $brush = New-Object System.Drawing.SolidBrush -ArgumentList ([System.Drawing.Color]::FromName($Fill))
    try { $E.Graphics.FillEllipse($brush, [single]$X, [single]$Y, [single]$D, [single]$D) } finally { $brush.Dispose() }
}

function Format-DetectedLine {
    # "3440x1440 -> 21-9"  becomes  "3440 x 1440  ->  21-9" with the proper multiplication sign and arrow (added at runtime: this file stays ASCII).
    param([string]$Line)
    $t = ($Line.Trim() -replace '\s*->\s*', ('  ' + [char]0x2192 + '  '))
    $t -replace '\b(\d+)\s*x\s*(\d+)\b', ('$1' + [char]0x00D7 + '$2')
}

function Get-RatioRect {
    # The proportional preview rectangle for an aspect ratio like "21-9": fitted into MaxW x MaxH, centred in the box. $null if unparsable.
    param([string]$Ratio, [double]$BoxW, [double]$BoxH, [double]$MaxW = 60, [double]$MaxH = 36)
    $parts = $Ratio -split '[-:x/]'
    if ($parts.Count -ne 2) { return $null }
    $w = 0.0; $h = 0.0
    if (-not ([double]::TryParse($parts[0], [ref]$w) -and [double]::TryParse($parts[1], [ref]$h))) { return $null }
    if ($w -le 0 -or $h -le 0) { return $null }
    $scale = [Math]::Min($MaxW / $w, $MaxH / $h)
    $rw = $w * $scale; $rh = $h * $scale
    [pscustomobject]@{ X = ($BoxW - $rw) / 2; Y = ($BoxH - $rh) / 2; W = $rw; H = $rh }
}

function Get-ToggleGeometry {
    # Track (pill) and thumb of the switch for a control of W x H.
    param([double]$W, [double]$H, [bool]$On)
    $ph = [Math]::Min($H - 2, 24); $pw = [Math]::Max($W - 2, $ph * 1.8)
    $x0 = ($W - $pw) / 2; $y0 = ($H - $ph) / 2; $margin = 3; $d = $ph - 2 * $margin
    $minX = $x0 + $margin; $maxX = $x0 + $pw - $margin - $d
    [pscustomobject]@{ TrackX = $x0; TrackY = $y0; TrackW = $pw; TrackH = $ph; Radius = $ph / 2
        ThumbX = $(if ($On) { $maxX } else { $minX }); ThumbY = $y0 + $margin; ThumbD = $d }
}

function Paint-RatioPreview {
    param($Ctl, $E)
    $r = Get-RatioRect $Ctl.Tag.Ratio $Ctl.Width $Ctl.Height
    if (-not $r) { return }
    Set-AntiAlias $E
    Draw-RoundRect $E 'Window' 'Highlight' 1.5 $r.X $r.Y $r.W $r.H 2
}

function Paint-Card {
    # Outline of a tile / option card: thicker and in the highlight colour while its switch or checkbox is on.
    param($Ctl, $E)
    $on = [bool]$Ctl.Tag.Check.Checked
    Set-AntiAlias $E
    Draw-RoundRect $E 'Window' $(if ($on) { 'Highlight' } else { 'ControlLight' }) $(if ($on) { 2 } else { 1 }) 1 1 ($Ctl.Width - 3) ($Ctl.Height - 3) 8
}

function Paint-Toggle {
    param($Ctl, $E)
    $on = [bool]$Ctl.Checked
    $g = Get-ToggleGeometry $Ctl.Width $Ctl.Height $on
    Set-AntiAlias $E
    Draw-RoundRect $E $(if ($on) { 'Highlight' } else { 'ControlDark' }) $null 0 $g.TrackX $g.TrackY $g.TrackW $g.TrackH $g.Radius
    Draw-Dot $E 'White' $g.ThumbX $g.ThumbY $g.ThumbD
}

function Switch-CardCheck {
    # Clicking anywhere on a tile or option card flips its checkbox / switch.
    param($Ctl)
    $chk = $Ctl.Tag.Check
    if ($chk.Enabled) { $chk.Checked = -not $chk.Checked }
}

function New-ToggleCard {
    # A card with a title, a description and a switch on the right. Returns @{ Card; Check } (Check is the CheckBox that holds the state).
    param([string]$Title, [string]$Detail, [bool]$Checked = $false, [bool]$Enabled = $true, [int]$Width = 700)
    $card = New-Ctl 'Panel' @{ Width = $Width; Height = 74; BackColor = (New-SysColor 'Window'); Margin = (New-Pad4 0 0 0 10) }
    $toggle = New-Ctl 'CheckBox' @{ Appearance = 'Button'; FlatStyle = 'Flat'; Text = ''; Width = 46; Height = 24; Left = ($Width - 62); Top = 25; Checked = $Checked; Enabled = $Enabled }
    Set-FlatInvisible $toggle 'Window'
    $head = New-Ctl 'Label' @{ Text = $Title; Left = 16; Top = 10; Width = ($Width - 100); Height = 20; Font = (New-UiFont 'Segoe UI' 9 $true); Enabled = $Enabled }
    $body = New-Ctl 'Label' @{ Text = $Detail; Left = 16; Top = 32; Width = ($Width - 100); Height = 34; Enabled = $Enabled }
    foreach ($x in $head, $body, $toggle) { Add-Child $card $x }
    $tag = @{ Check = $toggle; Card = $card }
    foreach ($x in $card, $head, $body, $toggle) { $x.Tag = $tag }
    foreach ($x in $card, $head, $body) { On $x 'Click' { param($s, $e) Switch-CardCheck $s }; Set-HandCursor $x }
    On $card 'Paint' { param($s, $e) Paint-Card $s $e }
    On $toggle 'Paint' { param($s, $e) Paint-Toggle $s $e }
    On $toggle 'CheckedChanged' { param($s, $e) Refresh-Ctl $s; Refresh-Ctl $s.Tag.Card }
    Enable-DoubleBuffer $card
    @{ Card = $card; Check = $toggle }
}

function New-RatioTile {
    # A selectable tile for one aspect ratio: checkbox, name, "connected display" note and a proportional preview.
    param([string]$Ratio, [bool]$Checked, [bool]$Connected)
    $tile = New-Ctl 'Panel' @{ Width = 220; Height = 72; BackColor = (New-SysColor 'Window'); Margin = (New-Pad4 0 0 12 12) }
    $check = New-Ctl 'CheckBox' @{ Text = ''; Left = 12; Top = 25; Width = 20; Height = 20; Checked = $Checked }
    $name = New-Ctl 'Label' @{ Text = $Ratio; Left = 38; Top = 14; Width = 80; Height = 22; Font = (New-UiFont 'Segoe UI' 10 $true) }
    $note = New-Ctl 'Label' @{ Text = $(if ($Connected) { 'Connected display' } else { '' }); Left = 38; Top = 38; Width = 100; Height = 18 }
    $preview = New-Ctl 'Panel' @{ Left = 144; Top = 14; Width = 68; Height = 44; BackColor = (New-SysColor 'Window') }
    foreach ($x in $check, $name, $note, $preview) { Add-Child $tile $x }
    $tag = @{ Ratio = $Ratio; Check = $check; Card = $tile }
    foreach ($x in $tile, $check, $name, $note, $preview) { $x.Tag = $tag }
    foreach ($x in $tile, $name, $note, $preview) { On $x 'Click' { param($s, $e) Switch-CardCheck $s }; Set-HandCursor $x }
    On $tile 'Paint' { param($s, $e) Paint-Card $s $e }
    On $preview 'Paint' { param($s, $e) Paint-RatioPreview $s $e }
    On $check 'CheckedChanged' { param($s, $e) Refresh-Ctl $s.Tag.Card }
    Enable-DoubleBuffer $tile
    Enable-DoubleBuffer $preview
    @{ Tile = $tile; Check = $check; Ratio = $Ratio }
}
function New-PageBody { New-Ctl 'FlowLayoutPanel' @{ Dock = 'Fill'; FlowDirection = 'TopDown'; WrapContents = $false; AutoScroll = $true; Padding = (New-Pad 16) } }

function New-WelcomePage($facts) {
    $body = New-PageBody
    Add-Child $body (New-Text 'This wizard installs Wallpaper-changer: the scripts, the wallpaper picker, the keyboard shortcuts and the colour theming of your apps. It asks a few questions, then runs the installer for you.')
    Add-Child $body (New-Text 'What was found on this PC:' $true)
    $line = {
        param($ok, $text)
        New-Text ($(if ($ok) { '[OK]   ' } else { '[--]   ' }) + $text) $false $null 8
    }
    Add-Child $body (& $line $true $(if ($facts.ConfigExists) { "Wallpaper-changer is already installed in $($facts.InstallDir). Running the installer updates the scripts and keeps your settings and caches." } else { "Not installed yet. It will go to $($facts.InstallDir)." }))
    Add-Child $body (& $line ([bool]$facts.WallpaperEngine) $(if ($facts.WallpaperEngine) { "Wallpaper Engine: $($facts.WallpaperEngine)" } else { 'Wallpaper Engine was not found. It is what actually draws the wallpaper; install it from Steam (then start it once).' }))
    Add-Child $body (& $line ([bool]$facts.OpenRgb) $(if ($facts.OpenRgb) { "OpenRGB: $($facts.OpenRgb) (your RGB devices can follow the wallpaper colour)" } else { 'OpenRGB was not found. It is optional: without it the RGB sync is skipped (https://openrgb.org).' }))
    Add-Child $body (& $line $facts.Winget $(if ($facts.Winget) { 'winget is available, so missing programs can be installed for you.' } else { 'winget is not available, so missing programs have to be installed by hand.' }))
    @{ Key = 'welcome'; Title = 'Welcome'; Subtitle = 'Install or update Wallpaper-changer'; Panel = $body; Ctl = @{}; OnShow = $null; Validate = $null; Skip = $null }
}

function New-WallpapersPage($facts) {
    $body = New-PageBody
    $c = @{}
    $c.Info = New-Text ''
    Add-Child $body $c.Info
    $c.Sync = New-Ctl 'RadioButton' @{ Text = "Copy the repo's wallpapers into my wallpaper folder"; AutoSize = $true; Margin = (New-Pad4 0 6 0 2) }
    $c.Skip = New-Ctl 'RadioButton' @{ Text = 'Leave my wallpaper folder alone (I add wallpapers myself)'; AutoSize = $true; Margin = (New-Pad4 0 2 0 6) }
    Add-Child $body $c.Sync
    Add-Child $body $c.Skip
    Add-Child $body (New-Text 'Wallpaper folder:' $true)
    $c.Dir = New-Ctl 'TextBox' @{ Width = 520; ReadOnly = [bool]$facts.ConfigExists }
    $c.Browse = New-Ctl 'Button' @{ Text = 'Browse...'; AutoSize = $true; Enabled = (-not $facts.ConfigExists) }
    $row = New-Ctl 'FlowLayoutPanel' @{ FlowDirection = 'LeftToRight'; AutoSize = $true; WrapContents = $false }
    Add-Child $row $c.Dir
    Add-Child $row $c.Browse
    Add-Child $body $row
    $c.DirNote = New-Text $(if ($facts.ConfigExists) { 'This is the folder from your existing settings (config.json); edit that file to change it.' } else { '' })
    Add-Child $body $c.DirNote
    $c.Warn = New-Text 'Careful: wallpapers in the chosen ratio folders that are not in the repo are DELETED (files named nsfw-* never are). Pick "leave alone" if your folder is your own library.' $true (New-Rgb 192 57 43)
    Add-Child $body $c.Warn
    # handlers are plain script blocks calling named functions that read $script:Pg / $script:Facts
    On $c.Sync 'CheckedChanged' { Update-WallpapersPage }
    On $c.Browse 'Click' { Select-WallpaperFolder }
    @{ Key = 'wallpapers'; Title = 'Wallpapers'; Subtitle = 'Where the wallpapers come from'; Panel = $body; Ctl = $c
        OnShow = { Show-WallpapersPage }; Validate = { Test-WallpapersPage }; Skip = $null }
}

function Update-WallpapersPage {
    $c = $script:Pg.wallpapers.Ctl
    $c.Warn.Visible = [bool]$c.Sync.Checked
}

function Select-WallpaperFolder {
    $c = $script:Pg.wallpapers.Ctl
    $p = Pick-Folder $c.Dir.Text
    if ($p) { $c.Dir.Text = $p }
}

function Show-WallpapersPage {
    $facts = $script:Facts
    $c = $script:Pg.wallpapers.Ctl
    $src = $facts.Source
    if ($c.Info.Tag) { return }                 # fill once
    $c.Info.Tag = 'done'
    $c.Dir.Text = $facts.WallpaperDir
    if ($src.Path) {
        $c.Info.Text = "Wallpapers from: $($src.Path)" + $(if ($src.UsingDefault) { ' (the bundled defaults; put your own in a folder called "wallpapers" next to this installer to use those instead)' } else { '' })
        $c.Skip.Checked = [bool]$facts.HasLibrary         # an existing library is never the default target of a deleting sync
        $c.Sync.Checked = -not [bool]$facts.HasLibrary
    }
    else {
        $c.Info.Text = 'No usable wallpaper source was found next to this installer (expected wallpapers\sfw\<aspect-ratio>\...), so nothing can be copied. Put your wallpapers directly into the folder below, in one folder per aspect ratio (16-9, 21-9, ...).'
        $c.Sync.Enabled = $false
        $c.Skip.Checked = $true
    }
    Update-WallpapersPage
}

function Test-WallpapersPage {
    $c = $script:Pg.wallpapers.Ctl
    if (-not $c.Dir.Text.Trim()) { Show-Msg 'Choose a wallpaper folder.' 'Information'; return $false }
    return $true
}

function New-RatiosPage($facts) {
    $body = New-PageBody
    $c = @{ Filled = $false; Tiles = @() }
    $c.Detected = New-Ctl 'FlowLayoutPanel' @{ FlowDirection = 'TopDown'; WrapContents = $false; AutoSize = $true; BorderStyle = 'FixedSingle'; Padding = (New-Pad 10); Margin = (New-Pad4 0 0 0 12); Visible = $false }
    $c.TilesTitle = New-Text 'Aspect ratios to install' $true
    $c.OnlyOne = New-Text ''
    $c.OnlyOne.Visible = $false
    $c.TilesFlow = New-Ctl 'FlowLayoutPanel' @{ FlowDirection = 'LeftToRight'; WrapContents = $true; AutoSize = $true; MaximumSize = (New-Size $script:WrapWidth 0) }
    $nsfw = New-ToggleCard 'NSFW wallpapers' 'Also copy the NSFW set (files named nsfw-*) for the ratios chosen above.' $false $true
    $c.NsfwCard = $nsfw.Card
    $c.Nsfw = $nsfw.Check
    $c.NsfwCard.Visible = $false
    foreach ($x in $c.Detected, $c.TilesTitle, $c.OnlyOne, $c.TilesFlow, $c.NsfwCard) { Add-Child $body $x }
    @{ Key = 'ratios'; Title = 'Aspect ratios'; Subtitle = 'Review your displays and pick the wallpaper sets to copy'; Panel = $body; Ctl = $c
        OnShow = { Show-RatiosPage }; Validate = { Test-RatiosPage }; Skip = { Test-RatiosPageSkipped } }
}

function Test-RatiosPageSkipped {
    # Nothing to choose when no wallpapers are going to be copied.
    -not ($script:Facts.Source.Path -and $script:Pg.wallpapers.Ctl.Sync.Checked)
}

function Show-RatiosPage {
    $facts = $script:Facts
    $c = $script:Pg.ratios.Ctl
    $src = $facts.Source
    if ($c.Filled) { return }
    $c.Filled = $true
    $sugg = Get-SuggestedAspectRatios -Available $src.Ratios -Previous $facts.PreviousRatios
    $pre = if (@($sugg.Suggested).Count -gt 0) { @($sugg.Suggested) } else { @($src.Ratios) }
    if (@($sugg.Detected).Count -gt 0) {
        Add-Child $c.Detected (New-Text 'Detected displays' $true)
        foreach ($d in @($sugg.Detected)) { Add-Child $c.Detected (New-Text (Format-DetectedLine $d)) }
        $c.Detected.Visible = $true
    }
    if (@($src.Ratios).Count -gt 1) {
        foreach ($r in $src.Ratios) {
            $t = New-RatioTile $r ($pre -contains $r) (@($sugg.Connected) -contains $r)
            Add-Child $c.TilesFlow $t.Tile
            $c.Tiles += $t
        }
    }
    else {
        $c.TilesTitle.Visible = $false
        $c.OnlyOne.Text = "Only $(@($src.Ratios)[0]) is available, so that is what will be copied."
        $c.OnlyOne.Visible = $true
    }
    $c.NsfwCard.Visible = [bool]$src.HasNsfw
}

function Test-RatiosPage {
    $c = $script:Pg.ratios.Ctl
    if (@($c.Tiles).Count -gt 0 -and @($c.Tiles | Where-Object { $_.Check.Checked }).Count -eq 0) { Show-Msg 'Select at least one aspect ratio.' 'Information'; return $false }
    return $true
}

# ---- series page: a matrix of checkboxes that reflows with the window ------------------------------------
# A series with more than one character gets an arrow that opens a drawer (a second, full-width matrix) with its
# characters; the series checkbox then shows all / some / none of them. A group wallpaper is installed only when
# every character in its file name is ticked.
function Get-SelectedRatios {
    # The aspect ratios the ratios page ended up with (the only one when there is just one).
    param($Facts, $Pages)
    $r = $Pages.ratios.Ctl
    if (@($r.Tiles).Count -gt 0) { return @($r.Tiles | Where-Object { $_.Check.Checked } | ForEach-Object { $_.Ratio }) }
    return @($Facts.Source.Ratios)
}

function Get-SeriesCandidates {
    # Series available for the current source + ratios + NSFW choice, one entry per series however many ratios have it
    # (NSFW-only series only when NSFW is on), and their characters. Cached per choice. Empty when nothing will be copied.
    param($Facts, $Pages)
    $r = $Pages.ratios.Ctl
    $c = $Pages.series.Ctl
    if (-not $Facts.Source.Path -or -not $Pages.wallpapers.Ctl.Sync.Checked -or -not $r.Filled) { return @() }
    $ratios = @(Get-SelectedRatios $Facts $Pages)
    $nsfw = [bool]($r.NsfwCard.Visible -and $r.Nsfw.Checked)
    $key = "$($Facts.Source.Path)|$nsfw|$($ratios -join ',')"
    if ($c.CacheKey -ne $key) {
        $c.CacheKey = $key
        $c.Cache = @(Get-WallpaperSeries -Root $Facts.Source.Path -Ratios $ratios -IncludeNsfw:$nsfw)
        $c.CharCache = Get-SeriesCharacters -Root $Facts.Source.Path -Ratios $ratios -IncludeNsfw:$nsfw
    }
    return @($c.Cache)
}

function Get-SeriesMultiChars {
    # series -> characters, only for series with more than one character (those get an arrow and a drawer)
    param($Pages)
    $c = $Pages.series.Ctl
    $out = @{}
    foreach ($k in @($c.CharCache.Keys)) { if (@($c.CharCache[$k]).Count -gt 1) { $out[$k] = @($c.CharCache[$k]) } }
    $out
}

function Get-SeriesTicked {
    # The characters currently ticked in a series that has a drawer (everything until the user unticks something).
    param($Pages, [string]$Name)
    $c = $Pages.series.Ctl
    $st = $c.CharState[$Name]
    @($c.CharCache[$Name] | Where-Object { -not $st -or -not $st.ContainsKey($_) -or $st[$_] })
}

function Get-SeriesSelection {
    # @{ Needed; Names; Partial; All; Total } : what the series page currently stands for. Partial maps a series to the
    # characters that stay in, only for series narrowed to some of them.
    param($Facts, $Pages)
    $c = $Pages.series.Ctl
    $cand = @(Get-SeriesCandidates $Facts $Pages)
    if ($cand.Count -le 1) { return @{ Needed = $false; Names = @(); Partial = @{}; All = $true; Total = $cand.Count } }
    $multi = Get-SeriesMultiChars $Pages
    $names = [System.Collections.Generic.List[string]]::new()
    $partial = @{}
    foreach ($s in $cand) {
        $n = $s.Name
        if ($multi.ContainsKey($n)) {
            $t = @(Get-SeriesTicked $Pages $n)
            if ($t.Count -eq 0) { continue }
            $names.Add($n)
            if ($t.Count -lt $multi[$n].Count) { $partial[$n] = $t }
        }
        elseif (-not $c.State.ContainsKey($n) -or $c.State[$n]) { $names.Add($n) }
    }
    @{ Needed = $true; Names = $names.ToArray(); Partial = $partial; All = ($names.Count -eq $cand.Count -and $partial.Count -eq 0); Total = $cand.Count }
}

function Get-PrettyCharacter {
    # firstCharacter -> 'first character' (display only)
    param([string]$Name)
    ([regex]::Replace($Name, '([a-z0-9])([A-Z])', '$1 $2')).ToLowerInvariant()
}

function New-SeriesTile {
    # One series tile (checkbox, wrapped name, optional notes and expander). Size and wrapping come from Set-TileMatrix.
    param([string]$Name, [string]$Kind, [bool]$Multi)
    $tile = New-Ctl 'Panel' @{ Width = 220; Height = 44; BackColor = (New-SysColor 'Window') }
    $check = New-Ctl 'CheckBox' @{ Text = ''; Left = 12; Top = 11; Width = 20; Height = 20; AutoCheck = $false; ThreeState = $Multi }
    $lbl = New-Ctl 'Label' @{ Text = $Name; Left = 38; Top = 8; Width = 160; Height = 20; AutoSize = $false; UseMnemonic = $false; Font = (New-UiFont 'Segoe UI' 9 $true) }
    $isNsfw = ($Kind -eq 'nsfw')
    $note = New-Ctl 'Label' @{ Text = $(if ($isNsfw) { 'NSFW only' } else { '' }); Left = 38; Top = 30; Width = 160; Height = 16; AutoSize = $false; Visible = $isNsfw }
    $countLbl = New-Ctl 'Label' @{ Text = ''; Left = 38; Top = 30; Width = 160; Height = 16; AutoSize = $false; Visible = $Multi }
    $exp = New-Ctl 'Label' @{ Text = [string][char]0x25B8; Left = 190; Top = 6; Width = 26; Height = 24; AutoSize = $false; TextAlign = 'MiddleCenter'; Visible = $Multi; Font = (New-UiFont 'Segoe UI' 11) }
    foreach ($x in $check, $lbl, $note, $countLbl, $exp) { Add-Child $tile $x }
    $tag = @{ Name = $Name; Check = $check; Card = $tile }
    foreach ($x in $tile, $check, $lbl, $note, $countLbl, $exp) { $x.Tag = $tag; Set-HandCursor $x }
    foreach ($x in $tile, $check, $lbl, $note, $countLbl) { On $x 'Click' { param($s, $e) Switch-SeriesTile $s.Tag.Name } }
    On $exp 'Click' { param($s, $e) Switch-SeriesDrawer $s.Tag.Name }
    foreach ($x in $tile, $lbl, $note, $countLbl) { On $x 'MouseEnter' { Focus-SeriesScroll } }
    On $tile 'Paint' { param($s, $e) Paint-Card $s $e }
    Enable-DoubleBuffer $tile
    @{ Tile = $tile; Check = $check; Name = $Name; Label = $lbl; Note = $note; CountLbl = $countLbl; Exp = $exp; Multi = $Multi; Expanded = $false; Drawer = $null }
}

function New-CharTile {
    # One character tile inside a drawer.
    param([string]$Serie, [string]$Char, [bool]$Checked)
    $tile = New-Ctl 'Panel' @{ Width = 150; Height = 36; BackColor = (New-SysColor 'Window') }
    $check = New-Ctl 'CheckBox' @{ Text = ''; Left = 10; Top = 8; Width = 20; Height = 20; Checked = $Checked }
    $lbl = New-Ctl 'Label' @{ Text = (Get-PrettyCharacter $Char); Left = 34; Top = 8; Width = 100; Height = 20; AutoSize = $false; UseMnemonic = $false }
    foreach ($x in $check, $lbl) { Add-Child $tile $x }
    $tag = @{ Name = $Char; Serie = $Serie; Check = $check; Card = $tile }
    foreach ($x in $tile, $check, $lbl) { $x.Tag = $tag }
    foreach ($x in $tile, $lbl) { On $x 'Click' { param($s, $e) Switch-CardCheck $s }; Set-HandCursor $x }
    On $tile 'Paint' { param($s, $e) Paint-Card $s $e }
    On $check 'CheckedChanged' { param($s, $e) Refresh-Ctl $s.Tag.Card; Set-CharState $s.Tag.Serie $s.Tag.Name ([bool]$s.Checked) }
    Enable-DoubleBuffer $tile
    Refresh-Ctl $tile
    @{ Tile = $tile; Check = $check; Name = $Char; Label = $lbl }
}

function New-SeriesDrawer {
    # The panel under a series' row with all its characters (and All / None for just this series).
    param([string]$Name, [string[]]$Chars)
    $panel = New-Ctl 'Panel' @{ BorderStyle = 'FixedSingle'; Width = 400; Height = 100; BackColor = (New-SysColor 'Control'); Visible = $false }
    $title = New-Ctl 'Label' @{ Text = "Characters in $Name"; Left = 12; Top = 14; AutoSize = $true; UseMnemonic = $false; Font = (New-UiFont 'Segoe UI' 9 $true) }
    $none = New-Ctl 'Button' @{ Text = 'None'; Width = 70; Height = 26; Top = 10 }
    $all = New-Ctl 'Button' @{ Text = 'All'; Width = 70; Height = 26; Top = 10 }
    $grid = New-Ctl 'Panel' @{ Left = 12; Top = 44; Width = 100; Height = 10 }
    foreach ($x in $title, $none, $all, $grid) { Add-Child $panel $x }
    $st = $script:Pg.series.Ctl.CharState[$Name]
    $tiles = @()
    foreach ($ch in $Chars) {
        $on = $true
        if ($st -and $st.ContainsKey($ch)) { $on = [bool]$st[$ch] }
        $t = New-CharTile $Name $ch $on
        Add-Child $grid $t.Tile
        $tiles += , $t
    }
    On $all 'Click' { param($s, $e) Set-SeriesAll $s.Tag $true }
    On $none 'Click' { param($s, $e) Set-SeriesAll $s.Tag $false }
    $all.Tag = $Name; $none.Tag = $Name
    @{ Panel = $panel; Grid = $grid; Tiles = $tiles; All = $all; None = $none }
}

function Focus-SeriesScroll { try { [void]$script:Pg.series.Ctl.Scroll.Focus() } catch { } }

function Set-CharState {
    param([string]$Serie, [string]$Char, [bool]$On)
    if ($script:SeriesUpdating) { return }
    $c = $script:Pg.series.Ctl
    if (-not $c.CharState.ContainsKey($Serie)) { $c.CharState[$Serie] = @{} }
    $c.CharState[$Serie][$Char] = $On
    Update-SeriesTileView $Serie
    Update-SeriesCount
}

function Set-SeriesAll {
    # Selects (or clears) a whole series: every character of it, or just the series when it has one character or none.
    param([string]$Name, [bool]$On)
    $c = $script:Pg.series.Ctl
    $multi = Get-SeriesMultiChars $script:Pg
    if ($multi.ContainsKey($Name)) {
        $st = @{}
        foreach ($ch in $multi[$Name]) { $st[$ch] = $On }
        $c.CharState[$Name] = $st
        $rec = $c.TileMap[$Name]
        if ($rec -and $rec.Drawer) {
            $script:SeriesUpdating = $true
            try { foreach ($t in $rec.Drawer.Tiles) { $t.Check.Checked = $On } } finally { $script:SeriesUpdating = $false }
        }
    }
    else { $c.State[$Name] = $On }
    Update-SeriesTileView $Name
    Update-SeriesCount
}

function Switch-SeriesTile {
    # A click on a series tile: everything on unless everything already is.
    param([string]$Name)
    $c = $script:Pg.series.Ctl
    $multi = Get-SeriesMultiChars $script:Pg
    if ($multi.ContainsKey($Name)) { $on = (@(Get-SeriesTicked $script:Pg $Name).Count -lt $multi[$Name].Count) }
    else { $on = -not (-not $c.State.ContainsKey($Name) -or $c.State[$Name]) }
    Set-SeriesAll $Name $on
}

function Set-AllSeriesTiles {
    param([bool]$On)
    foreach ($rec in @($script:Pg.series.Ctl.Tiles)) { Set-SeriesAll $rec.Name $On }
}

function Update-SeriesTileView {
    param([string]$Name)
    $c = $script:Pg.series.Ctl
    $rec = $c.TileMap[$Name]
    if (-not $rec) { return }
    if ($rec.Multi) {
        $total = @($c.CharCache[$Name]).Count
        $on = @(Get-SeriesTicked $script:Pg $Name).Count
        $rec.CountLbl.Text = "$on of $total characters"
        $rec.Check.CheckState = $(if ($on -eq 0) { 'Unchecked' } elseif ($on -eq $total) { 'Checked' } else { 'Indeterminate' })
    }
    else {
        $rec.Check.CheckState = $(if (-not $c.State.ContainsKey($Name) -or $c.State[$Name]) { 'Checked' } else { 'Unchecked' })
    }
    Refresh-Ctl $rec.Tile
}

function Update-SeriesCount {
    $sel = Get-SeriesSelection $script:Facts $script:Pg
    $script:Pg.series.Ctl.CountLbl.Text = "$(@($sel.Names).Count) of $($sel.Total) selected"
}

function Switch-SeriesDrawer {
    param([string]$Name)
    $c = $script:Pg.series.Ctl
    $rec = $c.TileMap[$Name]
    if (-not $rec) { return }
    $rec.Expanded = -not $rec.Expanded
    if ($rec.Expanded -and -not $rec.Drawer) {
        $multi = Get-SeriesMultiChars $script:Pg
        $rec.Drawer = New-SeriesDrawer $Name @($multi[$Name])
        Add-Child $c.Grid $rec.Drawer.Panel
    }
    if ($rec.Drawer) { $rec.Drawer.Panel.Visible = $rec.Expanded }
    $rec.Exp.Text = $(if ($rec.Expanded) { [string][char]0x25BE } else { [string][char]0x25B8 })
    Update-SeriesLayout -Force
}

function Set-TileMatrix {
    # Places tiles as a matrix in a container $Width wide and returns the height used: as many columns as fit
    # (Get-SeriesGridColumns), equal-width cells, each name wrapped inside its cell (a long name makes a taller row,
    # never a wider column or a cut-off name), every row as tall as its tallest tile. With $WithDrawers an expanded
    # series tile gets its drawer as a full-width row right under its row.
    param($Tiles, [int]$Width, [int]$MinW, [int]$Gap, [int]$TextLeft, [bool]$WithDrawers)
    $tiles = @($Tiles)
    $cols = [int](Get-SeriesGridColumns -Width $Width -Count $tiles.Count -MinTileWidth $MinW -Gap $Gap)
    $cellW = [int][Math]::Floor(($Width - $Gap * ($cols - 1)) / $cols)
    $y = 0
    for ($i = 0; $i -lt $tiles.Count; $i += $cols) {
        $row = @($tiles[$i..([Math]::Min($i + $cols, $tiles.Count) - 1)])
        $rowH = 36
        foreach ($t in $row) {
            $right = $(if ($t.Multi) { 36 } else { 12 })
            $textW = [Math]::Max(40, $cellW - $TextLeft - $right)
            $t.Label.Width = $textW
            $lh = Measure-LabelHeight $t.Label $textW
            $t.Label.Height = $lh
            $ty = 8 + $lh
            foreach ($extra in @($t.Note, $t.CountLbl)) {
                if ($extra -and $extra.Visible) { $extra.Width = $textW; $extra.Top = $ty; $ty += 16 }
            }
            $rowH = [Math]::Max($rowH, $ty + 8)
        }
        for ($k = 0; $k -lt $row.Count; $k++) {
            $row[$k].Tile.SetBounds($k * ($cellW + $Gap), $y, $cellW, $rowH)
            if ($row[$k].Exp) { $row[$k].Exp.Left = $cellW - 32 }
            Refresh-Ctl $row[$k].Tile
        }
        $y += $rowH + $Gap
        if ($WithDrawers) {
            foreach ($t in $row) {
                if ($t.Drawer -and $t.Expanded) { $y += (@(Set-DrawerLayout $t.Drawer $Width $y)[-1]) + $Gap }
            }
        }
    }
    [Math]::Max(1, $y - $Gap)
}

function Set-DrawerLayout {
    # Sizes a drawer for the width it spans and returns its height.
    param($Drawer, [int]$Width, [int]$Top)
    $inner = [Math]::Max(120, $Width - 26)
    $h = @(Set-TileMatrix $Drawer.Tiles $inner 150 8 34 $false)[-1]
    $Drawer.Grid.SetBounds(12, 46, $inner, $h)
    $total = 46 + $h + 12
    $Drawer.Panel.SetBounds(0, $Top, $Width, $total)
    $Drawer.None.Left = $Width - 12 - 70 - 2
    $Drawer.All.Left = $Drawer.None.Left - 8 - 70
    $total
}

function Update-SeriesLayout {
    # Lays the whole matrix out for the current width. Runs on every resize and whenever a drawer opens or closes.
    param([switch]$Force)
    # Resize / VisibleChanged fire while the wizard is still being built, before $script:Pg exists: nothing to lay out yet.
    if (-not $script:Pg -or -not $script:Pg.series) { return }
    $c = $script:Pg.series.Ctl
    $tiles = @($c.Tiles | Where-Object { $_ })
    if ($tiles.Count -eq 0) { return }
    $width = [Math]::Max(150, $c.Scroll.Width - (Get-ScrollBarWidth) - 6)       # independent of the scrollbar showing up
    if (-not $Force -and $width -eq $c.LastWidth) { return }
    $c.LastWidth = $width
    $c.Grid.SuspendLayout()
    $h = @(Set-TileMatrix $tiles $width 210 10 38 $true)[-1]
    $c.Grid.Width = $width
    $c.Grid.Height = $h
    $c.Grid.ResumeLayout()
}

function New-SeriesPage($facts) {
    $body = New-Ctl 'Panel' @{ Dock = 'Fill'; Padding = (New-Pad 16) }
    $c = @{ Tiles = @(); TileMap = @{}; State = @{}; CharState = @{}; CacheKey = $null; Cache = @(); CharCache = @{}; BuiltKey = $null; LastWidth = 0 }
    $c.Title = New-Ctl 'Label' @{ Text = 'Series to install (use the arrow to pick individual characters)'; Dock = 'Fill'; TextAlign = 'MiddleLeft'; Font = (New-UiFont 'Segoe UI' 9 $true) }
    $c.CountLbl = New-Ctl 'Label' @{ Text = ''; Dock = 'Right'; Width = 130; TextAlign = 'MiddleRight' }
    $c.All = New-Ctl 'Button' @{ Text = 'Select all'; Dock = 'Right'; Width = 100 }
    $c.None = New-Ctl 'Button' @{ Text = 'Select none'; Dock = 'Right'; Width = 100 }
    $c.Bar = New-Ctl 'Panel' @{ Dock = 'Top'; Height = 34 }
    foreach ($x in $c.Title, $c.CountLbl, $c.All, $c.None) { Add-Child $c.Bar $x }             # fill first, then the edges
    $c.Scroll = New-Ctl 'Panel' @{ Dock = 'Fill'; AutoScroll = $true; BackColor = (New-SysColor 'Control') }
    $c.Grid = New-Ctl 'Panel' @{ Left = 0; Top = 6; Width = 200; Height = 10 }
    Add-Child $c.Scroll $c.Grid
    foreach ($x in $c.Scroll, $c.Bar) { Add-Child $body $x }                                 # fill first, then the edge
    Enable-Focusable $c.Scroll
    foreach ($x in $c.Scroll, $c.Grid) { On $x 'MouseEnter' { Focus-SeriesScroll } }
    On $c.All 'Click' { Set-AllSeriesTiles $true }
    On $c.None 'Click' { Set-AllSeriesTiles $false }
    On $c.Scroll 'Resize' { Update-SeriesLayout }
    On $body 'VisibleChanged' { Update-SeriesLayout }
    @{ Key = 'series'; Title = 'Wallpaper series'; Subtitle = 'Choose which series (and characters) to install'; Panel = $body; Ctl = $c
        OnShow = { Show-SeriesPage }; Validate = { Test-SeriesPage }; Skip = { Test-SeriesPageSkipped } }
}

function Test-SeriesPageSkipped {
    # Nothing to choose unless more than one series is available for the ratios and NSFW choice made before.
    @(Get-SeriesCandidates $script:Facts $script:Pg).Count -le 1
}

function Show-SeriesPage {
    # Rebuilds the matrix when the ratio / NSFW choice changed since last time (earlier ticks are kept), then lays it out.
    $c = $script:Pg.series.Ctl
    $cand = @(Get-SeriesCandidates $script:Facts $script:Pg)
    if ($c.BuiltKey -ne $c.CacheKey) {
        foreach ($t in @($c.Tiles)) { if ($t.Drawer) { $t.Drawer.Panel.Dispose() }; $t.Tile.Dispose() }
        Clear-Children $c.Grid
        $multi = Get-SeriesMultiChars $script:Pg
        $list = [System.Collections.Generic.List[object]]::new()
        $c.TileMap = @{}
        foreach ($s in $cand) {
            $t = New-SeriesTile $s.Name $s.Kind ([bool]$multi.ContainsKey($s.Name))
            Add-Child $c.Grid $t.Tile
            $list.Add($t)
            $c.TileMap[$s.Name] = $t
        }
        $c.Tiles = $list.ToArray()
        $c.BuiltKey = $c.CacheKey
        foreach ($t in $c.Tiles) { Update-SeriesTileView $t.Name }
    }
    Update-SeriesLayout -Force
    Update-SeriesCount
}

function Test-SeriesPage {
    $sel = Get-SeriesSelection $script:Facts $script:Pg
    if ($sel.Needed -and @($sel.Names).Count -eq 0) { Show-Msg 'Select at least one series.' 'Information'; return $false }
    return $true
}

function New-ProgramsPage($facts) {
    $body = New-PageBody
    Add-Child $body (New-Text 'These programs are used by Wallpaper-changer. Ticked ones are installed for you (winget asks Windows for permission when needed).')
    $c = @{}
    $row = {
        param($key, $title, $detail, $found, $needsWinget, $default)
        $box = New-Ctl 'CheckBox' @{ Text = $title; AutoSize = $true; Margin = (New-Pad4 0 8 0 0) }
        $note = $detail
        if ($found) { $box.Checked = $false; $box.Enabled = $false; $note = "Already installed: $found" }
        elseif ($needsWinget -and -not $facts.Winget) { $box.Checked = $false; $box.Enabled = $false; $note = "$detail  (needs winget, which is not available)" }
        else { $box.Checked = $default }
        Add-Child $body $box
        Add-Child $body (New-Text $note $false $null 22)
        $c[$key] = $box
    }
    & $row 'Matugen' 'matugen (required for the colour theming)' 'Built from source with Rust (cargo); Rust and the Visual Studio C++ Build Tools (a few GB, Windows asks for permission) are installed first if they are missing. A few minutes.' $facts.Matugen (-not $facts.Cargo) $true
    & $row 'Ahk' 'AutoHotkey v2 (keyboard shortcuts)' 'Needed for Win+Shift+W (random wallpaper) and Win+W (picker).' $facts.Ahk $true $true
    & $row 'Python' 'Python and PyQt6 (wallpaper picker and thumbnails)' 'Python 3.13 if you have none (per user), plus a private environment with PyQt6 (about 100 MB); nothing changes in your own Python.' $facts.Python (-not $facts.PythonBase) $true
    & $row 'FilePilot' 'File Pilot (optional)' 'A fast third-party file manager (proprietary, free during its beta). Wallpaper-changer works without it.' $facts.FilePilot $true $false
    @{ Key = 'programs'; Title = 'Programs'; Subtitle = 'Tools Wallpaper-changer needs'; Panel = $body; Ctl = $c; OnShow = $null; Validate = { Test-ProgramsPage }; Skip = $null }
}

function Test-ProgramsPage {
    $c = $script:Pg.programs.Ctl
    if (-not $script:Facts.Matugen -and -not $c.Matugen.Checked) {
        if (-not (Ask-YesNo 'matugen is required for the colour theming. Without it the wallpaper still changes but your apps keep their colours. Continue without it?')) { return $false }
    }
    return $true
}

function New-ExtrasPage($facts) {
    $body = New-PageBody
    $c = @{}
    $add = {
        param($key, $title, $detail, $checked, $enabled)
        $card = New-ToggleCard $title $detail ([bool]$checked) ([bool]$enabled)
        Add-Child $body $card.Card
        $c[$key] = $card.Check
    }
    & $add 'BuildCache' 'Prepare thumbnails and accent colours now' 'One time, a few minutes for a big library; the picker then opens instantly. Only does something once wallpapers are in place.' $true $true
    & $add 'CacheWatcher' 'Keep them up to date in the background' 'A small hidden PowerShell process started at login, idle until your wallpaper folder changes.' $false $true
    & $add 'Hotkeys' 'Keyboard shortcuts at login' 'Win+Shift+W random, Win+Ctrl+Shift+W SFW, Win+Shift+Alt+W NSFW, Win+W picker (uses AutoHotkey).' $true $true
    & $add 'OpenRgbTask' 'Run OpenRGB as administrator at logon' $(if ($facts.OpenRgb) { 'One permission prompt now, so changing the wallpaper never needs one for the RGB sync.' } else { 'OpenRGB was not found, so this is not available.' }) $false ([bool]$facts.OpenRgb)
    @{ Key = 'extras'; Title = 'Extras'; Subtitle = 'Choose which optional actions should be performed'; Panel = $body; Ctl = $c; OnShow = $null; Validate = { Test-ExtrasPage }; Skip = $null }
}

function Test-ExtrasPage {
    $c = $script:Pg.extras.Ctl
    if ($c.Hotkeys.Checked -and -not $script:Facts.Ahk -and -not $script:Pg.programs.Ctl.Ahk.Checked) {
        if (-not (Ask-YesNo 'The keyboard shortcuts need AutoHotkey, which is not selected on the Programs page. Continue without shortcuts?')) { return $false }
        $c.Hotkeys.Checked = $false
    }
    return $true
}

function Get-WizardChoices {
    param($facts, $pages)
    $w = $pages.wallpapers.Ctl; $r = $pages.ratios.Ctl; $p = $pages.programs.Ctl; $x = $pages.extras.Ctl
    $sync = [bool]$w.Sync.Checked
    $sr = Get-SeriesSelection $facts $pages
    $ratios = @()
    if ($sync -and @($r.Tiles).Count -gt 0) { $ratios = @($r.Tiles | Where-Object { $_.Check.Checked } | ForEach-Object { $_.Ratio }) }
    elseif ($sync) { $ratios = @($facts.Source.Ratios) }                 # a single available ratio: nothing to pick
    @{
        InstallDir = $facts.InstallDir; ConfigExists = [bool]$facts.ConfigExists; WallpaperDir = $w.Dir.Text.Trim()
        Sync = $sync; Ratios = $ratios; Nsfw = [bool]($sync -and $r.Nsfw.Checked -and $r.NsfwCard.Visible)
        SeriesNeeded = [bool]($sync -and $sr.Needed); Series = @($sr.Names); SeriesPartial = $sr.Partial; SeriesAll = [bool]$sr.All; SeriesTotal = [int]$sr.Total
        Matugen = [bool]$p.Matugen.Checked; Ahk = [bool]$p.Ahk.Checked; Python = [bool]$p.Python.Checked; FilePilot = [bool]$p.FilePilot.Checked
        BuildCache = [bool]$x.BuildCache.Checked; CacheWatcher = [bool]$x.CacheWatcher.Checked
        Hotkeys = [bool]$x.Hotkeys.Checked; OpenRgbTask = [bool]$x.OpenRgbTask.Checked
    }
}

function New-SummaryPage {
    $body = New-PageBody
    $c = @{ Text = New-Text '' }
    Add-Child $body $c.Text
    Add-Child $body (New-Text 'Press Install to start. Windows may ask for permission a few times (winget, OpenRGB); a dialog appears here if the installer needs anything else from you.')
    @{ Key = 'summary'; Title = 'Ready to install'; Subtitle = 'Check the choices'; Panel = $body; Ctl = $c; OnShow = $null; Validate = $null; Skip = $null }
}

function New-RunPage {
    $body = New-Ctl 'Panel' @{ Dock = 'Fill'; Padding = (New-Pad 16) }
    $c = @{}
    $c.Status = New-Ctl 'Label' @{ Dock = 'Fill'; AutoSize = $false; Text = 'Starting...'; TextAlign = 'MiddleLeft' }
    $c.LogToggle = New-Ctl 'CheckBox' @{ Appearance = 'Button'; Text = 'Show log'; Dock = 'Right'; Width = 90; TextAlign = 'MiddleCenter'; Visible = $false }
    $c.Header = New-Ctl 'Panel' @{ Dock = 'Top'; Height = 30 }
    Add-Child $c.Header $c.Status
    Add-Child $c.Header $c.LogToggle                                          # fill first, then the edge
    $c.Bar = New-Ctl 'ProgressBar' @{ Dock = 'Top'; Style = 'Marquee'; Height = 18 }
    $c.Live = New-Ctl 'Label' @{ Dock = 'Bottom'; AutoSize = $false; Height = 22; Font = (New-UiFont 'Consolas' 9) }
    $c.Log = New-Ctl 'TextBox' @{ Dock = 'Fill'; Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; Font = (New-UiFont 'Consolas' 9); BackColor = (New-SysColor 'Window') }
    $c.Summary = New-Ctl 'FlowLayoutPanel' @{ Dock = 'Fill'; FlowDirection = 'TopDown'; WrapContents = $false; AutoScroll = $true; Padding = (New-Pad 12); BackColor = (New-SysColor 'Window'); BorderStyle = 'FixedSingle'; Visible = $false }
    foreach ($x in $c.Log, $c.Summary, $c.Live, $c.Bar, $c.Header) { Add-Child $body $x }       # dock order: fill first, then the edges
    On $c.LogToggle 'CheckedChanged' { Switch-RunView }
    @{ Key = 'run'; Title = 'Installing'; Subtitle = 'This can take a while'; Panel = $body; Ctl = $c; OnShow = $null; Validate = $null; Skip = $null }
}

function Switch-RunView {
    # After the run: summary card by default, the raw log on demand.
    $c = $script:Pg.run.Ctl
    $showLog = [bool]$c.LogToggle.Checked
    $c.Log.Visible = $showLog
    $c.Summary.Visible = -not $showLog
    $c.LogToggle.Text = $(if ($showLog) { 'Hide log' } else { 'Show log' })
}

function New-CodeBlock {
    param([string]$Text)
    $lines = @($Text -split "`r?`n").Count
    New-Ctl 'TextBox' @{ Text = $Text; Multiline = $true; ReadOnly = $true; WordWrap = $true; ScrollBars = 'None'; BorderStyle = 'FixedSingle'
        Font = (New-UiFont 'Consolas' 9); BackColor = (New-SysColor 'ControlLight'); Width = ($script:WrapWidth - 30); Height = (18 * $lines + 10); Margin = (New-Pad4 0 0 0 10) }
}

function Get-CompletionContent {
    # What to tell the user when the run ends. Pure function (testable): returns @{ Kind = 'heading'|'text'|'code'; Text }.
    param([hashtable]$Choices, $Facts, [int]$ExitCode, [string[]]$LogLines)
    $items = [System.Collections.Generic.List[object]]::new()
    $add = { param($kind, $text) $items.Add(@{ Kind = $kind; Text = $text }) }
    if ($ExitCode -ne 0) {
        & $add 'heading' "The installer stopped (exit code $ExitCode)"
        & $add 'text' 'Running the wizard again is safe: it updates what is already installed and keeps your settings. Click Show log for the full output; the last lines were:'
        & $add 'code' ((@($LogLines | Where-Object { $_ -and $_.Trim() }) | Select-Object -Last 15) -join "`r`n")
        return $items.ToArray()
    }
    $dir = $Choices.InstallDir
    & $add 'heading' 'Installation complete!'
    & $add 'text' "Wallpaper-changer is installed in $dir."
    if ($Choices.Hotkeys) {
        & $add 'heading' 'Keyboard shortcuts'
        $keys = @('Win+Shift+W          random wallpaper', 'Win+Ctrl+Shift+W     random SFW wallpaper')
        if ($Choices.Nsfw) { $keys += 'Win+Shift+Alt+W      random NSFW wallpaper' }
        $keys += 'Win+W                wallpaper picker'
        & $add 'code' ($keys -join "`r`n")
    }
    else {
        & $add 'heading' 'Changing the wallpaper'
        & $add 'text' 'Run this to pick a random wallpaper:'
        & $add 'code' "pwsh -File `"$dir\setRandomWallpaper-WE.ps1`""
    }
    if (-not $Facts.WallpaperEngine) {
        & $add 'heading' 'Wallpaper Engine'
        & $add 'text' 'Wallpaper Engine was not found. It is what draws the wallpaper: install it from Steam and start it once.'
    }
    $ownSource = $Choices.Sync -and -not $Facts.Source.UsingDefault
    if (-not $ownSource) {
        & $add 'heading' 'Adding wallpapers'
        & $add 'text' "Put your wallpapers in $($Choices.WallpaperDir), one folder per aspect ratio (16-9, 21-9, ...) with a folder per series inside."
        if ($Choices.CacheWatcher) { & $add 'text' 'The background watcher refreshes thumbnails and accent colours automatically.' }
        else {
            & $add 'text' 'To refresh thumbnails and accent colours after adding wallpapers, run:'
            & $add 'code' "pwsh -File `"$dir\Build-WallpaperCache.ps1`""
        }
    }
    & $add 'heading' 'Updating later'
    & $add 'text' 'Run Install-Windows-GUI.cmd again. It updates the scripts and keeps your settings and caches.'
    return $items.ToArray()
}

function Show-Completion {
    param($W, [int]$ExitCode)
    $c = $W.Pages.run.Ctl
    $items = Get-CompletionContent (Get-WizardChoices $W.Facts $W.Pages) $W.Facts $ExitCode @($W.LogLines)
    Clear-Children $c.Summary
    foreach ($it in $items) {
        switch ($it.Kind) {
            'heading' { Add-Child $c.Summary (New-Text $it.Text $true) }
            'code' { Add-Child $c.Summary (New-CodeBlock $it.Text) }
            default { Add-Child $c.Summary (New-Text $it.Text) }
        }
    }
    $c.LogToggle.Checked = $false
    $c.LogToggle.Visible = $true
    $c.Log.Visible = $false
    $c.Summary.Visible = $true
}

function Start-InstallRun {
    # Starts the installer for the current choices and wires the pump. Returns the runner.
    param($W)
    $pwsh = Find-Pwsh
    $choices = Get-WizardChoices $W.Facts $W.Pages
    $plan = Get-InstallPlan $choices
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:InstallerScript) + @($plan.Args)
    $envVars = @{}
    foreach ($k in $plan.Env.Keys) { $envVars["WC_ANSWER_$k"] = $plan.Env[$k] }      # the names Confirm-Choice reads
    $runner = [StepRunner]::new()
    $runner.Start($pwsh, (ConvertTo-ArgumentString $argList), $script:Repo, $envVars)
    $W.Runner = $runner
    $W.Run = @{ Done = $false; ExitCode = $null }
    $W.LogLines = [System.Collections.Generic.List[string]]::new()
    $W.Timer = New-PumpTimer 120 { Step-InstallRun $script:W }
    $W.Timer.Start()
    $runner
}

function Step-InstallRun {
    param($W)
    $r = $W.Runner
    $c = $W.Pages.run.Ctl
    $W.Timer.Stop()
    try {
        $o = $r.Pump()
        Add-LogLines $c.Log $o.Lines
        foreach ($l in @($o.Lines)) { [void]$W.LogLines.Add([string]$l) }
        $c.Live.Text = $o.Live
        if ($o.Live -match '(\d{1,3})\s?%') { $c.Bar.Style = 'Continuous'; $c.Bar.Value = [Math]::Min(100, [int]$Matches[1]) }
        elseif (@($o.Lines).Count -gt 0) { $c.Bar.Style = 'Marquee' }
        $last = if ($o.Live.Trim()) { $o.Live.Trim() } elseif (@($o.Lines).Count -gt 0) { ([string]$o.Lines[-1]).Trim() } else { '' }
        if ($last -and $last -notmatch '[\u2588\u2591\u2592\u2593]') { $c.Status.Text = $last.Substring(0, [Math]::Min(110, $last.Length)) }
        if ($o.Prompt) {
            $reply = switch ($o.Prompt.Kind) {
                'yesno' { if (Ask-YesNo $o.Prompt.Text) { 'y' } else { 'n' } }
                'password' { Ask-Text $o.Prompt.Text $true }
                default { Ask-Text $o.Prompt.Text $false }
            }
            if ($null -eq $reply) { $r.Cancel() } else { $r.Send([string]$reply) }
        }
        if ($null -ne $o.Exit) { Complete-InstallRun $W $o.Exit; return }
    }
    catch { Add-LogLines $c.Log @("[wizard error] $($_.Exception.Message)") }
    $W.Timer.Start()
}

function Complete-InstallRun {
    param($W, [int]$ExitCode)
    $c = $W.Pages.run.Ctl
    $W.Run.Done = $true
    $W.Run.ExitCode = $ExitCode
    $c.Bar.Style = 'Continuous'
    $c.Bar.Value = $(if ($ExitCode -eq 0) { 100 } else { 0 })
    $c.Live.Text = ''
    $c.Status.Text = $(if ($ExitCode -eq 0) { 'Done.' } else { "The installer stopped with exit code $ExitCode - click Show log for the details." })
    $W.Title.Text = $(if ($ExitCode -eq 0) { 'Finished' } else { 'Something went wrong' })
    Show-Completion $W $ExitCode
    Update-WizardButtons $W
}

function Get-PageSkipped {
    param($W, [string]$Key)
    $skip = $W.Pages[$Key].Skip
    [bool]($skip -and (& $skip))
}

function Get-NavIndex {
    # Index of the next (Step=1) or previous (Step=-1) page that is not skipped; out of range when there is none.
    param($W, [int]$From, [int]$Step)
    $i = $From + $Step
    while ($i -ge 0 -and $i -lt $W.Order.Count -and (Get-PageSkipped $W $W.Order[$i])) { $i += $Step }
    $i
}

function Update-WizardButtons {
    param($W)
    $key = $W.Order[$W.Index]
    $running = ($key -eq 'run') -and $W.Run -and -not $W.Run.Done
    $W.Back.Enabled = ((Get-NavIndex $W $W.Index -1) -ge 0) -and ($key -ne 'run')
    $W.Cancel.Enabled = -not ($W.Run -and $W.Run.Done)
    $W.Next.Enabled = -not $running
    $W.Next.Text = switch ($key) { 'summary' { 'Install' } 'run' { 'Finish' } default { 'Next >' } }
}

function Show-WizardPage {
    param($W, [int]$Index)
    $W.Index = $Index
    foreach ($k in $W.Order) { $W.Pages[$k].Panel.Visible = ($k -eq $W.Order[$Index]) }
    $page = $W.Pages[$W.Order[$Index]]
    $W.Title.Text = $page.Title
    $W.Subtitle.Text = $page.Subtitle
    if ($page.OnShow) { & $page.OnShow }
    if ($page.Key -eq 'summary') {
        $plan = Get-InstallPlan (Get-WizardChoices $W.Facts $W.Pages)
        $page.Ctl.Text.Text = "The installer will do this:`r`n`r`n" + ($plan.Summary -join "`r`n")
    }
    if ($page.Key -eq 'run') { [void](Start-InstallRun $W) }
    Update-WizardButtons $W
}

function Invoke-WizardNext {
    param($W)
    $key = $W.Order[$W.Index]
    if ($key -eq 'run') { Close-Wizard $W; return }                      # Finish
    $v = $W.Pages[$key].Validate
    if ($v -and -not (& $v)) { return }
    Show-WizardPage $W (Get-NavIndex $W $W.Index 1)
}

function Invoke-WizardBack {
    param($W)
    $i = Get-NavIndex $W $W.Index -1
    if ($i -ge 0) { Show-WizardPage $W $i }
}

function Close-Wizard { param($W) Close-Form $W.Form }

function Invoke-WizardCancel {
    param($W)
    $running = $W.Runner -and $W.Run -and -not $W.Run.Done
    if ($running) {
        if (-not (Ask-YesNo 'Stop the installation?')) { return }
        $W.Runner.Cancel()
        return                                                           # the pump reports the exit and the page updates
    }
    Close-Form $W.Form
}

function New-Wizard {
    param($Facts)
    $script:Facts = $Facts
    $pages = [ordered]@{}
    $pages.welcome = New-WelcomePage $Facts
    $pages.wallpapers = New-WallpapersPage $Facts
    $pages.ratios = New-RatiosPage $Facts
    $pages.series = New-SeriesPage $Facts
    $pages.programs = New-ProgramsPage $Facts
    $pages.extras = New-ExtrasPage $Facts
    $pages.summary = New-SummaryPage
    $pages.run = New-RunPage

    $form = New-Ctl 'Form' @{ Text = $script:WindowTitle; ClientSize = (New-Size 780 580); StartPosition = 'CenterScreen'; FormBorderStyle = 'Sizable'; MaximizeBox = $true; MinimumSize = (New-Size 560 480); Font = (New-UiFont 'Segoe UI' 9) }
    $title = New-Ctl 'Label' @{ Text = ''; AutoSize = $true; Location = (New-Point 16 12); Font = (New-UiFont 'Segoe UI' 13 $true) }
    $subtitle = New-Ctl 'Label' @{ Text = ''; AutoSize = $true; Location = (New-Point 18 40) }
    $header = New-Ctl 'Panel' @{ Dock = 'Top'; Height = 68; BackColor = (New-Rgb 255 255 255) }
    Add-Child $header $title
    Add-Child $header $subtitle
    $back = New-Ctl 'Button' @{ Text = '< Back'; Width = 90; Height = 28 }
    $next = New-Ctl 'Button' @{ Text = 'Next >'; Width = 90; Height = 28 }
    $cancel = New-Ctl 'Button' @{ Text = 'Cancel'; Width = 90; Height = 28 }
    $footer = New-Ctl 'FlowLayoutPanel' @{ Dock = 'Bottom'; Height = 50; FlowDirection = 'RightToLeft'; Padding = (New-Pad 10) }
    foreach ($b in $cancel, $next, $back) { Add-Child $footer $b }       # right to left: Cancel, Next, Back
    $pageHost = New-Ctl 'Panel' @{ Dock = 'Fill' }
    foreach ($k in $pages.Keys) { $pages[$k].Panel.Visible = $false; Add-Child $pageHost $pages[$k].Panel }
    foreach ($x in $pageHost, $header, $footer) { Add-Child $form $x }       # dock order: fill first, then the edges

    $W = @{ Form = $form; Pages = $pages; Order = @($pages.Keys); Index = 0; Facts = $Facts; Title = $title; Subtitle = $subtitle
        Back = $back; Next = $next; Cancel = $cancel; Runner = $null; Run = $null; Timer = $null; LogLines = $null }
    $script:W = $W
    $script:Pg = $pages
    On $back 'Click' { Invoke-WizardBack $script:W }
    On $next 'Click' { try { Invoke-WizardNext $script:W } catch { Show-Msg "Something went wrong: $($_.Exception.Message)" 'Error' } }
    On $cancel 'Click' { Invoke-WizardCancel $script:W }
    On $form 'FormClosing' ({
            param($sender, $e)
            $w = $script:W
            if ($w.Runner -and $w.Run -and -not $w.Run.Done) {
                if (-not (Ask-YesNo 'The installation is still running. Stop it and close?')) { $e.Cancel = $true; return }
                $w.Runner.Cancel()
            }
            if ($w.Timer) { $w.Timer.Stop() }
        })
    Show-WizardPage $W 0
    $W
}

function Hide-ConsoleIfAlone {
    # Started by double-click, the console window is the only thing attached to it: hide it. From a terminal, leave it.
    try {
        if (-not ('Wc.GuiCon' -as [type])) {
            Add-Type -Namespace Wc -Name GuiCon -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow(); [System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern uint GetConsoleProcessList(uint[] ids, uint count); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int cmd);'
        }
        $h = [Wc.GuiCon]::GetConsoleWindow()
        if ($h -ne [System.IntPtr]::Zero) {
            $ids = [uint32[]]::new(4)
            if ([Wc.GuiCon]::GetConsoleProcessList($ids, 4) -le 1) { [void][Wc.GuiCon]::ShowWindow($h, 0) }
        }
    }
    catch { }
}

function Start-Wizard {
    Hide-ConsoleIfAlone
    try {
        Initialize-UiFacade
        $splash = Show-Splash 'Checking your system...'
        try { $facts = Get-WizardFacts } finally { Close-Splash $splash }
        $w = New-Wizard $facts
    }
    catch { Show-FatalError $_; exit 1 }
    Show-Form $w.Form
    if ($w.Run -and $w.Run.Done -and $w.Run.ExitCode -ne 0) { exit $w.Run.ExitCode }
}

if (-not $NoUi) { Start-Wizard }