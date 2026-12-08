# Удаление трекера: останавливает его, убирает автозапуск и ярлык.
# Папка с данными (%LOCALAPPDATA%\PCTimeTracker) остаётся — удали её вручную, если статистика не нужна.
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like '*PCTimeTracker*tracker.ps1*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

Remove-Item (Join-Path ([Environment]::GetFolderPath('Startup')) 'PC Time Tracker.lnk') -ErrorAction SilentlyContinue
Remove-Item (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Экранное время.lnk') -ErrorAction SilentlyContinue
Write-Host "Трекер остановлен и убран из автозапуска."
