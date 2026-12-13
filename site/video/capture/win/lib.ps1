# Helpers for driving ParcelZip in win-home's console session: screenshots, clicks, keys.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition @"
using System;using System.Runtime.InteropServices;
public static class U{
 [DllImport("user32.dll")]public static extern bool SetProcessDPIAware();
 [DllImport("user32.dll")]public static extern bool SetCursorPos(int x,int y);
 [DllImport("user32.dll")]public static extern void mouse_event(uint f,int x,int y,uint d,IntPtr e);
 [DllImport("user32.dll")]public static extern bool SetForegroundWindow(IntPtr h);
 [DllImport("user32.dll")]public static extern bool ShowWindow(IntPtr h,int c);
 [DllImport("user32.dll")]public static extern bool MoveWindow(IntPtr h,int x,int y,int w,int ht,bool r);
 [StructLayout(LayoutKind.Sequential)]public struct R{public int l,t,r,b;}
 [DllImport("user32.dll")]public static extern bool GetWindowRect(IntPtr h,out R r);
}
"@
[void][U]::SetProcessDPIAware()
$D = 'C:\Users\artor\pzrec'
function Win { (Get-Process ParcelZip -EA SilentlyContinue | ? MainWindowHandle -ne 0 | Select -First 1) }
function Focus { $p = Win; if ($p) { [void][U]::ShowWindow($p.MainWindowHandle, 9); [void][U]::SetForegroundWindow($p.MainWindowHandle) } }
function Shot($n) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$D\$n.png"); $g.Dispose(); $bmp.Dispose(); "shot $n $($b.Width)x$($b.Height)"
}
function Click($x, $y, $n = 1) { [void][U]::SetCursorPos($x, $y); Start-Sleep -m 120; for ($i = 0; $i -lt $n; $i++) { [U]::mouse_event(2,0,0,0,[IntPtr]::Zero); [U]::mouse_event(4,0,0,0,[IntPtr]::Zero); Start-Sleep -m 60 } }
function Keys($s) { [System.Windows.Forms.SendKeys]::SendWait($s) }
