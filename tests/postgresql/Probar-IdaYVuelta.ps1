<#
.SYNOPSIS
    Prueba de ida y vuelta en PostgreSQL: crea una base con casos difíciles, la exporta, la recrea desde
    el script y compara las dos. La contraseña se toma de $env:PGPASSWORD.
.EXAMPLE
    $env:PGPASSWORD = '...'; .\tests\postgresql\Probar-IdaYVuelta.ps1 -PgHost 127.0.0.1 -PgPuerto 5432
#>
param(
    [string]$PgHost = '127.0.0.1',
    [int]$PgPuerto = 5432,
    [string]$PgUsuario = 'postgres',
    [string]$PgBin
)
$ErrorActionPreference = 'Stop'
if (-not $env:PGPASSWORD) { throw 'Definir $env:PGPASSWORD antes de correr la prueba.' }
$aqui = $PSScriptRoot
$raiz = Split-Path (Split-Path $aqui -Parent) -Parent
$salida = Join-Path ([IO.Path]::GetTempPath()) ("export-prueba-pg-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$origen = 'export_prueba_origen'
$copia = 'export_prueba_copia'

if (-not $PgBin) {
    $cmd = Get-Command psql -ErrorAction SilentlyContinue
    if ($cmd) { $PgBin = Split-Path $cmd.Source -Parent }
    elseif ($env:PGBIN) { $PgBin = $env:PGBIN }
    else { $PgBin = Split-Path (Get-ChildItem 'C:\Program Files\PostgreSQL\*\bin\psql.exe' | Select-Object -Last 1).FullName -Parent }
}
$psql = Join-Path $PgBin 'psql.exe'
$env:PGCLIENTENCODING = 'UTF8'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

function Psql([string]$base, [string[]]$extra) {
    # Con 'Stop', PowerShell 5.1 corta ante cualquier línea en stderr (por ejemplo un NOTICE): se decide por el código de salida.
    $anterior = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = @(& $psql -h $PgHost -p $PgPuerto -U $PgUsuario -d $base -X -q -A -t -v ON_ERROR_STOP=1 @extra 2>&1 | ForEach-Object { "$_" }) }
    finally { $ErrorActionPreference = $anterior }
    if ($LASTEXITCODE -ne 0) { throw "psql falló en ${base}: $($out -join ' ')" }
    return @($out | Where-Object { $_ -ne '' -and $_ -notmatch '^(NOTICE|WARNING|HINT|DETAIL):' })
}

function Borrar([string]$base) { Psql 'postgres' @('-c', "DROP DATABASE IF EXISTS $base WITH (FORCE)") | Out-Null }

try {
    Write-Host '1. Creando la base de origen con casos difíciles' -ForegroundColor Cyan
    Borrar $origen; Borrar $copia
    Psql 'postgres' @('-c', "CREATE DATABASE $origen") | Out-Null
    Psql $origen @('-f', (Join-Path $aqui 'caso-complejo.sql')) | Out-Null

    Write-Host '2. Exportando' -ForegroundColor Cyan
    & (Join-Path $raiz 'Exportar-Estructuras.ps1') -PgHost $PgHost -PgPuerto $PgPuerto -PgUsuario $PgUsuario -PgBases $origen -PgBin $PgBin -Salida $salida
    $script = Get-ChildItem $salida -Recurse -Filter estructura.sql | Select-Object -First 1
    if (-not $script) { throw 'El exportador no generó estructura.sql' }

    Write-Host '3. Recreando en una base vacía con psql' -ForegroundColor Cyan
    Psql 'postgres' @('-c', "CREATE DATABASE $copia") | Out-Null
    Psql $copia @('-f', $script.FullName) | Out-Null

    Write-Host '4. Comparando objeto por objeto' -ForegroundColor Cyan
    $huella = Join-Path $aqui 'huella.sql'
    $a = Psql $origen @('-f', $huella)
    $b = Psql $copia @('-f', $huella)
    if ($a.Count -eq 0) { throw 'La huella del origen está vacía: la comparación no sería válida' }
    $a | Group-Object { ($_ -split ' ')[0] } | Sort-Object Name | ForEach-Object { '   {0,-6} {1}' -f $_.Name, $_.Count } | Write-Host
    $diferencias = @(Compare-Object $a $b)
    if ($diferencias.Count -gt 0) {
        $diferencias | ForEach-Object { Write-Host "   $($_.SideIndicator) $($_.InputObject)" -ForegroundColor Red }
        throw "$($diferencias.Count) diferencias entre el origen y la copia"
    }
    Write-Host "OK: $($a.Count) elementos idénticos" -ForegroundColor Green
} finally {
    Borrar $origen; Borrar $copia
    Remove-Item $salida -Recurse -Force -ErrorAction SilentlyContinue
}
