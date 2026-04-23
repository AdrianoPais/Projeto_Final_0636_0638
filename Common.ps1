# =============================================================================
# Common.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Funcoes partilhadas por todos os scripts de configuracao.
# Faz "dot-sourcing" a partir dos scripts: . (Join-Path $PSScriptRoot 'Common.ps1')
# =============================================================================

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:CommonRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

# -----------------------------------------------------------------------------
# Import-LabConfig
#   Carrega o LabConfig.psd1. Por omissao procura em ..\Configs\LabConfig.psd1
# -----------------------------------------------------------------------------
function Import-LabConfig {
    param([string]$ConfigPath)

    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Join-Path $script:CommonRoot '..\Configs\LabConfig.psd1'
    }
    $resolved = Resolve-Path -LiteralPath $ConfigPath
    Import-PowerShellDataFile -Path $resolved
}

# -----------------------------------------------------------------------------
# Logging com timestamp e codigo de cor - util para ver progresso em sessoes longas
# -----------------------------------------------------------------------------
function Write-Step    { param([string]$Message) Write-Host ("[{0}][STEP] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -ForegroundColor Cyan }
function Write-Ok      { param([string]$Message) Write-Host "[OK] $Message" -ForegroundColor Green }
function Write-WarnMsg { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-ErrMsg  { param([string]$Message) Write-Host "[ERR] $Message" -ForegroundColor Red }

# -----------------------------------------------------------------------------
# Assert-Admin - abortar se nao for sessao elevada
# -----------------------------------------------------------------------------
function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$id
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Este script tem de ser executado numa PowerShell elevada (Run as Administrator).'
    }
}

# -----------------------------------------------------------------------------
# Ensure-Directory
# -----------------------------------------------------------------------------
function Ensure-Directory {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

# -----------------------------------------------------------------------------
# Ensure-WindowsFeature - idempotente (nao reinstala)
# -----------------------------------------------------------------------------
function Ensure-WindowsFeature {
    param(
        [Parameter(Mandatory)][string[]]$Name,
        [switch]$IncludeManagementTools,
        [string]$Source
    )

    foreach ($feature in $Name) {
        $current = Get-WindowsFeature -Name $feature -ErrorAction SilentlyContinue
        if (-not $current) { throw "Feature '$feature' nao encontrada neste servidor." }

        if ($current.Installed) {
            Write-Ok "Feature ja instalada: $feature"
            continue
        }

        Write-Step "A instalar feature $feature"
        $params = @{ Name = $feature }
        if ($IncludeManagementTools) { $params['IncludeManagementTools'] = $true }
        if ($Source)                 { $params['Source']                 = $Source }
        Install-WindowsFeature @params | Out-Null
        Write-Ok "Feature instalada: $feature"
    }
}

# -----------------------------------------------------------------------------
# Ensure-TimeZone
# -----------------------------------------------------------------------------
function Ensure-TimeZone {
    param([Parameter(Mandatory)][string]$TimeZoneId)
    if ((Get-TimeZone).Id -ne $TimeZoneId) {
        Set-TimeZone -Id $TimeZoneId
        Write-Ok "Timezone definido: $TimeZoneId"
    } else {
        Write-Ok "Timezone ja definido: $TimeZoneId"
    }
}

# -----------------------------------------------------------------------------
# Ensure-Hostname - renomeia se necessario; reinicio manual (ou -RestartIfNeeded)
# -----------------------------------------------------------------------------
function Ensure-Hostname {
    param(
        [Parameter(Mandatory)][string]$ComputerName,
        [switch]$RestartIfNeeded
    )

    if ($env:COMPUTERNAME -ieq $ComputerName) {
        Write-Ok "Hostname ja correto: $ComputerName"
        return
    }
    Rename-Computer -NewName $ComputerName -Force
    Write-WarnMsg "Hostname alterado para $ComputerName. E necessario reiniciar."
    if ($RestartIfNeeded) { Restart-Computer -Force }
}

# -----------------------------------------------------------------------------
# Set-IPv4Static - configuracao de IP, gateway e DNS de forma idempotente
# Corresponde ao bloco usado em todas as VMs na Sessao 5 do relatorio.
# -----------------------------------------------------------------------------
function Set-IPv4Static {
    param(
        [Parameter(Mandatory)][string]$IPAddress,
        [Parameter(Mandatory)][int]$PrefixLength,
        [string]$DefaultGateway,
        [string[]]$DnsServers,
        [string]$InterfaceAlias
    )

    $adapter = if ($InterfaceAlias) {
        Get-NetAdapter -Name $InterfaceAlias -ErrorAction Stop
    } else {
        Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
    }
    if (-not $adapter) { throw 'Nenhum adaptador de rede ativo encontrado.' }

    $ifIndex = $adapter.ifIndex

    # Remover IPs manuais antigos (preservando APIPA / WellKnown)
    $existing = Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '169.254.*' -and $_.PrefixOrigin -ne 'WellKnown' }
    foreach ($e in $existing) {
        Remove-NetIPAddress -InterfaceIndex $ifIndex -IPAddress $e.IPAddress -Confirm:$false -ErrorAction SilentlyContinue
    }

    # Remover default route antiga
    Get-NetRoute -InterfaceIndex $ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        ForEach-Object { Remove-NetRoute -InterfaceIndex $ifIndex -DestinationPrefix '0.0.0.0/0' -Confirm:$false -ErrorAction SilentlyContinue }

    $params = @{
        InterfaceIndex = $ifIndex
        IPAddress      = $IPAddress
        PrefixLength   = $PrefixLength
        AddressFamily  = 'IPv4'
    }
    if ($DefaultGateway) { $params['DefaultGateway'] = $DefaultGateway }
    New-NetIPAddress @params | Out-Null

    if ($DnsServers -and $DnsServers.Count -gt 0) {
        Set-DnsClientServerAddress -InterfaceIndex $ifIndex -ServerAddresses $DnsServers
    }

    Write-Ok "IP estatico em '$($adapter.Name)': $IPAddress/$PrefixLength"
}

# -----------------------------------------------------------------------------
# Ensure-ScheduledTask - cria/atualiza tarefa agendada a correr como SYSTEM
# -----------------------------------------------------------------------------
function Ensure-ScheduledTask {
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$ActionExecutable,
        [Parameter(Mandatory)][string]$ActionArguments,
        [Parameter(Mandatory)][datetime]$At,
        [string]$DaysOfWeek,
        [switch]$Weekly,
        [switch]$Daily
    )

    $action = New-ScheduledTaskAction -Execute $ActionExecutable -Argument $ActionArguments

    $trigger = if ($Weekly) {
        New-ScheduledTaskTrigger -Weekly -WeeksInterval 1 -DaysOfWeek $DaysOfWeek -At $At.TimeOfDay
    } elseif ($Daily) {
        New-ScheduledTaskTrigger -Daily -DaysInterval 1 -At $At.TimeOfDay
    } else {
        throw 'Usar -Weekly ou -Daily para definir o trigger.'
    }

    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours 4) -AllowStartIfOnBatteries

    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }

    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings | Out-Null

    Write-Ok "Scheduled task: $TaskName"
}

# -----------------------------------------------------------------------------
# Get-LabNode - helper para encontrar a definicao de um no no config
# -----------------------------------------------------------------------------
function Get-LabNode {
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Name
    )
    $node = $Config.Nodes | Where-Object { $_.Name -ieq $Name } | Select-Object -First 1
    if (-not $node) { throw "Nao encontrei definicao do no '$Name' no LabConfig.psd1." }
    return $node
}
