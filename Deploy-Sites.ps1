#
# Deploy-Sites.ps1
# Projeto Final 0636/0638 - nabos.local
#
# Copia conteudo estatico para C:\Sites\www e C:\Sites\intranet.
#
# Estrutura esperada em -SourceRoot:
#   <SourceRoot>\www.nabos.local\*
#   <SourceRoot>\www.intranet.nabos.local\*
#
# (Os nomes das subpastas correspondem ao campo 'Name' em LabConfig.psd1 > IIS.Sites)
#

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceRoot,
    [string]$ConfigPath
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\Configs\LabConfig.psd1'
}

. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Import-LabConfig -ConfigPath $ConfigPath

Assert-Admin

if (-not (Test-Path -LiteralPath $SourceRoot)) {
    throw "SourceRoot nao encontrado: $SourceRoot"
}

foreach ($site in $cfg.IIS.Sites) {
    $source = Join-Path $SourceRoot $site.Name
    if (-not (Test-Path -LiteralPath $source)) {
        Write-WarnMsg "Saltado $($site.Name): pasta de origem em falta ($source)."
        continue
    }

    Ensure-Directory -Path $site.Path
    Copy-Item -Path (Join-Path $source '*') -Destination $site.Path -Recurse -Force
    Write-Ok "Conteudo publicado em $($site.Name) -> $($site.Path)"
}

# Reciclar app pools (inocuo se default)
try {
    Import-Module WebAdministration -ErrorAction SilentlyContinue
    Get-ChildItem IIS:\AppPools | ForEach-Object {
        Restart-WebAppPool -Name $_.Name -ErrorAction SilentlyContinue
    }
    Write-Ok 'App pools reciclados.'
} catch { }

Write-Host 'Deploy concluido.' -ForegroundColor Green
