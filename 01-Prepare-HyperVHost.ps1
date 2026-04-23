#
# 01-Prepare-HyperVHost.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Preparacao do host Hyper-V:
#   - Feature Hyper-V + tools
#   - vSwitch-Internal (Private)   - liga todas as VMs entre si
#   - vSwitch-External (External)  - liga o DC01 a rede fisica do host (sai para Internet)
#   - Cria as 5 VMs do relatorio (DC01, DHCP01, WEB01, BKP01, ZBX01)
#   - Adiciona segunda NIC ao DC01 no vSwitch-External
#   - Checkpoint base opcional (-CreateCheckpoints)
#
# Correr UMA vez no host Hyper-V, elevado.
# Apos o script, instala-se o SO em cada VM e arrancam-se os scripts internos (02..10).
#
# Parametros:
#   -PhysicalNicName   Nome da placa fisica do host a usar no vSwitch-External
#                      (obrigatorio a nao ser que o switch ja exista).
#   -VMRootPath        Pasta onde as VMs ficam.     Default: D:\Hyper-V\VMs
#   -VHDRootPath       Pasta onde os VHDX ficam.    Default: D:\Hyper-V\VHDX
#   -IsoFolder         Pasta com as ISOs (so para referencia - nao anexamos ISOs aqui).
#   -CreateCheckpoints Tira snapshot 'base-limpo' em cada VM apos criacao.
#

[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$PhysicalNicName,
    [string]$VMRootPath     = 'D:\Hyper-V\VMs',
    [string]$VHDRootPath    = 'D:\Hyper-V\VHDX',
    [string]$IsoFolder      = 'D:\Hyper-V\ISOs',
    [switch]$CreateCheckpoints
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

Assert-Admin
Write-Step 'Preparar host Hyper-V para Projeto Final 0636 / nabos.local'

# -----------------------------------------------------------------------------
# Feature Hyper-V + pastas
# -----------------------------------------------------------------------------
Ensure-WindowsFeature -Name @('Hyper-V') -IncludeManagementTools
Ensure-Directory -Path $VMRootPath
Ensure-Directory -Path $VHDRootPath
Ensure-Directory -Path $IsoFolder

# -----------------------------------------------------------------------------
# Ensure-VMSwitch - idempotente
# -----------------------------------------------------------------------------
function Ensure-VMSwitch {
    param(
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('Private','Internal','External')]$Type = 'Private',
        [string]$NetAdapterName
    )

    $existing = Get-VMSwitch -Name $Name -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Ok "vSwitch ja existe: $Name ($($existing.SwitchType))"
        return
    }

    switch ($Type) {
        'External' {
            if (-not $NetAdapterName) {
                throw "vSwitch External '$Name' requer -NetAdapterName (placa fisica do host)."
            }
            New-VMSwitch -Name $Name -NetAdapterName $NetAdapterName -AllowManagementOS $true | Out-Null
        }
        'Internal' { New-VMSwitch -Name $Name -SwitchType Internal | Out-Null }
        'Private'  { New-VMSwitch -Name $Name -SwitchType Private  | Out-Null }
    }
    Write-Ok "vSwitch criado: $Name ($Type)"
}

# -----------------------------------------------------------------------------
# Ensure-LabVM - cria a VM (se nao existir), adiciona NICs extra, discos extra
# -----------------------------------------------------------------------------
function Ensure-LabVM {
    param([hashtable]$Node)

    $name = $Node.Name
    $vm = Get-VM -Name $name -ErrorAction SilentlyContinue
    if (-not $vm) {
        $primarySwitch = $Node.VMSwitches[0]
        $vhdPath = Join-Path $VHDRootPath ("$name.vhdx")

        New-VM -Name $name `
            -Generation 2 `
            -MemoryStartupBytes ($Node.MemoryMB * 1MB) `
            -NewVHDPath $vhdPath `
            -NewVHDSizeBytes ($Node.DiskGB * 1GB) `
            -Path $VMRootPath `
            -SwitchName $primarySwitch | Out-Null

        Set-VMProcessor -VMName $name -Count $Node.CPU

        # Ubuntu (ZBX01) - desligar Secure Boot para bootar a ISO
        if ($Node.OS -like 'Ubuntu*') {
            Set-VMFirmware -VMName $name -EnableSecureBoot Off
        }

        Write-Ok "VM criada: $name  ($($Node.MemoryMB)MB / $($Node.DiskGB)GB / $primarySwitch)"
    } else {
        Write-Ok "VM ja existe: $name"
    }

    # NICs extra (ex.: DC01 tem 2 switches)
    $existingAdapters = Get-VMNetworkAdapter -VMName $name
    foreach ($switchName in $Node.VMSwitches) {
        $linked = $existingAdapters | Where-Object SwitchName -eq $switchName
        if (-not $linked) {
            Add-VMNetworkAdapter -VMName $name -SwitchName $switchName -Name "$switchName-NIC"
            Write-Ok "NIC extra adicionada a $name em $switchName"
        }
    }

    # Discos extra (ex.: BKP01 tem DPM.vhdx, SQLData.vhdx, SQLLog.vhdx)
    if ($Node.ContainsKey('ExtraDisks') -and $Node.ExtraDisks) {
        foreach ($disk in $Node.ExtraDisks) {
            $diskPath = Join-Path $VHDRootPath ("$name-$($disk.Name).vhdx")
            if (-not (Test-Path -LiteralPath $diskPath)) {
                New-VHD -Path $diskPath -SizeBytes ($disk.SizeGB * 1GB) -Dynamic | Out-Null
                Write-Ok "VHDX criado: $($disk.Name) ($($disk.SizeGB)GB)"
            }
            # anexa se ainda nao estiver
            $attached = Get-VMHardDiskDrive -VMName $name | Where-Object { $_.Path -eq $diskPath }
            if (-not $attached) {
                Add-VMHardDiskDrive -VMName $name -Path $diskPath
                Write-Ok "Disco anexado a ${name}: $($disk.Name)"
            }
        }
    }

    if ($CreateCheckpoints) {
        $cp = Get-VMSnapshot -VMName $name -ErrorAction SilentlyContinue | Where-Object Name -eq 'base-limpo'
        if (-not $cp) {
            Checkpoint-VM -Name $name -SnapshotName 'base-limpo' | Out-Null
            Write-Ok "Checkpoint base-limpo criado em $name"
        }
    }
}

# -----------------------------------------------------------------------------
# Criar switches
# -----------------------------------------------------------------------------
Write-Step 'A criar vSwitches'
Ensure-VMSwitch -Name $cfg.Network.InternalSwitch -Type 'Private'

# vSwitch-External so se ainda nao existir e -PhysicalNicName foi dado
if (-not (Get-VMSwitch -Name $cfg.Network.ExternalSwitch -ErrorAction SilentlyContinue)) {
    if (-not $PhysicalNicName) {
        Write-WarnMsg "vSwitch-External nao existe e -PhysicalNicName nao foi dado."
        Write-WarnMsg "Cria manualmente o vSwitch-External (External, placa fisica com Internet), ou volta a correr este script com -PhysicalNicName '<nome-da-placa>'."
    } else {
        Ensure-VMSwitch -Name $cfg.Network.ExternalSwitch -Type 'External' -NetAdapterName $PhysicalNicName
    }
} else {
    Write-Ok "vSwitch ja existe: $($cfg.Network.ExternalSwitch)"
}

# -----------------------------------------------------------------------------
# Criar VMs
# -----------------------------------------------------------------------------
Write-Step 'A criar/validar VMs'
foreach ($node in $cfg.Nodes) {
    Ensure-LabVM -Node $node
}

Write-Host ''
Write-Host 'Preparacao do host Hyper-V concluida.' -ForegroundColor Green
Write-Host 'Proximos passos:' -ForegroundColor Yellow
Write-Host '  1) Instalar Windows Server 2025 em DC01, DHCP01, WEB01, BKP01 (ISOs em $IsoFolder).'
Write-Host '  2) Instalar Ubuntu 22.04 em ZBX01.'
Write-Host '  3) Dentro de cada VM, correr o respetivo script (02..07).'
