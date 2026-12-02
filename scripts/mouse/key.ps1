param([int]$X, [int]$Y, [int]$Vk)
# Hover the mouse at (X,Y) and press a key (a real key event), e.g. R = 82 to roll the die under the cursor.
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class MK {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(int f, int dx, int dy, int d, int e);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, int flags, int extra);
  [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
}
"@
[MK]::SetCursorPos($X, $Y) | Out-Null
[MK]::mouse_event(0x0001,1,0,0,0)
Start-Sleep -Milliseconds 500
$sc = [byte][MK]::MapVirtualKey([uint32]$Vk, 0)
[MK]::keybd_event([byte]$Vk,$sc,0,0); Start-Sleep -Milliseconds 90; [MK]::keybd_event([byte]$Vk,$sc,2,0)
"key $Vk at $X,$Y"
