#
# LabConfig.psd1
# Projeto Final 0636/0638 - nabos.local
#
# Ficheiro de configuracao central. Todos os scripts leem daqui para evitar
# strings magicas espalhadas. Editar este ficheiro e, em teoria, reconfigurar
# o lab inteiro.
#
# Carregado via: Import-PowerShellDataFile (no Common.ps1 -> Import-LabConfig)
#

@{

    # ---------------------------------------------------------------------
    # Dominio / floresta
    # ---------------------------------------------------------------------
    Domain = @{
        Name          = 'nabos.local'
        NetBIOS       = 'NABOS'
        TimeZoneId    = 'GMT Standard Time'
        # Caminhos AD DS (Sessao 1 - requisito do professor: SYSVOL em E:)
        SysvolPath    = 'E:\WINDOWS\SYSVOL'
        DatabasePath  = 'E:\WINDOWS\NTDS'
        LogPath       = 'E:\WINDOWS\NTDS'
    }

    # ---------------------------------------------------------------------
    # Rede interna - sub-rede 172.16.0.0/24
    # DC01 faz NAT; unica saida para o exterior.
    # ---------------------------------------------------------------------
    Network = @{
        Subnet            = '172.16.0.0/24'
        PrefixLength      = 24
        Gateway           = '172.16.0.10'     # DC01 (NAT gateway)
        PrimaryDNS        = '172.16.0.10'     # DC01 (DNS)
        InternalSwitch    = 'vSwitch-Internal'   # liga todas as VMs
        ExternalSwitch    = 'vSwitch-External'   # binda a placa fisica do host
        NatName           = 'LabNAT'
    }

    # ---------------------------------------------------------------------
    # Maquinas virtuais
    #   PrimaryIP: IP na rede interna 172.16.0.0/24
    #   VMSwitches: primeiro e o da interface principal
    # ---------------------------------------------------------------------
    Nodes = @(
        @{
            Name         = 'DC01'
            Role         = 'AD DS + DNS + NAT'
            OS           = 'Windows Server 2025'
            PrimaryIP    = '172.16.0.10'
            PrefixLength = 24
            Gateway      = $null         # e o proprio gateway
            DNS          = '127.0.0.1'   # resolve-se a si
            MemoryMB     = 4096
            DiskGB       = 60
            VMSwitches   = @('vSwitch-Internal', 'vSwitch-External')  # dual-homed
            CPU          = 2
        }
        @{
            Name         = 'DHCP01'
            Role         = 'DHCP Server'
            OS           = 'Windows Server 2025'
            PrimaryIP    = '172.16.0.20'
            PrefixLength = 24
            Gateway      = '172.16.0.10'
            DNS          = '172.16.0.10'
            MemoryMB     = 2048
            DiskGB       = 40
            VMSwitches   = @('vSwitch-Internal')
            CPU          = 2
        }
        @{
            Name         = 'WEB01'
            Role         = 'IIS + HTTPS + SNI'
            OS           = 'Windows Server 2025'
            PrimaryIP    = '172.16.0.30'
            PrefixLength = 24
            Gateway      = '172.16.0.10'
            DNS          = '172.16.0.10'
            MemoryMB     = 2048
            DiskGB       = 40
            VMSwitches   = @('vSwitch-Internal')
            CPU          = 2
        }
        @{
            Name         = 'BKP01'
            Role         = 'DPM 2022 + SQL Server + File Server + WAC'
            OS           = 'Windows Server 2025'
            PrimaryIP    = '172.16.0.40'
            PrefixLength = 24
            Gateway      = '172.16.0.10'
            DNS          = '172.16.0.10'
            MemoryMB     = 4096
            DiskGB       = 60           # disco do SO
            ExtraDisks   = @(
                @{ Name = 'DPM';    SizeGB = 80; Label = 'DPM'    }
                @{ Name = 'SQLData';SizeGB = 40; Label = 'SQLData'}
                @{ Name = 'SQLLog'; SizeGB = 20; Label = 'SQLLog' }
            )
            VMSwitches   = @('vSwitch-Internal')
            CPU          = 2
        }
        @{
            Name         = 'ZBX01'
            Role         = 'Zabbix 7.0 via Docker'
            OS           = 'Ubuntu 22.04 LTS'
            PrimaryIP    = '172.16.0.50'
            PrefixLength = 24
            Gateway      = '172.16.0.10'
            DNS          = '172.16.0.10'
            MemoryMB     = 3072
            DiskGB       = 40
            VMSwitches   = @('vSwitch-Internal')
            CPU          = 2
        }
    )

    # ---------------------------------------------------------------------
    # DNS - zona nabos.local + zona filho intranet.nabos.local
    # Criados manualmente no dnsmgmt.msc na Sessao 1; codigo equivalente
    # no Script 02 (-PostPromotion).
    # ---------------------------------------------------------------------
    DNS = @{
        ZoneName = 'nabos.local'
        ARecords = @(
            @{ Name = 'dc01';     Address = '172.16.0.10' }
            @{ Name = 'dhcp01';   Address = '172.16.0.20' }
            @{ Name = 'web01';    Address = '172.16.0.30' }
            @{ Name = 'bkp01';    Address = '172.16.0.40' }
            @{ Name = 'zbx01';    Address = '172.16.0.50' }
            @{ Name = 'www';      Address = '172.16.0.30' }  # -> WEB01
            @{ Name = 'intranet'; Address = '172.16.0.30' }  # -> WEB01
        )
        ChildZones = @(
            @{
                Name     = 'intranet.nabos.local'
                ARecords = @(
                    @{ Name = 'www'; Address = '172.16.0.30' }
                )
            }
        )
    }

    # ---------------------------------------------------------------------
    # DHCP - escopo VLAN20 simplificado (uma so sub-rede)
    # ---------------------------------------------------------------------
    DHCP = @{
        ScopeName = 'LAB-nabos-172.16.0.0'
        ScopeId   = '172.16.0.0'
        StartIP   = '172.16.0.100'
        EndIP     = '172.16.0.200'
        Subnet    = '255.255.255.0'
        Gateway   = '172.16.0.10'
        DNS       = '172.16.0.10'
        Domain    = 'nabos.local'
        LeaseDays = 8
    }

    # ---------------------------------------------------------------------
    # IIS (WEB01) - dois sites, HTTPS + SNI, certs self-signed
    # ---------------------------------------------------------------------
    IIS = @{
        SitesRoot = 'C:\Sites'
        Sites = @(
            @{
                Name     = 'www.nabos.local'
                HostName = 'www.nabos.local'
                Path     = 'C:\Sites\www'
                CertDns  = 'www.nabos.local'
            }
            @{
                Name     = 'www.intranet.nabos.local'
                HostName = 'www.intranet.nabos.local'
                Path     = 'C:\Sites\intranet'
                CertDns  = 'www.intranet.nabos.local'
            }
        )
    }

    # ---------------------------------------------------------------------
    # Active Directory - OUs, grupos, contas de servico
    # Grupos simplificados (Sessao 2): Grupo_RW e Grupo_RO para todas as partilhas
    # ---------------------------------------------------------------------
    ActiveDirectory = @{
        OUs    = @('Utilizadores', 'Grupos', 'Servidores')
        Groups = @(
            @{ Name = 'Grupo_RW'; Description = 'Leitura-escrita nas partilhas SMB' }
            @{ Name = 'Grupo_RO'; Description = 'Leitura nas partilhas SMB' }
        )
        ServiceAccounts = @(
            @{
                Name       = 'SVC-DPM'
                UPN        = 'SVC-DPM@nabos.local'
                Path       = 'OU=Utilizadores,DC=nabos,DC=local'
                Memberships = @('Domain Admins')   # necessario em lab para agent push
            }
        )

        PasswordPolicy = @{
            MinLength          = 12
            ComplexityEnabled  = $true
            MaxPasswordAgeDays = 90
            MinPasswordAgeDays = 1
            HistoryCount       = 24
            LockoutThreshold   = 5
            LockoutDurationMin = 30
            LockoutWindowMin   = 30
        }

        ScreensaverGPO = @{
            Name        = 'GPO_Screensaver'
            TimeoutSecs = 900      # 15 min
            Secure      = $true
        }
    }

    # ---------------------------------------------------------------------
    # File Server (BKP01) - partilhas SMB + quotas FSRM
    # ---------------------------------------------------------------------
    FileServer = @{
        SharesRoot = 'C:\Partilhas'
        Shares = @(
            @{ Name = 'RH';      FolderName = 'RH';      QuotaGB = 20;  ReadGroup = 'Grupo_RO'; WriteGroup = 'Grupo_RW' }
            @{ Name = 'IT';      FolderName = 'IT';      QuotaGB = 50;  ReadGroup = 'Grupo_RO'; WriteGroup = 'Grupo_RW' }
            @{ Name = 'Publico'; FolderName = 'Publico'; QuotaGB = 100; ReadGroup = 'Grupo_RO'; WriteGroup = 'Grupo_RW' }
        )
        Auditing = @{
            Identity    = 'Everyone'
            Rights      = 'ReadData,WriteData,Delete'
            AuditFlags  = 'Success,Failure'
        }
    }

    # ---------------------------------------------------------------------
    # Backup - DPM 2022 (sem wbadmin)
    # Os wbadmin agendados do plano original foram substituidos pelo Protection Group do DPM.
    # ---------------------------------------------------------------------
    Backup = @{
        Method              = 'SystemCenterDPM2022'
        SqlInstance         = 'MSSQLSERVER'
        SqlSaPassword       = 'Formacao2026'    # Lab - NAO replicar em producao
        SqlDataPath         = 'D:\MSSQL\Data'
        SqlLogPath          = 'E:\MSSQL\Log'
        SqlTempDB           = 'D:\MSSQL\TempDB'
        ProtectionGroupName = 'SERVERS'
        RetentionDays       = 5
        SyncMinutes         = 15
        DpmPortsGpoName     = 'DPM_Ports'
        DpmPortsTcp         = @(135, 445, 5718, 5719)
        DataSources = @(
            @{ Computer = 'DC01.nabos.local';    Type = 'AllVolumes'; Target = 'C:\'   }
            @{ Computer = 'DC01.nabos.local';    Type = 'SystemState' }
            @{ Computer = 'DHCP01.nabos.local';  Type = 'SystemState' }
            @{ Computer = 'WEB01.nabos.local';   Type = 'Folder';     Target = 'C:\Sites' }
        )
    }

    # ---------------------------------------------------------------------
    # Monitorizacao - Zabbix 7.0 em Docker no ZBX01
    # ---------------------------------------------------------------------
    Monitoring = @{
        Server          = 'ZBX01'
        ServerIP        = '172.16.0.50'
        WebPort         = 8080
        AgentPort       = 10050
        ServerPort      = 10051
        ComposeStackDir = '/home/labadmin/zabbix'
        ZabbixImage     = 'zabbix/zabbix-server-mysql:ubuntu-7.0-latest'
        ZabbixWebImage  = 'zabbix/zabbix-web-apache-mysql:ubuntu-7.0-latest'
        MySqlImage      = 'mysql:8.0'
        DbName          = 'zabbix'
        DbUser          = 'zabbix'
        DbPassword      = 'Formacao2026'
        DbRootPassword  = 'Formacao2026root'
        PhpTZ           = 'Europe/Lisbon'
        AgentTemplate   = 'Windows by Zabbix agent'
        WindowsHosts    = @('DC01', 'DHCP01', 'WEB01', 'BKP01')
    }

    # ---------------------------------------------------------------------
    # Seguranca (GPO_Seguranca_Base) - firewall + auditoria avancada
    # ---------------------------------------------------------------------
    Security = @{
        BaseGpoName = 'GPO_Seguranca_Base'
        LinkTarget  = 'OU=Servidores,DC=nabos,DC=local'
        AuditSubcategories = @(
            @{ Sub = 'Credential Validation';     Mode = 'Success,Failure' }
            @{ Sub = 'User Account Management';   Mode = 'Success,Failure' }
            @{ Sub = 'Logon';                     Mode = 'Success,Failure' }
            @{ Sub = 'File System';               Mode = 'Success,Failure' }
            @{ Sub = 'File Share';                Mode = 'Success,Failure' }
        )
        DetectSuspiciousLogins = @{
            WindowMinutes = 30
            Threshold     = 10
        }
    }

    # ---------------------------------------------------------------------
    # Windows Admin Center (BKP01)
    # ---------------------------------------------------------------------
    WAC = @{
        Host          = 'BKP01'
        Port          = 6516     # alternativa oficial quando 443 ocupada
        AllowedSubnet = '172.16.0.0/24'
    }

    # ---------------------------------------------------------------------
    # Cliente (CL01) - Windows 10/11, IP via DHCP
    # ---------------------------------------------------------------------
    Client = @{
        Name     = 'CL01'
        OS       = 'Windows 10/11'
        JoinMode = 'DHCP'
    }
}
