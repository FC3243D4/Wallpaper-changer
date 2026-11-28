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
if (-not $NoUi -and -not $IsWindows) { throw 'This installer is for Windows. Use Install-Linux-GUI.py on Linux.' }
$script:IsWin = [bool]$IsWindows
$script:DefaultInstallDir = Join-Path $env:LOCALAPPDATA 'WallpaperChanger'
$env:WALLPAPERCHANGER_HOME = $script:DefaultInstallDir      # so the modules read the real config of an existing install
foreach ($m in 'WallpaperChanger.Common', 'Matugen', 'Dependencies', 'InstallerUi', 'Monitors') {
    Import-Module (Join-Path (Join-Path (Join-Path $script:Repo 'scripts-windows') 'lib') "$m.psm1") -Force -DisableNameChecking
}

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
    }
    else { $a += '-SkipWallpapers' }
    if (-not $c.Hotkeys) { $a += '-NoStartup' }
    if ($c.OpenRgbTask) { $a += '-RegisterOpenRgbServer' }

    $answers = [ordered]@{
        SYNC_WALLPAPERS = & $yn $c.Sync
        NSFW            = & $yn ($c.Sync -and $c.Nsfw)
        MATUGEN         = & $yn $c.Matugen
        RUST            = & $yn $c.Matugen          # only asked when cargo is missing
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
        $s += '  WARNING: files in those ratio folders that are not in the repo will be deleted (nsfw-* files never)'
        if ($c.Nsfw) { $s += '- NSFW wallpapers are added too' }
    }
    $progs = @()
    if ($c.Matugen) { $progs += 'matugen (and Rust if needed)' }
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
    @{ Key = 'welcome'; Title = 'Welcome'; Subtitle = 'Install or update Wallpaper-changer'; Panel = $body; Ctl = @{}; OnShow = $null; Validate = $null }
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
    $c.RatiosTitle = New-Text 'Aspect ratios to install:' $true
    $c.Detected = New-Text ''
    $c.Ratios = New-Ctl 'CheckedListBox' @{ CheckOnClick = $true; Width = 300; Height = 100 }
    $c.Nsfw = New-Ctl 'CheckBox' @{ Text = 'Also copy the NSFW wallpapers (files named nsfw-*)'; AutoSize = $true; Margin = (New-Pad4 0 8 0 2) }
    $c.Warn = New-Text 'Careful: wallpapers in the chosen ratio folders that are not in the repo are DELETED (files named nsfw-* never are). Pick "leave alone" if your folder is your own library.' $true (New-Rgb 192 57 43)
    foreach ($x in $c.RatiosTitle, $c.Detected, $c.Ratios, $c.Nsfw, $c.Warn) { Add-Child $body $x }
    # handlers are plain script blocks calling named functions that read $script:Pg / $script:Facts
    On $c.Sync 'CheckedChanged' { Update-WallpapersPage }
    On $c.Browse 'Click' { Select-WallpaperFolder }
    @{ Key = 'wallpapers'; Title = 'Wallpapers'; Subtitle = 'Where the wallpapers come from and which ones to copy'; Panel = $body; Ctl = $c
        OnShow = { Show-WallpapersPage }; Validate = { Test-WallpapersPage } }
}

function Update-WallpapersPage {
    $c = $script:Pg.wallpapers.Ctl
    $on = [bool]$c.Sync.Checked
    $c.Ratios.Enabled = $on
    $c.Nsfw.Enabled = $on -and [bool]$script:Facts.Source.HasNsfw
    $c.Warn.Visible = $on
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
        $sugg = Get-SuggestedAspectRatios -Available $src.Ratios -Previous $facts.PreviousRatios
        $pre = if (@($sugg.Suggested).Count -gt 0) { @($sugg.Suggested) } else { @($src.Ratios) }
        foreach ($r in $src.Ratios) { Add-ListItem $c.Ratios $r ($pre -contains $r) }
        if (@($sugg.Detected).Count -gt 0) { $c.Detected.Text = 'Connected displays: ' + (@($sugg.Detected) -join ', ') + ' (these ratios are pre-ticked)' }
        $c.Nsfw.Visible = [bool]$src.HasNsfw
        $c.Skip.Checked = [bool]$facts.HasLibrary         # an existing library is never the default target of a deleting sync
        $c.Sync.Checked = -not [bool]$facts.HasLibrary
    }
    else {
        $c.Info.Text = 'No usable wallpaper source was found next to this installer (expected wallpapers\sfw\<aspect-ratio>\...), so nothing can be copied. Put your wallpapers directly into the folder below, in one folder per aspect ratio (16-9, 21-9, ...).'
        $c.Sync.Enabled = $false
        $c.Skip.Checked = $true
        foreach ($x in $c.RatiosTitle, $c.Detected, $c.Ratios, $c.Nsfw) { $x.Visible = $false }
    }
    Update-WallpapersPage
}

function Test-WallpapersPage {
    $c = $script:Pg.wallpapers.Ctl
    if ($c.Sync.Checked -and @(Get-CheckedTexts $c.Ratios).Count -eq 0) { Show-Msg 'Tick at least one aspect ratio.' 'Information'; return $false }
    if (-not $c.Dir.Text.Trim()) { Show-Msg 'Choose a wallpaper folder.' 'Information'; return $false }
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
    & $row 'Matugen' 'matugen (required for the colour theming)' 'Built from source with Rust (cargo); Rust is installed first if it is missing. A few minutes, and the Rust installer may offer the Visual Studio C++ Build Tools.' $facts.Matugen (-not $facts.Cargo) $true
    & $row 'Ahk' 'AutoHotkey v2 (keyboard shortcuts)' 'Needed for Win+Shift+W (random wallpaper) and Win+W (picker).' $facts.Ahk $true $true
    & $row 'Python' 'Python and PyQt6 (wallpaper picker and thumbnails)' 'Python 3.13 if you have none (per user), plus a private environment with PyQt6 (about 100 MB); nothing changes in your own Python.' $facts.Python (-not $facts.PythonBase) $true
    & $row 'FilePilot' 'File Pilot (optional)' 'A fast third-party file manager (proprietary, free during its beta). Wallpaper-changer works without it.' $facts.FilePilot $true $false
    @{ Key = 'programs'; Title = 'Programs'; Subtitle = 'Tools Wallpaper-changer needs'; Panel = $body; Ctl = $c; OnShow = $null; Validate = { Test-ProgramsPage } }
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
        param($key, $text, $detail, $checked, $enabled)
        $box = New-Ctl 'CheckBox' @{ Text = $text; AutoSize = $true; Checked = [bool]$checked; Enabled = [bool]$enabled; Margin = (New-Pad4 0 10 0 0) }
        Add-Child $body $box
        Add-Child $body (New-Text $detail $false $null 22)
        $c[$key] = $box
    }
    & $add 'BuildCache' 'Prepare thumbnails and accent colours now' 'One time, a few minutes for a big library; the picker then opens instantly. Only does something once wallpapers are in place.' $true $true
    & $add 'CacheWatcher' 'Keep them up to date in the background' 'A small hidden PowerShell process started at login, idle until your wallpaper folder changes.' $false $true
    & $add 'Hotkeys' 'Keyboard shortcuts at login' 'Win+Shift+W random, Win+Ctrl+Shift+W SFW, Win+Shift+Alt+W NSFW, Win+W picker (uses AutoHotkey).' $true $true
    & $add 'OpenRgbTask' 'Run OpenRGB as administrator at logon (one permission prompt)' $(if ($facts.OpenRgb) { 'So changing the wallpaper never needs a permission prompt for the RGB sync.' } else { 'OpenRGB was not found, so this is not available.' }) $false ([bool]$facts.OpenRgb)
    @{ Key = 'extras'; Title = 'Extras'; Subtitle = 'Optional extras'; Panel = $body; Ctl = $c; OnShow = $null; Validate = { Test-ExtrasPage } }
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
    $w = $pages.wallpapers.Ctl; $p = $pages.programs.Ctl; $x = $pages.extras.Ctl
    @{
        InstallDir = $facts.InstallDir; ConfigExists = [bool]$facts.ConfigExists; WallpaperDir = $w.Dir.Text.Trim()
        Sync = [bool]$w.Sync.Checked; Ratios = @(Get-CheckedTexts $w.Ratios); Nsfw = [bool]($w.Nsfw.Checked -and $w.Nsfw.Visible)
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
    @{ Key = 'summary'; Title = 'Ready to install'; Subtitle = 'Check the choices'; Panel = $body; Ctl = $c; OnShow = $null; Validate = $null }
}

function New-RunPage {
    $body = New-Ctl 'Panel' @{ Dock = 'Fill'; Padding = (New-Pad 16) }
    $c = @{}
    $c.Status = New-Ctl 'Label' @{ Dock = 'Top'; AutoSize = $false; Height = 24; Text = 'Starting...' }
    $c.Bar = New-Ctl 'ProgressBar' @{ Dock = 'Top'; Style = 'Marquee'; Height = 18 }
    $c.Live = New-Ctl 'Label' @{ Dock = 'Bottom'; AutoSize = $false; Height = 22; Font = (New-UiFont 'Consolas' 9) }
    $c.Log = New-Ctl 'TextBox' @{ Dock = 'Fill'; Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; Font = (New-UiFont 'Consolas' 9); BackColor = (New-Rgb 255 255 255) }
    foreach ($x in $c.Log, $c.Live, $c.Bar, $c.Status) { Add-Child $body $x }       # dock order: fill first, then the edges
    @{ Key = 'run'; Title = 'Installing'; Subtitle = 'This can take a while'; Panel = $body; Ctl = $c; OnShow = $null; Validate = $null }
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
    $c.Status.Text = $(if ($ExitCode -eq 0) { 'Done. Wallpaper-changer is installed.' } else { "The installer stopped with exit code $ExitCode - see the log above." })
    $W.Title.Text = $(if ($ExitCode -eq 0) { 'Finished' } else { 'Something went wrong' })
    Update-WizardButtons $W
}

function Update-WizardButtons {
    param($W)
    $i = $W.Index
    $last = $W.Order.Count - 1
    $running = ($i -eq $last) -and $W.Run -and -not $W.Run.Done
    $W.Back.Enabled = ($i -gt 0) -and ($i -lt $last)
    $W.Cancel.Enabled = -not ($W.Run -and $W.Run.Done)
    $W.Next.Enabled = -not $running
    $W.Next.Text = switch ($i) { ($last - 1) { 'Install' } $last { 'Finish' } default { 'Next >' } }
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
    Show-WizardPage $W ($W.Index + 1)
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
    $pages.programs = New-ProgramsPage $Facts
    $pages.extras = New-ExtrasPage $Facts
    $pages.summary = New-SummaryPage
    $pages.run = New-RunPage

    $form = New-Ctl 'Form' @{ Text = $script:WindowTitle; ClientSize = (New-Size 780 580); StartPosition = 'CenterScreen'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; Font = (New-UiFont 'Segoe UI' 9) }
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
        Back = $back; Next = $next; Cancel = $cancel; Runner = $null; Run = $null; Timer = $null }
    $script:W = $W
    $script:Pg = $pages
    On $back 'Click' { Show-WizardPage $script:W ($script:W.Index - 1) }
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
    Initialize-UiFacade
    $splash = Show-Splash 'Checking your system...'
    try { $facts = Get-WizardFacts } finally { Close-Splash $splash }
    $w = New-Wizard $facts
    Show-Form $w.Form
    if ($w.Run -and $w.Run.Done -and $w.Run.ExitCode -ne 0) { exit $w.Run.ExitCode }
}

if (-not $NoUi) { Start-Wizard }
