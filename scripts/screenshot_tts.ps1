<#
.SYNOPSIS
    Capture the live Tabletop Simulator window to a PNG so visual correctness can be
    verified without asking the user to take a screenshot.

.DESCRIPTION
    Brings the TTS window to the foreground, reads its rect, copies that region of the
    screen into a bitmap, optionally crops and downscales, and writes a PNG.

    Exists because the Chrome browser plugin only reaches browser tabs; TTS is a native
    Windows app. Actuation was never the gap -- scripts/tts_test_bridge.py already calls
    the exact handler a button calls -- so this closes the perception half.

.PARAMETER Out
    Output PNG path. Defaults to a timestamped file in the session scratchpad if set,
    otherwise the repo's .screenshots/ directory (untracked).

.PARAMETER Crop
    "x,y,w,h" in window-relative pixels. Capture only this region. A full 1920x1080
    window is ~3 MB; the HUD prompt panel is a fraction of that. Prefer cropping.

.PARAMETER Scale
    Downscale factor, e.g. 0.5. Applied after cropping. Default 1.0.

.PARAMETER NoActivate
    Skip bringing TTS to the foreground. Use when the user is typing and you do not want
    to steal focus -- but note the capture is then whatever is actually on screen.

.EXAMPLE
    powershell -File scripts/screenshot_tts.ps1 -Out shot.png
.EXAMPLE
    powershell -File scripts/screenshot_tts.ps1 -Crop "1180,80,740,200" -Out prompt.png
.EXAMPLE
    powershell -File scripts/screenshot_tts.ps1 -Scale 0.5 -Out board.png
#>
[CmdletBinding()]
param(
    [string]$Out = "",
    [string]$Crop = "",
    [double]$Scale = 1.0,
    [switch]$NoActivate
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

if (-not ([System.Management.Automation.PSTypeName]'TtsShot').Type) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
public class TtsShot {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr hWnd, bool fAltTab);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, IntPtr pid);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
  [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint act, uint param, IntPtr pv, uint ini);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  public struct RECT { public int Left, Top, Right, Bottom; }

  const uint SPI_SETFOREGROUNDLOCKTIMEOUT = 0x2001;
  const uint SPIF_SENDCHANGE = 0x02;

  // Windows refuses SetForegroundWindow from a process that does not already
  // hold focus -- it returns false and does NOTHING, which is how a naive
  // capture silently photographs the wrong window.
  //
  // Two documented ways through, applied together because either alone can miss:
  //   1. Zero the foreground lock timeout, so the shell stops arbitrating.
  //   2. AttachThreadInput to the CURRENT foreground window's thread, which
  //      makes us share its input queue -- Windows then treats our request as
  //      coming from the focused thread and honours it.
  // SwitchToThisWindow is the belt to that brace (undocumented but stable, and
  // it is what Alt-Tab itself uses).
  public static bool Force(IntPtr hWnd) {
    if (GetForegroundWindow() == hWnd) return true;

    SystemParametersInfo(SPI_SETFOREGROUNDLOCKTIMEOUT, 0, IntPtr.Zero, SPIF_SENDCHANGE);

    IntPtr fg = GetForegroundWindow();
    uint fgThread = GetWindowThreadProcessId(fg, IntPtr.Zero);
    uint myThread = GetCurrentThreadId();
    bool attached = false;
    if (fgThread != 0 && fgThread != myThread) {
      attached = AttachThreadInput(myThread, fgThread, true);
    }

    ShowWindow(hWnd, 9);            // SW_RESTORE -- un-minimise, else we capture black
    BringWindowToTop(hWnd);
    SetForegroundWindow(hWnd);
    SwitchToThisWindow(hWnd, true);

    if (attached) AttachThreadInput(myThread, fgThread, false);
    return GetForegroundWindow() == hWnd;
  }
}
"@
}

$proc = Get-Process | Where-Object { $_.MainWindowTitle -eq "Tabletop Simulator" } | Select-Object -First 1
if ($null -eq $proc) {
    Write-Error "Tabletop Simulator is not running (no window titled 'Tabletop Simulator')."
}
$hwnd = $proc.MainWindowHandle

if (-not $NoActivate) {
    # Raising a window from a background process is unreliable on Windows, and the
    # failure is SILENT: SetForegroundWindow returns false and the capture then
    # grabs whatever was already on top. That is worse than no screenshot -- it is
    # a confident wrong answer. So: try, VERIFY, escalate, and refuse to capture
    # the wrong window.
    $ok = $false
    foreach ($attempt in 1..3) {
        [void][TtsShot]::Force($hwnd)
        if ($attempt -ge 2) {
            try { (New-Object -ComObject WScript.Shell).AppActivate($proc.Id) | Out-Null } catch {}
        }
        # The window needs a beat to actually paint after being raised.
        Start-Sleep -Milliseconds 900
        if ([TtsShot]::GetForegroundWindow() -eq $hwnd) { $ok = $true; break }
    }
    if (-not $ok) {
        Write-Error ("Could not bring Tabletop Simulator to the foreground after 3 attempts. " +
            "Refusing to capture, because the image would be of the wrong window. " +
            "Click the TTS window once and re-run, or pass -NoActivate if it is already visible.")
    }
}

$r = New-Object TtsShot+RECT
[void][TtsShot]::GetWindowRect($hwnd, [ref]$r)
$winW = $r.Right - $r.Left
$winH = $r.Bottom - $r.Top

$srcX = $r.Left; $srcY = $r.Top; $w = $winW; $h = $winH
if ($Crop -ne "") {
    $parts = $Crop -split ","
    if ($parts.Count -ne 4) { Write-Error "-Crop must be 'x,y,w,h'" }
    $srcX = $r.Left + [int]$parts[0]
    $srcY = $r.Top + [int]$parts[1]
    $w = [int]$parts[2]
    $h = [int]$parts[3]
}

$bmp = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($srcX, $srcY, 0, 0, (New-Object System.Drawing.Size $w, $h))
$g.Dispose()

if ($Scale -ne 1.0) {
    $sw = [int]($w * $Scale); $sh = [int]($h * $Scale)
    $scaled = New-Object System.Drawing.Bitmap $sw, $sh
    $sg = [System.Drawing.Graphics]::FromImage($scaled)
    $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $sg.DrawImage($bmp, 0, 0, $sw, $sh)
    $sg.Dispose(); $bmp.Dispose()
    $bmp = $scaled
    $w = $sw; $h = $sh
}

if ($Out -eq "") {
    $dir = Join-Path $PSScriptRoot "..\.screenshots"
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $Out = Join-Path $dir ("tts_" + (Get-Date -Format "HHmmss") + ".png")
}
$parent = Split-Path -Parent $Out
if ($parent -ne "" -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent | Out-Null }

$bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()

$bytes = (Get-Item $Out).Length
"window ${winW}x${winH}  captured ${w}x${h}  ${bytes} bytes"
"$Out"
