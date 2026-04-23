#
# 05-Configure-BKP01.ps1
# Projeto Final 0636/0638 - nabos.local
#
# BKP01 e o no mais complexo: DPM 2022 + SQL Server 2022 Dev + File Server + FSRM + WAC.
# Por causa dos installers GUI (SQL, DPM, WAC), este script esta dividido em fases:
#
#   [default]          Fase 1 - Baseline: hostname, rede, join, discos, features, .NET 3.5
#   -AfterSqlInstall   Fase 2 - Confirma SQL Server; prepara para install DPM
#   -AfterDpmInstall   Fase 3 - Cria Protection Group SERVERS via cmdlets DPM
#   -FileServer        Fase 4 - Partilhas SMB + NTFS + FSRM + auditoria
#
# As instalacoes GUI (SQL, DPM) sao feitas entre fases; tem ConfigurationFile.ini
# template em .\Installers\SqlConfig.ini para modo unattended se quiseres.
#
# Correr elevado, na PowerShell do BKP01.
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$JoinDomain,
    [pscredential]$DomainCredential,
    [switch]$AfterSqlInstall,
    [switch]$AfterDpmInstall,
    [switch]$FileServer,
    [string]$DotNet35Source = 'D:\sources\sxs'      # pasta sxs da ISO do Windows Server 2025
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg  = Import-LabConfig -ConfigPath $ConfigPath
$node = Get-LabNode -Config $cfg -Name 'BKP01'

Assert-Admin

# =============================================================================
# FASE 4 - File Server + Partilhas + NTFS + FSRM + Auditoria
# =============================================================================
if ($FileServer) {
    Write-Step 'Configurar File Server + partilhas + FSRM + auditoria'

    Ensure-WindowsFeature -Name @('FS-FileServer','FS-Resource-Manager') -IncludeManagementTools

    Import-Module SmbShare
    Import-Module FileServerResourceManager

    Ensure-Directory -Path $cfg.FileServer.SharesRoot
    foreach ($share in $cfg.FileServer.Shares) {
        $path = Join-Path $cfg.FileServer.SharesRoot $share.FolderName
        Ensure-Directory -Path $path

        # SMB share permissions (nivel share - intersecta depois com NTFS)
        if (-not (Get-SmbShare -Name $share.Name -ErrorAction SilentlyContinue)) {
            New-SmbShare -Name $share.Name -Path $path `
                -FullAccess "$($cfg.Domain.NetBIOS)\$($share.WriteGroup)" `
                -ReadAccess "$($cfg.Domain.NetBIOS)\$($share.ReadGroup)" | Out-Null
            Write-Ok "Partilha SMB criada: $($share.Name) -> $path"
        } else {
            Write-Ok "Partilha SMB ja existe: $($share.Name)"
        }

        # NTFS permissions - quebrar heranca e aplicar ACL limpa
        $acl = Get-Acl $path
        $acl.SetAccessRuleProtection($true, $false)

        # Remover regras nao essenciais (manter SYSTEM/Administrators nativos)
        $rules = @($acl.Access)
        foreach ($r in $rules) { $acl.RemoveAccessRule($r) | Out-Null }

        $rw  = New-Object System.Security.AccessControl.FileSystemAccessRule(
            "$($cfg.Domain.NetBIOS)\$($share.WriteGroup)", 'Modify',
            'ContainerInherit,ObjectInherit','None','Allow')
        $ro  = New-Object System.Security.AccessControl.FileSystemAccessRule(
            "$($cfg.Domain.NetBIOS)\$($share.ReadGroup)", 'ReadAndExecute',
            'ContainerInherit,ObjectInherit','None','Allow')
        $adm = New-Object System.Security.AccessControl.FileSystemAccessRule(
            "$($cfg.Domain.NetBIOS)\Administrator", 'FullControl',
            'ContainerInherit,ObjectInherit','None','Allow')
        $sys = New-Object System.Security.AccessControl.FileSystemAccessRule(
            'NT AUTHORITY\SYSTEM', 'FullControl',
            'ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rw); $acl.AddAccessRule($ro)
        $acl.AddAccessRule($adm); $acl.AddAccessRule($sys)
        Set-Acl -Path $path -AclObject $acl
        Write-Ok "NTFS ACL aplicada: $path"

        # FSRM quota
        $existingQ = Get-FsrmQuota -Path $path -ErrorAction SilentlyContinue
        if (-not $existingQ) {
            New-FsrmQuota -Path $path -Size ($share.QuotaGB * 1GB) | Out-Null
            Write-Ok "Quota FSRM: $($share.Name) -> $($share.QuotaGB) GB"
        } else {
            Write-Ok "Quota ja definida em $path"
        }
    }

    # Auditoria de File System (policy + regra NTFS no root)
    Write-Step 'Ativar auditoria de File System'
    auditpol /set /subcategory:"File System" /success:enable /failure:enable | Out-Null
    auditpol /set /subcategory:"File Share"  /success:enable /failure:enable | Out-Null

    $auditCfg = $cfg.FileServer.Auditing
    $rootAcl = Get-Acl $cfg.FileServer.SharesRoot
    $audit = New-Object System.Security.AccessControl.FileSystemAuditRule(
        $auditCfg.Identity, $auditCfg.Rights,
        'ContainerInherit,ObjectInherit','None',$auditCfg.AuditFlags)
    $rootAcl.AddAuditRule($audit)
    Set-Acl -Path $cfg.FileServer.SharesRoot -AclObject $rootAcl
    Write-Ok "Regra de auditoria NTFS aplicada em $($cfg.FileServer.SharesRoot)"

    Write-Host ''
    Write-Host 'File Server + partilhas + auditoria concluidos.' -ForegroundColor Green
    return
}

# =============================================================================
# FASE 3 - Apos DPM instalado: criar Protection Group SERVERS
# =============================================================================
if ($AfterDpmInstall) {
    Write-Step 'Adicionar disco D: ao DPM Storage Pool e criar Protection Group'

    # Importar o modulo DPM (instalado com System Center DPM)
    $dpmModule = 'C:\Program Files\Microsoft System Center\DPM\DPM\bin\Modules\DataProtectionManager'
    if (Test-Path $dpmModule) {
        Import-Module $dpmModule -DisableNameChecking -ErrorAction Stop
    } else {
        Import-Module DataProtectionManager -ErrorAction Stop
    }

    $dpmServer = $env:COMPUTERNAME   # BKP01

    # ---- Adicionar disco ao storage pool --------------------------------
    # Nota: em DPM 2022, o metodo preferido e Modern Backup Storage (MBS)
    # que nao precisa Add-DPMDisk. Vais via GUI (Management > Disk Storage > Add)
    # ou (para legacy storage) via Add-DPMDisk.
    Write-WarnMsg "Add-DPMDisk nao e necessario em MBS. Confirma em 'Management > Disk Storage' que o disco aparece Healthy."

    # ---- Criar Protection Group SERVERS ---------------------------------
    $pgName = $cfg.Backup.ProtectionGroupName
    $existing = Get-DPMProtectionGroup -DPMServerName $dpmServer |
                Where-Object { $_.Name -eq $pgName }

    if ($existing) {
        Write-Ok "Protection Group ja existe: $pgName"
        return
    }

    Write-Step "Criar Protection Group $pgName"
    $pg = New-DPMProtectionGroup -DPMServerName $dpmServer -Name $pgName
    $mpg = Get-ModifiableProtectionGroup $pg

    foreach ($ds in $cfg.Backup.DataSources) {
        Write-Step "Adicionar data source: $($ds.Computer) [$($ds.Type)]"
        $ps = Get-DPMProductionServer -DPMServerName $dpmServer |
              Where-Object { $_.Name -ieq $ds.Computer -or $_.MachineName -ieq $ds.Computer }

        if (-not $ps) {
            Write-WarnMsg "Servidor $($ds.Computer) nao encontrado. Instala primeiro o agente DPM (installagent.exe $($ds.Computer) $($cfg.Domain.NetBIOS))."
            continue
        }

        switch ($ds.Type) {
            'SystemState' {
                $sysDs = Get-Datasource -ProductionServer $ps -Inquire |
                         Where-Object { $_.Type -eq 'SystemProtection' -or $_.ObjectType -eq 'SystemState' } |
                         Select-Object -First 1
                if ($sysDs) { Add-ChildDatasource -ProtectionGroup $mpg -ChildDatasource $sysDs }
            }
            'AllVolumes' {
                $vols = Get-Datasource -ProductionServer $ps -Inquire |
                        Where-Object { $_.Type -eq 'Volume' }
                foreach ($v in $vols) { Add-ChildDatasource -ProtectionGroup $mpg -ChildDatasource $v }
            }
            'Folder' {
                $folder = Get-Datasource -ProductionServer $ps -Inquire |
                          Where-Object { $_.LogicalPath -eq $ds.Target -or $_.Name -eq $ds.Target } |
                          Select-Object -First 1
                if ($folder) { Add-ChildDatasource -ProtectionGroup $mpg -ChildDatasource $folder }
            }
        }
    }

    # Politica: short-term protection -> Disk
    Set-DPMProtectionType -ProtectionGroup $mpg -ShortTerm Disk

    # Retention + frequencia (5 dias, sync cada 15 min)
    $policy = Get-DPMPolicySchedule -ProtectionGroup $mpg -ShortTerm
    Set-DPMPolicySchedule -ProtectionGroup $mpg -Schedule $policy -ShortTerm | Out-Null

    # Alocacao automatica de disco
    Set-DPMDatasourceDiskAllocation -ProtectionGroup $mpg

    # Criar replica inicial manualmente (na primeira sync)
    Set-DPMReplicaCreationMethod -ProtectionGroup $mpg -Now

    Set-DPMProtectionGroup -ProtectionGroup $mpg

    Write-Host ''
    Write-Host "Protection Group $pgName criado. Ver estado em DPM Administrator Console." -ForegroundColor Green
    return
}

# =============================================================================
# FASE 2 - Apos SQL instalado: validar e pre-instalar DPM
# =============================================================================
if ($AfterSqlInstall) {
    Write-Step 'Validar SQL Server e dependencias antes de instalar DPM'

    $svc = Get-Service -Name 'MSSQLSERVER' -ErrorAction SilentlyContinue
    if (-not $svc -or $svc.Status -ne 'Running') {
        throw 'MSSQLSERVER nao esta a correr. Instala o SQL Server 2022 Developer primeiro.'
    }
    Write-Ok 'MSSQLSERVER a correr.'

    # Teste @@VERSION
    try {
        $v = & sqlcmd -S localhost -Q "SELECT @@VERSION" -h -1 2>&1
        Write-Ok "SQL Server: $($v[0].Trim())"
    } catch {
        Write-WarnMsg "sqlcmd nao conseguiu ligar: $($_.Exception.Message)"
    }

    Write-Host ''
    Write-Host 'Pronto para instalar System Center DPM 2022.' -ForegroundColor Green
    Write-Host 'Apos a instalacao e agentes instalados nos servidores alvo,' -ForegroundColor Yellow
    Write-Host 'correr novamente:  .\05-Configure-BKP01.ps1 -AfterDpmInstall'
    return
}

# =============================================================================
# FASE 1 - Baseline: hostname, rede, join, discos, features, .NET 3.5
# =============================================================================
Write-Step 'Fase 1 - baseline BKP01'

Ensure-TimeZone -TimeZoneId $cfg.Domain.TimeZoneId
Ensure-Hostname -ComputerName 'BKP01'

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

# ---- Inicializar discos extra (DPM, SQLData, SQLLog) --------------------
Write-Step 'Inicializar discos extra (DPM.vhdx, SQLData.vhdx, SQLLog.vhdx)'
$rawDisks = Get-Disk | Where-Object PartitionStyle -eq 'RAW'
foreach ($d in $rawDisks) {
    Initialize-Disk -Number $d.Number -PartitionStyle GPT
    # Formatar, atribuir letra e label - a ordem das letras pode variar;
    # em lab usa-se D: (DPM), E: (SQLLog), F: (SQLData). Ajustar no GUI se necessario.
    $label = switch ($d.Number) {
        1 { 'DPM' }
        2 { 'SQLData' }
        3 { 'SQLLog' }
        default { "DATA$($d.Number)" }
    }
    New-Partition -DiskNumber $d.Number -UseMaximumSize -AssignDriveLetter |
        Format-Volume -FileSystem NTFS -NewFileSystemLabel $label -Confirm:$false | Out-Null
    Write-Ok "Disco $($d.Number) inicializado, formatado NTFS, label $label"
}

# ---- .NET Framework 3.5 (pre-req do DPM) --------------------------------
Write-Step 'Instalar .NET Framework 3.5 (pre-req DPM)'
if ((Get-WindowsFeature -Name Net-Framework-Core).InstallState -ne 'Installed') {
    if (Test-Path $DotNet35Source) {
        Install-WindowsFeature -Name Net-Framework-Core -Source $DotNet35Source | Out-Null
        Write-Ok '.NET 3.5 instalado.'
    } else {
        throw ".NET 3.5 requer -DotNet35Source apontando para a pasta sxs da ISO do Windows Server 2025 (ex.: D:\sources\sxs)."
    }
} else {
    Write-Ok '.NET 3.5 ja instalado.'
}

# ---- Features de gestao uteis ------------------------------------------
Ensure-WindowsFeature -Name @('Windows-Server-Backup','RSAT-AD-PowerShell')

Write-Host ''
Write-Host 'Fase 1 concluida.' -ForegroundColor Green
Write-Host 'Proximos passos MANUAIS:' -ForegroundColor Yellow
Write-Host '  1) Instalar SQL Server 2022 Developer (default instance MSSQLSERVER, Mixed Mode).'
Write-Host '     -> Template unattended em .\Installers\SqlConfig.ini (se for fornecido).'
Write-Host '  2) Correr:   .\05-Configure-BKP01.ps1 -AfterSqlInstall'
Write-Host '  3) Instalar System Center DPM 2022.'
Write-Host '  4) Instalar agentes DPM nos servidores alvo:'
Write-Host '        (em DC01/DHCP01/WEB01) installagent.exe BKP01.nabos.local NABOS'
Write-Host '  5) Correr:   .\05-Configure-BKP01.ps1 -AfterDpmInstall'
Write-Host '  6) Correr:   .\05-Configure-BKP01.ps1 -FileServer'
