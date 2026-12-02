param([int]$X, [int]$Y, [switch]$Right)
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class M {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(int f, int dx, int dy, int d, int e);
}
"@
[M]::SetCursorPos($X, $Y) | Out-Null
Start-Sleep -Milliseconds 150
if ($Right) { [M]::mouse_event(0x0008,0,0,0,0); Start-Sleep -Milliseconds 60; [M]::mouse_event(0x0010,0,0,0,0) }
else { [M]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 60; [M]::mouse_event(0x0004,0,0,0,0) }
"clicked $X,$Y"
