# =====================================================================
#  scripts\agendar_watchdog_nuvem.ps1
#
#  Cria (ou atualiza) a tarefa agendada "Exodo-Watchdog-Nuvem" que:
#    - roda no logon do usuario (para subir a nuvem apos reboot);
#    - repete a cada 2 minutos (para recuperar quedas);
#    - executa em segundo plano, sem janela.
#
#  Rode UMA VEZ (como administrador se pedir). Para remover:
#    Unregister-ScheduledTask -TaskName 'Exodo-Watchdog-Nuvem' -Confirm:$false
# =====================================================================
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
$Script = Join-Path $Root 'scripts\watchdog_nuvem.ps1'
if (-not (Test-Path $Script)) { throw "watchdog nao encontrado: $Script" }

$Action = New-ScheduledTaskAction `
    -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`""

# gatilho 1: no logon
$trigLogon = New-ScheduledTaskTrigger -AtLogOn

# gatilho 2: a cada 2 min, por tempo indefinido
$trigRepeat = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes 2) `
    -RepetitionDuration (New-TimeSpan -Days 3650)

$Settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
    -Hidden

$Principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest

$Task = New-ScheduledTask -Action $Action -Trigger @($trigLogon, $trigRepeat) -Settings $Settings -Principal $Principal

Register-ScheduledTask -TaskName 'Exodo-Watchdog-Nuvem' -InputObject $Task -Force | Out-Null

Write-Host "Tarefa 'Exodo-Watchdog-Nuvem' criada/atualizada."
Write-Host "  Script: $Script"
Write-Host "  Periodo: a cada 2 min + no logon."
Write-Host "  Log: $(Join-Path $Root 'logs\watchdog_nuvem.log')"
