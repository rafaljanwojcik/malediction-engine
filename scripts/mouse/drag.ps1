param([int]$X1, [int]$Y1, [int]$X2, [int]$Y2, [int]$HoldMs = 900, [int]$MoveMs = 1200, [string]$Key = "", [int]$X3 = -1, [int]$Y3 = -1)
# A real mouse drag: press at (X1,Y1), move to (X2,Y2) in small steps, hold, [move on to (X3,Y3), hold,] release.
# -Key: a virtual key pressed (down+up) while the object is held at the start (e.g. R = 82).
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class MD {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(int f, int dx, int dy, int d, int e);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, int flags, int extra);
}
"@
function Glide($ax, $ay, $bx, $by, $ms) {
  $steps = [Math]::Max(1, [int]($ms / 20))
  for ($i = 1; $i -le $steps; $i++) {
    $x = [int]($ax + ($bx - $ax) * $i / $steps)
    $y = [int]($ay + ($by - $ay) * $i / $steps)
    [MD]::SetCursorPos($x, $y) | Out-Null
    [MD]::mouse_event(0x0001,0,0,0,0)
    Start-Sleep -Milliseconds 20
  }
}
[MD]::SetCursorPos($X1, $Y1) | Out-Null
Start-Sleep -Milliseconds 250
[MD]::mouse_event(0x0002,0,0,0,0)
"down $(Get-Date -Format HH:mm:ss.fff)"
Start-Sleep -Milliseconds 450
if ($Key -ne "") {
  $vk = [byte][int]$Key
  [MD]::keybd_event($vk,0,0,0); Start-Sleep -Milliseconds 80; [MD]::keybd_event($vk,0,2,0)
  Start-Sleep -Milliseconds 300
}
Glide $X1 $Y1 $X2 $Y2 $MoveMs
Start-Sleep -Milliseconds $HoldMs
if ($X3 -ge 0) {
  Glide $X2 $Y2 $X3 $Y3 $MoveMs
  Start-Sleep -Milliseconds $HoldMs
}
[MD]::mouse_event(0x0004,0,0,0,0)
"up $(Get-Date -Format HH:mm:ss.fff)"
"dragged $X1,$Y1 -> $X2,$Y2"
