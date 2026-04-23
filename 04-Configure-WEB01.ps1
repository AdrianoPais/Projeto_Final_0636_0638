#
# 04-Configure-WEB01.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Configura WEB01:
#   - Hostname, timezone, IP estatico (172.16.0.30)
#   - Join ao dominio
#   - IIS + features HTTP + Windows Auth + ASP.NET 4.8 + Mgmt Console
#   - C:\Sites\www e C:\Sites\intranet com pagina de default
#   - Certs self-signed: www.nabos.local e www.intranet.nabos.local
#   - Sites IIS com binding HTTPS + SNI (partilham :443)
#   - Para Default Web Site
#   - Windows Server Backup (pre-req do DPM)
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$JoinDomain,
    [pscredential]$DomainCredential
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg  = Import-LabConfig -ConfigPath $ConfigPath
$node = Get-LabNode -Config $cfg -Name 'WEB01'

Assert-Admin
Write-Step 'Configurar WEB01 (IIS + HTTPS + SNI)'

# ---- Baseline -------------------------------------------------------------
Ensure-TimeZone -TimeZoneId $cfg.Domain.TimeZoneId
Ensure-Hostname -ComputerName 'WEB01'

Set-IPv4Static -IPAddress    $node.PrimaryIP `
               -PrefixLength $node.PrefixLength `
               -DefaultGateway $node.Gateway `
               -DnsServers  @($node.DNS)

if ($JoinDomain) {
    $currentDomain = (Get-CimInstance Win32_ComputerSystem).Domain
    if ($currentDomain -ine $cfg.Domain.Name) {
        if (-not $DomainCredential) {
            $DomainCredential = Get-Credential -Message "Credenciais $($cfg.Domain.NetBIOS)\Administrator"
        }
        Add-Computer -DomainName $cfg.Domain.Name -Credential $DomainCredential -Restart -Force
        return
    }
}

# ---- IIS features ---------------------------------------------------------
Ensure-WindowsFeature -Name @(
    'Web-Server','Web-Common-Http','Web-Default-Doc','Web-Static-Content',
    'Web-Http-Logging','Web-Request-Monitor','Web-Stat-Compression',
    'Web-Windows-Auth','Web-Basic-Auth','Web-Filtering',
    'Web-Mgmt-Tools','Web-Mgmt-Console','Web-Asp-Net45',
    'Windows-Server-Backup'   # pre-req DPM
) -IncludeManagementTools

Import-Module WebAdministration

# ---- Pastas e conteudo default -------------------------------------------
Write-Step 'Criar estrutura de pastas em C:\Sites'
foreach ($site in $cfg.IIS.Sites) {
    Ensure-Directory -Path $site.Path
}

$wwwIndex = @'
<!doctype html>
<html lang="pt"><head><meta charset="utf-8"><title>www.nabos.local</title></head>
<body><h1>www.nabos.local</h1><p>Projeto 0636 / 0638 - dominio nabos.local.</p></body></html>
'@
$intranetIndex = @'
<!doctype html>
<html lang="pt"><head><meta charset="utf-8"><title>intranet.nabos.local</title></head>
<body><h1>Intranet - nabos.local</h1><p>Zona DNS filho. SNI via IIS.</p></body></html>
'@

Set-Content -Path (Join-Path $cfg.IIS.Sites[0].Path 'index.html') -Value $wwwIndex     -Encoding UTF8
Set-Content -Path (Join-Path $cfg.IIS.Sites[1].Path 'index.html') -Value $intranetIndex -Encoding UTF8

# ---- Parar Default Web Site ----------------------------------------------
if (Get-Website -Name 'Default Web Site' -ErrorAction SilentlyContinue) {
    Stop-Website -Name 'Default Web Site' -ErrorAction SilentlyContinue
    Write-Ok 'Default Web Site parado.'
}

# ---- Certificados self-signed (um por site) ------------------------------
Write-Step 'Criar/obter certificados self-signed'
$certs = @{}
foreach ($site in $cfg.IIS.Sites) {
    $existing = Get-ChildItem Cert:\LocalMachine\My |
                Where-Object { $_.Subject -like "*CN=$($site.CertDns)*" } |
                Select-Object -First 1
    if ($existing) {
        Write-Ok "Cert ja existe: $($site.CertDns) [$($existing.Thumbprint)]"
        $certs[$site.HostName] = $existing
    } else {
        $c = New-SelfSignedCertificate -DnsName $site.CertDns -CertStoreLocation 'Cert:\LocalMachine\My'
        Write-Ok "Cert criado: $($site.CertDns) [$($c.Thumbprint)]"
        $certs[$site.HostName] = $c
    }
}

# ---- Sites IIS + bindings HTTPS com SNI ----------------------------------
Write-Step 'Criar websites e bindings HTTPS com SNI'
foreach ($site in $cfg.IIS.Sites) {
    if (-not (Get-Website -Name $site.Name -ErrorAction SilentlyContinue)) {
        New-Website -Name $site.Name -PhysicalPath $site.Path -Port 80 -HostHeader $site.HostName | Out-Null
        Write-Ok "Website criado: $($site.Name)"
    } else {
        Write-Ok "Website ja existe: $($site.Name)"
    }

    $thumb = $certs[$site.HostName].Thumbprint

    # Binding HTTPS (SNI com SslFlags = 1)
    $b = Get-WebBinding -Name $site.Name -Protocol https -ErrorAction SilentlyContinue |
         Where-Object { $_.bindingInformation -like "*:443:$($site.HostName)" }
    if (-not $b) {
        New-WebBinding -Name $site.Name -Protocol https -Port 443 `
                       -HostHeader $site.HostName -SslFlags 1
        Write-Ok "Binding HTTPS criado: $($site.HostName):443"
    }

    # Associar o certificado ao binding SNI
    $sslPath = "IIS:\SslBindings\!443!$($site.HostName)"
    if (-not (Test-Path $sslPath)) {
        Get-Item "Cert:\LocalMachine\My\$thumb" |
            New-Item -Path $sslPath -SSLFlags 1 | Out-Null
        Write-Ok "SSL binding SNI associado: $($site.HostName)"
    }
}

# ---- Windows Authentication no site intranet (caso seja necessario) -----
# O relatorio documenta auth no site intranet. Ativamos por precaucao.
try {
    $intranetSite = $cfg.IIS.Sites | Where-Object Name -like '*intranet*' | Select-Object -First 1
    if ($intranetSite) {
        Set-WebConfigurationProperty -PSPath 'IIS:\' -Location $intranetSite.Name `
            -Filter 'system.webServer/security/authentication/windowsAuthentication' `
            -Name enabled -Value $true -ErrorAction SilentlyContinue
        Set-WebConfigurationProperty -PSPath 'IIS:\' -Location $intranetSite.Name `
            -Filter 'system.webServer/security/authentication/anonymousAuthentication' `
            -Name enabled -Value $false -ErrorAction SilentlyContinue
        Write-Ok "Autenticacao Windows ativa em $($intranetSite.Name)"
    }
} catch {
    Write-WarnMsg "Nao foi possivel ativar Windows Auth na intranet: $($_.Exception.Message)"
}

# ---- Log rotation diario -------------------------------------------------
foreach ($site in $cfg.IIS.Sites) {
    try {
        Set-ItemProperty "IIS:\Sites\$($site.Name)" -Name logfile.period -Value 'Daily' -ErrorAction SilentlyContinue
    } catch { }
}

Write-Host ''
Write-Host 'WEB01 configurado.' -ForegroundColor Green
Write-Host 'Proximo:' -ForegroundColor Yellow
Write-Host '  - publicar conteudos: .\Deploy-Sites.ps1 -SourceRoot <pasta>'
Write-Host '  - continuar com 05-Configure-BKP01.ps1'
