#
# 09-Configure-WAC.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Instala/ajusta Windows Admin Center no BKP01 (porta 6516 - a 443 esta no WEB01).
#
# Correr elevado no BKP01. Requer o ficheiro MSI do WAC (aka.ms/WACDownload).
#

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$MsiPath,
    [string]$ConfigPath,
    [int]$Port = 6516
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

Assert-Admin

if (-not (Test-Path -LiteralPath $MsiPath)) {
    throw "WAC installer nao encontrado em: $MsiPath"
}
if (-not $Port) { $Port = $cfg.WAC.Port }

Write-Step "Instalar Windows Admin Center na porta $Port"

$installed = Get-Service -Name 'ServerManagementGateway' -ErrorAction SilentlyContinue
if (-not $installed) {
    $logFile = Join-Path $env:TEMP 'wac_install.log'
    $args = "/i `"$MsiPath`" /qn /L*v `"$logFile`" SME_PORT=$Port SSL_CERTIFICATE_OPTION=generate"
    Start-Process -FilePath msiexec.exe -ArgumentList $args -Wait -NoNewWindow
    Write-Ok "Instalacao concluida. Log em $logFile"
} else {
    Write-Ok 'WAC ja instalado.'
}

if (Get-Service -Name 'ServerManagementGateway' -ErrorAction SilentlyContinue) {
    Set-Service -Name 'ServerManagementGateway' -StartupType Automatic
    Start-Service -Name 'ServerManagementGateway' -ErrorAction SilentlyContinue
    Write-Ok "Servico ServerManagementGateway: $((Get-Service ServerManagementGateway).Status)"
}

# Firewall - so da sub-rede interna do lab
$ruleName = "WAC-$Port-Lab"
if (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue) {
    Remove-NetFirewallRule -DisplayName $ruleName
}
New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow `
    -Protocol TCP -LocalPort $Port `
    -RemoteAddress $cfg.WAC.AllowedSubnet `
    -Profile Domain,Private | Out-Null
Write-Ok "Regra firewall: porta $Port, origem $($cfg.WAC.AllowedSubnet)"

# Verificacao rapida
$listening = (netstat -an | Select-String ":$Port\s+.*LISTENING" -ErrorAction SilentlyContinue)
if ($listening) {
    Write-Ok "Porta $Port a escuta."
} else {
    Write-WarnMsg "Porta $Port nao parece a escuta. Verificar servico."
}

Write-Host ''
Write-Host "WAC disponivel em:  https://bkp01.$($cfg.Domain.Name):$Port" -ForegroundColor Green
Write-Host "Login: $($cfg.Domain.NetBIOS)\Administrator" -ForegroundColor Yellow
