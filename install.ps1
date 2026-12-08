# Установка трекера: копирует файлы в %LOCALAPPDATA%\PCTimeTracker,
# добавляет запуск при входе в Windows, запускает трекер и создаёт ярлык панели на рабочем столе.
$src  = Split-Path -Parent $MyInvocation.MyCommand.Path
$dest = Join-Path $env:LOCALAPPDATA 'PCTimeTracker'
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item (Join-Path $src 'tracker.ps1'), (Join-Path $src 'dashboard.html'), (Join-Path $src 'publish.ps1'), (Join-Path $src 'setup-web.ps1') $dest -Force
if (Test-Path (Join-Path $src 'web')) { Copy-Item (Join-Path $src 'web') $dest -Recurse -Force }
# настройки сайта копируем, только если их ещё нет (чтобы не затереть выбранный режим)
if ((Test-Path (Join-Path $src 'publish.json')) -and -not (Test-Path (Join-Path $dest 'publish.json'))) { Copy-Item (Join-Path $src 'publish.json') $dest }

$vbs = Join-Path $dest 'run-hidden.vbs'
@'
Set sh = CreateObject("WScript.Shell")
dir = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\tracker.ps1""", 0, False
'@ | Set-Content -Path $vbs -Encoding ASCII

$ws = New-Object -ComObject WScript.Shell
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'PC Time Tracker.lnk'
$lnk = $ws.CreateShortcut($startup)
$lnk.TargetPath = 'wscript.exe'
$lnk.Arguments = '"' + $vbs + '"'
$lnk.WorkingDirectory = $dest
$lnk.Save()

$desk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Экранное время.lnk'
$lnk = $ws.CreateShortcut($desk)
$lnk.TargetPath = Join-Path $dest 'dashboard.html'
$lnk.IconLocation = 'imageres.dll,186'
$lnk.Save()

Start-Process wscript.exe -ArgumentList ('"' + $vbs + '"')
Write-Host "Готово. Трекер запущен и будет стартовать вместе с Windows."
if ((Test-Path (Join-Path $dest 'publish.json')) -and -not (Test-Path (Join-Path $dest 'publish.cred'))) {
  & (Join-Path $dest 'setup-web.ps1')
}
Write-Host "Панель: ярлык 'Экранное время' на рабочем столе ($dest\dashboard.html)"
