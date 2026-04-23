#
# 03-Configure-DHCP01.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Configura DHCP01:
#   - Hostname, timezone, IP estatico (172.16.0.20)
#   - Join ao dominio nabos.local
#   - Feature DHCP
#   - Autorizacao no AD
#   - Scope 172.16.0.0/24 (.100-.200)
#   - Windows Server Backup (pre-req do DPM para System State)
#
# Correr na PowerShell elevada do DHCP01.
# Exige reboot apos o join ao dominio (-JoinDomain executa e reinicia).
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$JoinDomain,       # fase opcional - faz o join e reinicia
    [pscredential]$DomainCredential
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg  = Import-LabConfig -ConfigPath $ConfigPath
$node = Get-LabNode -Config $cfg -Name 'DHCP01'

Assert-Admin
Write-Step 'Configurar DHCP01'

# ---- Baseline -------------------------------------------------------------
Ensure-TimeZone -TimeZoneId $cfg.Domain.TimeZoneId
Ensure-Hostname -ComputerName 'DHCP01'

Set-IPv4Static -IPAddress    $node.PrimaryIP `
               -PrefixLength $node.PrefixLength `
               -DefaultGateway $node.Gateway `
               -DnsServers  @($node.DNS)

# ---- Fase opcional: join ao dominio --------------------------------------
if ($JoinDomain) {
    $currentDomain = (Get-CimInstance Win32_ComputerSystem).Domain
    if ($currentDomain -ine $cfg.Domain.Name) {
        if (-not $DomainCredential) {
            $DomainCredential = Get-Credential -Message "Credenciais $($cfg.Domain.NetBIOS)\Administrator"
        }
        Add-Computer -DomainName $cfg.Domain.Name -Credential $DomainCredential -Restart -Force
        # reinicia - ao voltar corre-se o script sem -JoinDomain
        return
    }
    Write-Ok "Ja pertence ao dominio $($cfg.Domain.Name)"
}

# ---- Feature DHCP ---------------------------------------------------------
Ensure-WindowsFeature -Name @('DHCP','RSAT-DHCP') -IncludeManagementTools

# Windows Server Backup - pre-req do DPM (System State backup delegado ao WSB)
Ensure-WindowsFeature -Name @('Windows-Server-Backup')

# ---- Autorizacao no AD ----------------------------------------------------
Write-Step 'Autorizar DHCP server no AD'
$serverFqdn = "DHCP01.$($cfg.Domain.Name)"
$authorized = Get-DhcpServerInDC | Where-Object { $_.DnsName -ieq $serverFqdn }
if (-not $authorized) {
    Add-DhcpServerInDC -DnsName $serverFqdn -IPAddress $node.PrimaryIP
    Write-Ok "DHCP autorizado no AD: $serverFqdn"
} else {
    Write-Ok 'DHCP ja estava autorizado no AD.'
}

# Completar setup (conclui grupos locais DHCP Administrators/Users)
try {
    Add-DhcpServerSecurityGroup -ErrorAction SilentlyContinue
    Set-ItemProperty -Path HKLM:\SOFTWARE\Microsoft\ServerManager\Roles\12 -Name ConfigurationState -Value 2
} catch { }

Restart-Service DHCPServer
Write-Ok 'Servico DHCP reiniciado.'

# ---- Scope 172.16.0.0/24 --------------------------------------------------
Write-Step "Criar scope $($cfg.DHCP.ScopeName)"
if (-not (Get-DhcpServerv4Scope -ScopeId $cfg.DHCP.ScopeId -ErrorAction SilentlyContinue)) {
    Add-DhcpServerv4Scope -Name $cfg.DHCP.ScopeName `
                          -StartRange $cfg.DHCP.StartIP `
                          -EndRange   $cfg.DHCP.EndIP `
                          -SubnetMask $cfg.DHCP.Subnet `
                          -LeaseDuration (New-TimeSpan -Days $cfg.DHCP.LeaseDays) `
                          -State Active | Out-Null
    Write-Ok "Scope criado: $($cfg.DHCP.StartIP) - $($cfg.DHCP.EndIP)"
} else {
    Write-Ok "Scope ja existe: $($cfg.DHCP.ScopeId)"
}

# Excluir os IPs fixos dos servidores (.10 .20 .30 .40 .50)
$excludeStart = '172.16.0.10'
$excludeEnd   = '172.16.0.99'
try {
    Add-DhcpServerv4ExclusionRange -ScopeId $cfg.DHCP.ScopeId `
        -StartRange $excludeStart -EndRange $excludeEnd -ErrorAction SilentlyContinue
    Write-Ok "Exclusao adicionada: $excludeStart - $excludeEnd"
} catch { }

# Opcoes: gateway, DNS, dominio DNS
Set-DhcpServerv4OptionValue -ScopeId $cfg.DHCP.ScopeId `
    -Router    $cfg.DHCP.Gateway `
    -DnsServer $cfg.DHCP.DNS `
    -DnsDomain $cfg.DHCP.Domain | Out-Null
Write-Ok 'Opcoes do scope configuradas (router/DNS/dominio).'

Restart-Service DHCPServer

Write-Host ''
Write-Host 'DHCP01 configurado. Proximo: 04-Configure-WEB01.ps1' -ForegroundColor Green
