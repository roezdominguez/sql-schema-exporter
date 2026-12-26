<#
.SYNOPSIS
    Prueba de ida y vuelta: crea una base con casos difíciles, la exporta, la recrea desde el script
    exportado y compara las dos objeto por objeto. Sale con código 1 si hay alguna diferencia.
.EXAMPLE
    .\tests\sqlserver\Probar-IdaYVuelta.ps1 -Servidor '.\SQLEXPRESS' -ConfiarCertificado
#>
param(
    [string]$Servidor = 'localhost',
    [pscredential]$Credencial,
    [switch]$ConfiarCertificado
)
$ErrorActionPreference = 'Stop'
$aqui = $PSScriptRoot
$raiz = Split-Path (Split-Path $aqui -Parent) -Parent
$salida = Join-Path ([IO.Path]::GetTempPath()) ("export-prueba-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$origen = 'EXPORT_PRUEBA_ORIGEN'
$copia = 'EXPORT_PRUEBA_COPIA'

function Sqlcmd-Args([string]$base) {
    $a = @('-S', $Servidor, '-b', '-f', '65001')
    if ($ConfiarCertificado) { $a += '-C' }
    if ($base) { $a += @('-d', $base) }
    if ($Credencial) { $a += @('-U', $Credencial.UserName, '-P', $Credencial.GetNetworkCredential().Password) } else { $a += '-E' }
    return $a
}

function Ejecutar([string]$base, [string]$archivo, [switch]$QuotedIdentifier) {
    $a = Sqlcmd-Args $base
    if ($QuotedIdentifier) { $a += '-I' }
    & sqlcmd @a -i $archivo
    if ($LASTEXITCODE -ne 0) { throw "sqlcmd falló al ejecutar $archivo en $base" }
}

function Consulta([string]$texto) {
    $a = Sqlcmd-Args 'master'
    & sqlcmd @a -Q $texto | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "sqlcmd falló: $texto" }
}

function Huella([string]$base) {
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = $Servidor; $b['Initial Catalog'] = $base; $b['Encrypt'] = $true
    $b['TrustServerCertificate'] = [bool]$ConfiarCertificado
    if ($Credencial) {
        $clave = $Credencial.Password.Copy(); $clave.MakeReadOnly()
        $cn = New-Object System.Data.SqlClient.SqlConnection($b.ConnectionString, (New-Object System.Data.SqlClient.SqlCredential($Credencial.UserName, $clave)))
    } else {
        $b['Integrated Security'] = $true
        $cn = New-Object System.Data.SqlClient.SqlConnection($b.ConnectionString)
    }
    $cn.Open()
    try {
        $cmd = $cn.CreateCommand()
        $cmd.CommandText = [IO.File]::ReadAllText((Join-Path $aqui 'huella.sql'))
        $r = $cmd.ExecuteReader()
        $lista = New-Object System.Collections.Generic.List[string]
        while ($r.Read()) { $lista.Add([string]$r[0]) }
        return , $lista
    } finally { $cn.Dispose() }
}

function Borrar([string]$base) {
    Consulta "IF DB_ID('$base') IS NOT NULL BEGIN ALTER DATABASE [$base] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$base]; END"
}

try {
    Write-Host '1. Creando la base de origen con casos difíciles' -ForegroundColor Cyan
    Borrar $origen; Borrar $copia
    Consulta "CREATE DATABASE [$origen] COLLATE Modern_Spanish_CI_AS"
    Ejecutar $origen (Join-Path $aqui 'caso-complejo.sql') -QuotedIdentifier

    Write-Host '2. Exportando' -ForegroundColor Cyan
    $parametros = @{ SqlServidor = $Servidor; SqlBases = $origen; Salida = $salida; SqlConfiarCertificado = $ConfiarCertificado }
    if ($Credencial) { $parametros.SqlCredencial = $Credencial }
    & (Join-Path $raiz 'Exportar-Estructuras.ps1') @parametros
    $script = Get-ChildItem $salida -Recurse -Filter estructura.sql | Select-Object -First 1
    if (-not $script) { throw 'El exportador no generó estructura.sql' }

    Write-Host '3. Recreando en una base vacía con sqlcmd (sin -I, como lo haría un usuario)' -ForegroundColor Cyan
    Consulta "CREATE DATABASE [$copia] COLLATE Modern_Spanish_CI_AS"
    Ejecutar $copia $script.FullName

    Write-Host '4. Comparando objeto por objeto' -ForegroundColor Cyan
    $a = Huella $origen
    $b = Huella $copia
    if ($a.Count -eq 0) { throw 'La huella del origen está vacía: la comparación no sería válida' }
    $a | Group-Object { ($_ -split ' ')[0] } | Sort-Object Name | ForEach-Object { '   {0,-8} {1}' -f $_.Name, $_.Count } | Write-Host
    $diferencias = @(Compare-Object @($a) @($b))
    if ($diferencias.Count -gt 0) {
        $diferencias | ForEach-Object { Write-Host "   $($_.SideIndicator) $($_.InputObject)" -ForegroundColor Red }
        throw "$($diferencias.Count) diferencias entre el origen y la copia"
    }
    Write-Host "OK: $($a.Count) elementos idénticos" -ForegroundColor Green
} finally {
    Borrar $origen; Borrar $copia
    Remove-Item $salida -Recurse -Force -ErrorAction SilentlyContinue
}
