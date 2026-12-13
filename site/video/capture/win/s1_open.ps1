. C:\Users\artor\pzrec\lib.ps1
Get-Process ParcelZip -EA SilentlyContinue | Stop-Process -Force; Start-Sleep 1
Start-Process 'C:\Users\artor\AppData\Local\Programs\ParcelZip\ParcelZip.exe' -ArgumentList "`"$D\旅行照片.jpg`""
for ($i = 0; $i -lt 30 -and -not (Win); $i++) { Start-Sleep -m 500 }
$p = Win; "pid=$($p.Id) title=$($p.MainWindowTitle)"
[void][U]::ShowWindow($p.MainWindowHandle, 1); [void][U]::MoveWindow($p.MainWindowHandle, 40, 20, 1600, 975, $true); Focus
Start-Sleep 4
$r = New-Object U+R; [void][U]::GetWindowRect($p.MainWindowHandle, [ref]$r); "rect $($r.l),$($r.t),$($r.r),$($r.b)"
Shot 'w1_open'
