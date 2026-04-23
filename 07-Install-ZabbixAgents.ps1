#
# 07-Install-ZabbixAgents.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Instala (ou reinstala) o Zabbix Agent 2 numa VM Windows.
#
# Correr LOCALMENTE em DC01, DHCP01, WEB01 e BKP01 (4 execucoes),
# OU remotamente a partir do DC01 com -Remote:
#
#   Invoke-Command -ComputerName DC01,DHCP01,WEB01,BKP01 -FilePath .\07-Install-ZabbixAgents.ps1
#
# Por omissao descarrega o MSI oficial; se ja o tiveres local, usar -MsiPath.
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$MsiPath,    # caminho local para zabbix_agent2-7.0.x-windows-amd64.msi (opcional)
    [string]$MsiUrl = 'https://cdn.zabbix.com/zabbix/binaries/stable/7.0/7.0.18/zabbix_agent2-7.0.18-windows-amd64-openssl.msi'
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

Assert-Admin
Write-Step "Instalar Zabbix Agent 2 em $env:COMPUTERNAME -> server $($cfg.Monitoring.ServerIP)"

# ---- Obter MSI -----------------------------------------------------------
if (-not $MsiPath -or -not (Test-Path -LiteralPath $MsiPath)) {
    $tmpDir = Join-Path $env:TEMP 'zabbix-agent2'
    Ensure-Directory -Path $tmpDir
    $MsiPath = Join-Path $tmpDir 'zabbix_agent2.msi'

    Write-Step "Download do MSI a partir de $MsiUrl"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $MsiUrl -OutFile $MsiPath -UseBasicParsing
        Write-Ok "MSI descarregado: $MsiPath"
    } catch {
        throw "Falha no download do MSI: $($_.Exception.Message). Usa -MsiPath para apontar para um MSI local."
    }
}

# ---- Desinstalar versao antiga (idempotente) ----------------------------
$existing = Get-CimInstance Win32_Product -Filter "Name LIKE 'Zabbix Agent%'" -ErrorAction SilentlyContinue
if ($existing) {
    Write-WarnMsg "Detetada instalacao existente: $($existing.Name) $($existing.Version). A desinstalar..."
    Start-Process msiexec.exe -ArgumentList "/x $($existing.IdentifyingNumber) /qn" -Wait
}

# ---- Instalar -----------------------------------------------------------
$server = $cfg.Monitoring.ServerIP
$args = @(
    '/i', "`"$MsiPath`"",
    '/qn',
    "HOSTNAME=$env:COMPUTERNAME",
    "SERVER=$server",
    "SERVERACTIVE=$server",
    'ENABLEPATH=1',
    '/L*v', "`"$env:TEMP\zabbix_agent2_install.log`""
)
Write-Step "msiexec.exe $($args -join ' ')"
$proc = Start-Process msiexec.exe -ArgumentList $args -Wait -PassThru
if ($proc.ExitCode -ne 0) {
    throw "msiexec devolveu exit code $($proc.ExitCode). Ver log em $env:TEMP\zabbix_agent2_install.log"
}
Write-Ok 'MSI instalado.'

# ---- Firewall: porta 10050 inbound do ZBX01 ------------------------------
$ruleName = 'Zabbix-Agent2-In-10050'
if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName $ruleName `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort $cfg.Monitoring.AgentPort `
        -RemoteAddress $cfg.Monitoring.ServerIP `
        -Profile Domain,Private | Out-Null
    Write-Ok "Regra de firewall criada: $ruleName"
}

# ---- Servico ------------------------------------------------------------
$svc = Get-Service 'Zabbix Agent 2' -ErrorAction SilentlyContinue
if ($svc) {
    if ($svc.Status -ne 'Running') { Start-Service 'Zabbix Agent 2' }
    Set-Service 'Zabbix Agent 2' -StartupType Automatic
    Write-Ok "Servico 'Zabbix Agent 2' -> $((Get-Service 'Zabbix Agent 2').Status)"
} else {
    throw "Servico 'Zabbix Agent 2' nao encontrado apos a instalacao."
}

Write-Host ''
Write-Host 'Zabbix Agent 2 instalado e a correr.' -ForegroundColor Green
Write-Host "Proximo: no frontend $($cfg.Monitoring.ServerIP):$($cfg.Monitoring.WebPort)" -ForegroundColor Yellow
Write-Host "  Configuration > Hosts > Create host"
Write-Host "  Host name: $env:COMPUTERNAME"
Write-Host "  Interfaces: Zabbix agent | DNS: $($env:COMPUTERNAME.ToLower()).$($cfg.Domain.Name) | Port: $($cfg.Monitoring.AgentPort)"
Write-Host "  Templates: $($cfg.Monitoring.AgentTemplate)"
