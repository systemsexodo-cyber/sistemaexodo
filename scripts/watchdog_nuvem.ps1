# =====================================================================
#  scripts\watchdog_nuvem.ps1
#
#  Monitora a "nuvem local" (VM Ubuntu-Supabase + portal + servicos) e,
#  se algo cair, tenta recuperar automaticamente:
#
#    1) VM nao esta "running" -> resume; se falhar, savestate + startvm.
#    2) Alguma porta critica morta -> roda INICIAR_FUNNEL_SUPABASE.bat.
#    3) Tailscale desconectado -> tenta reconectar (tailscale up).
#
#  Uso manual:  powershell -File scripts\watchdog_nuvem.ps1
#  Agendado:    scripts\agendar_watchdog_nuvem.ps1 (a cada 2 min, no logon).
#
#  Lock file evita execucoes concorrentes (o .bat pode levar minutos).
# =====================================================================
param(
    [int]$PortaDb = 5434,
    [int]$PortaPortal = 8090,
    [int]$PortaCentral = 8091,
    [int]$PortaEvolution = 8093,
    [int]$PortaBot = 8097,
    [int]$PortaKong = 8001
)

$ErrorActionPreference = 'Continue'

$Root = Split-Path -Parent $PSScriptRoot
$VBox = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
$Tailscale = 'C:\Program Files\Tailscale\tailscale.exe'
$VM = 'Ubuntu-Supabase'
$Bat = Join-Path $Root 'INICIAR_FUNNEL_SUPABASE.bat'
$LogDir = Join-Path $Root 'logs'
$Log = Join-Path $LogDir 'watchdog_nuvem.log'
$Lock = Join-Path $LogDir 'watchdog_nuvem.lock'

if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }

function Log([string]$msg) {
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Add-Content -Path $Log -Value "[$ts] $msg"
}

function Test-Port([int]$p) {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect('127.0.0.1', $p, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne(1500)
        if ($ok -and $c.Connected) { $c.Close(); return $true }
        $c.Close(); return $false
    } catch { return $false }
}

# --- lock (evita concorrencia) ---
if (Test-Path $Lock) {
    try {
        $age = (Get-Date) - (Get-Item $Lock).LastWriteTime
        if ($age.TotalMinutes -lt 8) {
            # outro watchdog ainda rodando
            exit 0
        }
        Remove-Item $Lock -Force -ErrorAction SilentlyContinue
    } catch {}
}
New-Item -ItemType File -Path $Lock -Force | Out-Null

try {
    Log '--- watchdog start ---'

    # 1) VM state
    $state = ''
    if (Test-Path $VBox) {
        $line = & $VBox showvminfo $VM --machinereadable 2>$null | Select-String '^VMState='
        if ($line) { $state = ($line.Line -replace '^VMState="','' -replace '"$','') }
    }
    Log "VM state = $state"

    if ($state -eq 'paused') {
        Log "VM pausada. Tentando resume..."
        & $VBox controlvm $VM resume 2>&1 | Out-Null
        Start-Sleep -Seconds 6
        $line2 = & $VBox showvminfo $VM --machinereadable 2>$null | Select-String '^VMState='
        $state2 = ''
        if ($line2) { $state2 = ($line2.Line -replace '^VMState="','' -replace '"$','') }
        Log "apos resume: $state2"
        if ($state2 -ne 'running') {
            Log "resume falhou. Tentando savestate + startvm..."
            & $VBox controlvm $VM savestate 2>&1 | Out-Null
            Start-Sleep -Seconds 4
            & $VBox startvm $VM --type headless 2>&1 | Out-Null
            $tent = 0
            while (-not (Test-Port $PortaDb) -and $tent -lt 60) { Start-Sleep -Seconds 5; $tent++ }
            Log "porta $PortaDb apos start: $(Test-Port $PortaDb)"
        }
    } elseif ($state -ne 'running') {
        Log "VM em estado '$state'. Subindo com startvm..."
        & $VBox startvm $VM --type headless 2>&1 | Out-Null
        $tent = 0
        while (-not (Test-Port $PortaDb) -and $tent -lt 60) { Start-Sleep -Seconds 5; $tent++ }
        Log "porta $PortaDb apos start: $(Test-Port $PortaDb)"
    }

    # 2) portas criticas
    $ports = @($PortaDb, $PortaKong, $PortaEvolution, $PortaBot, $PortaPortal, $PortaCentral)
    $dead = @()
    foreach ($p in $ports) { if (-not (Test-Port $p)) { $dead += $p } }
    if ($dead.Count -gt 0) {
        Log "portas mortas: $($dead -join ', '). Rodando INICIAR_FUNNEL_SUPABASE.bat..."
        if (Test-Path $Bat) {
            $proc = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', "`"$Bat`"" -WindowStyle Hidden -PassThru
            # espera ate 4 min
            $waited = 0
            while (-not $proc.HasExited -and $waited -lt 240) {
                Start-Sleep -Seconds 5
                $waited += 5
            }
            if (-not $proc.HasExited) {
                try { $proc.Kill() } catch {}
                Log 'bat nao terminou em 4 min - morto.'
            } else {
                Log "bat terminou (exit $($proc.ExitCode))."
            }
        } else {
            Log "ERRO: $Bat nao existe."
        }
    } else {
        Log 'todas as portas criticas OK.'
    }

    # 3) Tailscale
    if (Test-Path $Tailscale) {
        $ts = & $Tailscale status 2>&1
        if ($LASTEXITCODE -ne 0) {
            Log "Tailscale desconectado. Tentando 'tailscale up'..."
            & $Tailscale up 2>&1 | Out-Null
            Start-Sleep -Seconds 5
        }
    }

    Log '--- watchdog end ---'
} finally {
    Remove-Item $Lock -Force -ErrorAction SilentlyContinue
}
