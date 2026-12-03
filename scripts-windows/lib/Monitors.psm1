#Requires -Version 7.0
# Monitors.psm1 (Windows only) - monitor list with real pixel sizes.

Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'WallpaperChanger.Common.psm1') -DisableNameChecking     # Get-AspectFolder

function Get-WcMonitors {
    # pwsh.exe is not DPI-aware, so on a scaled display System.Windows.Forms
    # would report the *scaled* size (a 4K screen at 150% looks like 2560x1440)
    # and the wrong aspect folder could be picked. Opting the process in first
    # makes Screen.Bounds return physical pixels.
    Add-Type -AssemblyName System.Windows.Forms
    if (-not ('Wc.Dpi' -as [type])) {
        Add-Type -Namespace Wc -Name Dpi -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
    }
    [void][Wc.Dpi]::SetProcessDPIAware()
    $i = 0
    foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
        [pscustomobject]@{ Index = $i++; Width = $s.Bounds.Width; Height = $s.Bounds.Height; Primary = $s.Primary; Name = $s.DeviceName }
    }
}

function Get-SuggestedAspectRatios {
    # Which of the available aspect-ratio folders to pre-tick: the ones matching the connected monitors,
    # plus the previous choice. Used by install-Windows.ps1 and Install-Windows-GUI.ps1.
    # Returns Suggested (folder names), Connected (only the ratios that came from a detected monitor) and
    # Detected (human-readable "3440x1440 -> 21-9" lines).
    param([Parameter(Mandatory)][string[]]$Available, [string[]]$Previous = @())
    $suggested = @($Previous | Where-Object { $_ })
    $detected = @(); $connected = @()
    try {
        foreach ($m in (Get-WcMonitors)) {
            $r = Get-AspectFolder -Width $m.Width -Height $m.Height -Folders $Available
            if ($r) { $suggested += $r; $connected += $r; $detected += ('{0}x{1} -> {2}' -f $m.Width, $m.Height, $r) }
        }
    }
    catch { }                                    # no monitor info: previous choice / all
    [pscustomobject]@{ Suggested = @($suggested | Select-Object -Unique); Connected = @($connected | Select-Object -Unique); Detected = $detected }
}

Export-ModuleMember -Function *-*
