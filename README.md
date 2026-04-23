# Projeto 0636 — Infraestrutura IT em Laboratório

Laboratório de infraestrutura Windows Server construído sobre VMware Workstation, com Active Directory, DHCP, IIS e backup centralizado via System Center DPM 2022.

---

## Visão Geral

Este projeto documenta a implementação de um ambiente de infraestrutura IT completo em laboratório, com quatro servidores virtuais no domínio `nabos.local`. O objetivo foi cobrir os pilares fundamentais de uma infraestrutura Windows: identidade, rede, serviços web e backup.

---

## Arquitetura

```
nabos.local
├── DC01DNS   — Domain Controller, DNS, DHCP
├── DHCP01    — Servidor DHCP secundário
├── WEB01     — Servidor Web IIS  (C:\Sites)
└── BKP01     — Servidor de Backup (System Center DPM 2022)
```

### Requisitos de Hardware (por VM)

| Recurso | Valor |
|---|---|
| vCPUs | 2 |
| RAM | 4 GB |
| Hipervisor | VMware Workstation |
| Sistema Operativo | Windows Server 2025 |

---

## Componentes Implementados

### DC01DNS — Active Directory, DNS e DHCP
- Domínio `nabos.local` promovido com AD DS
- Zonas DNS diretas e inversas configuradas
- Servidor DHCP com scope dedicado à rede do laboratório
- OUs estruturadas: `Servidores`, `Domain Controllers`, `Utilizadores`

### DHCP01 — Servidor DHCP
- Papel DHCP instalado e autorizado no AD
- Failover/redundância com DC01DNS

### WEB01 — IIS Web Server
- Internet Information Services instalado
- Sites publicados em `C:\Sites`
- Planeado: instalação de Zabbix Server para monitorização

### BKP01 — System Center DPM 2022
- SQL Server 2022 Standard como backend (instância `MSSQLSERVER`)
  - Dados em `E:\MSSQL\` (~40 GB)
  - Storage Pool DPM em `D:\` (~80 GB)
- Grupo de Proteção **SERVERS** com as seguintes origens:
  - DC01 — Pasta de ficheiros
  - DC01 — System State (Active Directory)
  - DHCP01 — System State
  - WEB01 — `C:\Sites`
- Todos os data sources em estado **OK** após Consistency Check concluído

---

## Políticas de Grupo (GPO)

| GPO | OUs Ligadas | Regras |
|---|---|---|
| `DPM_Ports` | Servidores, Domain Controllers | Inbound TCP 135, 445, 5718, 5719 |

---

## Problemas Encontrados e Resoluções

| Problema | Causa | Resolução |
|---|---|---|
| Login `sa` inativo no SQL | SQL instalado sem Mixed Mode | Ativar via T-SQL + corrigir `LoginMode=2` no registo |
| `Restart-Service MSSQLSERVER` falha | Dependências ativas | Usar flag `-Force` |
| Push do agente DPM para DHCP01 falha (erro 337) | Firewall / conectividade | Instalar `installagent.exe BKP01.nabos.local NABOS` diretamente no DHCP01 |
| Erro de replicação DPM (ID 31209) | VSS Writer ausente | Instalar Windows Server Backup em DC01 e DHCP01 |
| Porta 5719 bloqueada no DHCP01 | Regra de firewall inexistente | Criar regra manual de entrada para TCP 5719 |
| Consistency Check falha (erro 902) | Esgotamento de recursos do host | Reduzir operações simultâneas de backup no laboratório |

---

## Lições Aprendidas

- O **DC01 deve ser o primeiro VM a arrancar** — a autenticação AD é exigida por todos os outros serviços
- Em ambientes com recursos limitados, operações de backup simultâneas podem causar desconexões que parecem erros de aplicação
- O DPM 2022 alterou a navegação da consola: o acesso a **Management > Agents** faz-se pelo botão **Add** no ribbon
- `Initialize-Disk` pode ser ignorado quando o hipervisor já inicializou os discos em GPT — usar diretamente `New-Partition` + `Format-Volume`

---

## Estado Atual

| Componente | Estado |
|---|---|
| Active Directory / DNS / DHCP | Completo |
| IIS Web Server | Completo |
| DPM 2022 + SQL Server 2022 | Completo |
| Grupo de Proteção SERVERS | Completo — todos os data sources OK |
| GPO DPM_Ports | Completo |
| Conta de serviço `SVC-DPM` | Pendente |
| Zabbix Server (monitorização) | Planeado — WEB01 |

---

## Próximos Passos

1. Criar conta de serviço dedicada `SVC-DPM` na OU `Utilizadores`
2. Instalar e configurar **Zabbix Server** em WEB01 para monitorização de todos os servidores do domínio

---

## Tecnologias Utilizadas

- Windows Server 2025
- Active Directory Domain Services
- DNS Server / DHCP Server
- Internet Information Services (IIS)
- System Center Data Protection Manager 2022
- SQL Server 2022 Standard
- VMware Workstation
- Group Policy Management (GPO)

---

## Autor

Projeto desenvolvido como laboratório de infraestrutura IT para fins de aprendizagem e apresentação.
