#!/bin/bash
# Run a PowerShell script inside win-home's interactive console session (session 1), hidden, and print its output.
# usage: capture/win/run.sh script.ps1 [timeout_s]
F="$1"; T="${2:-120}"; N=$(basename "$F" .ps1)
D='C:\Users\artor\pzrec'
TMP=$(mktemp -d)
printf 'CreateObject("WScript.Shell").Run "cmd /c powershell -NoProfile -ExecutionPolicy Bypass -File %s\\%s.ps1 > %s\\%s.log 2>&1 & echo ok> %s\\%s.done", 0, True\r\n' "$D" "$N" "$D" "$N" "$D" "$N" > "$TMP/$N.vbs"
ssh win-home "New-Item -ItemType Directory -Force $D | Out-Null; Remove-Item $D\\$N.done,$D\\$N.log -EA SilentlyContinue; exit 0" >/dev/null
scp -q "$F" "$TMP/$N.vbs" "win-home:C:/Users/artor/pzrec/"
rm -rf "$TMP"
ssh win-home "schtasks /create /f /tn pzrec_$N /sc once /st 00:00 /it /tr 'wscript.exe $D\\$N.vbs' | Out-Null; schtasks /run /tn pzrec_$N | Out-Null" >/dev/null
for i in $(seq 1 $T); do
  ssh win-home "Test-Path $D\\$N.done" | grep -q True && break; sleep 1
done
ssh win-home "Get-Content $D\\$N.log -EA SilentlyContinue; schtasks /delete /f /tn pzrec_$N | Out-Null" | iconv -f GBK -t UTF-8 -c
