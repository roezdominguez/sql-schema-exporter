<#
.SYNOPSIS
    Exporta la estructura actual (sin datos) de todas las bases de SQL Server y PostgreSQL.

.DESCRIPTION
    SQL Server: genera por base un estructura.sql ejecutable en una base vacía, con esquemas, tipos,
    secuencias, tablas, restricciones, índices, claves foráneas, vistas, funciones, procedimientos y triggers,
    ordenados por dependencia. Usa solo PowerShell 5.1 y .NET; no requiere instalar nada.

    PostgreSQL: usa pg_dump --schema-only por base, sin dueños ni permisos, para que sea portable.

    En ambos casos genera un INVENTARIO.md con tablas, vistas y columnas.
    Los archivos no incluyen fechas: si se guardan en git, cada exportación muestra solo lo que cambió.

    Las contraseñas se piden en la consola y no se guardan en ningún archivo.

.EXAMPLE
    # SQL Server local con autenticación de Windows
    .\Exportar-Estructuras.ps1 -SqlServidor '.\SQLEXPRESS' -SqlConfiarCertificado

.EXAMPLE
    # Servidor con usuario SQL (pide la contraseña) y PostgreSQL en el mismo equipo
    .\Exportar-Estructuras.ps1 -SqlServidor 'localhost,1433' -SqlUsuario lector -PgHost 127.0.0.1 -PgUsuario postgres

.EXAMPLE
    # Solo algunas bases
    .\Exportar-Estructuras.ps1 -SqlServidor 'localhost' -SqlBases Ventas,Compras

.EXAMPLE
    # Sin preguntas (tareas programadas o CI): credencial como objeto y PGPASSWORD en el entorno
    $env:PGPASSWORD = '...'
    .\Exportar-Estructuras.ps1 -SqlServidor 'localhost' -SqlCredencial $cred -PgHost 127.0.0.1
#>
[CmdletBinding()]
param(
    [string[]]$SqlServidor = @(),
    [string]$SqlUsuario,
    [pscredential]$SqlCredencial,
    [string[]]$SqlBases = @(),
    [switch]$SqlConfiarCertificado,

    [string]$PgHost,
    [int]$PgPuerto = 5432,
    [string]$PgUsuario = 'postgres',
    [string[]]$PgBases = @(),
    [string]$PgBin,

    [string]$Salida = (Join-Path $PSScriptRoot 'estructuras')
)

$ErrorActionPreference = 'Stop'
$Utf8ConBom = New-Object System.Text.UTF8Encoding($true)
$Utf8SinBom = New-Object System.Text.UTF8Encoding($false)
$Resumen = New-Object System.Collections.Generic.List[string]

if ($SqlServidor.Count -eq 0 -and -not $PgHost) {
    throw 'Indicar al menos -SqlServidor o -PgHost. Ver: Get-Help .\Exportar-Estructuras.ps1 -Examples'
}

# ============================================================================================
# Utilidades
# ============================================================================================

function Q([string]$nombre) { '[' + $nombre.Replace(']', ']]') + ']' }

function V($valor) { if ($valor -is [DBNull]) { $null } else { $valor } }

function Nombre-Carpeta([string]$texto) { ($texto -replace '[\\/:*?"<>|,]', '_').Trim('_. ') }

function Escribir-Archivo([string]$ruta, [string]$contenido, $codificacion, [switch]$Literal) {
    $dir = Split-Path $ruta -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    # -Literal conserva los saltos de línea tal cual (el código de los módulos debe quedar idéntico al original).
    # El resto se normaliza a CRLF para que git no muestre diferencias falsas entre exportaciones.
    if (-not $Literal) { $contenido = $contenido -replace "`r?`n", "`r`n" }
    [IO.File]::WriteAllText($ruta, $contenido, $codificacion)
}

function Celda([string]$texto) {
    if ($null -eq $texto) { return '' }
    ($texto -replace '\|', '\|' -replace "`r?`n", ' ').Trim()
}

# ============================================================================================
# SQL Server
# ============================================================================================

function Abrir-Sql([string]$servidor, [string]$base, $credencial) {
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = $servidor
    $b['Initial Catalog'] = $base
    $b['Encrypt'] = $true
    $b['TrustServerCertificate'] = [bool]$SqlConfiarCertificado
    $b['Application Name'] = 'Exportar-Estructuras'
    $b['Connect Timeout'] = 15
    if ($credencial) {
        $clave = $credencial.Password.Copy()
        $clave.MakeReadOnly()
        $cred = New-Object System.Data.SqlClient.SqlCredential($credencial.UserName, $clave)
        $cn = New-Object System.Data.SqlClient.SqlConnection($b.ConnectionString, $cred)
    } else {
        $b['Integrated Security'] = $true
        $cn = New-Object System.Data.SqlClient.SqlConnection($b.ConnectionString)
    }
    $cn.Open()
    return $cn
}

function Consultar($cn, [string]$sql) {
    $cmd = $cn.CreateCommand()
    $cmd.CommandText = $sql
    $cmd.CommandTimeout = 300
    $adaptador = New-Object System.Data.SqlClient.SqlDataAdapter($cmd)
    $tabla = New-Object System.Data.DataTable
    [void]$adaptador.Fill($tabla)
    return , $tabla
}

$SqlConsultas = @{
    Base = @"
SELECT DB_NAME() AS nombre, CAST(DATABASEPROPERTYEX(DB_NAME(), 'Collation') AS nvarchar(128)) AS collation,
       compatibility_level FROM sys.databases WHERE name = DB_NAME();
"@
    Esquemas = @"
SELECT name FROM sys.schemas WHERE schema_id > 4 AND schema_id < 16384 ORDER BY name;
"@
    Tipos = @"
SELECT t.user_type_id, SCHEMA_NAME(t.schema_id) AS esquema, t.name, bt.name AS base_type, t.max_length, t.precision,
       t.scale, t.is_nullable, t.is_table_type, tt.type_table_object_id
  FROM sys.types t
  LEFT JOIN sys.types bt ON bt.user_type_id = t.system_type_id AND t.is_table_type = 0
  LEFT JOIN sys.table_types tt ON tt.user_type_id = t.user_type_id
 WHERE t.is_user_defined = 1 AND t.is_assembly_type = 0
 ORDER BY esquema, t.name;
"@
    Secuencias = @"
SELECT SCHEMA_NAME(s.schema_id) AS esquema, s.name, TYPE_NAME(s.user_type_id) AS tipo,
       CAST(s.start_value AS nvarchar(60)) AS inicio, CAST(s.increment AS nvarchar(60)) AS incremento,
       CAST(s.minimum_value AS nvarchar(60)) AS minimo, CAST(s.maximum_value AS nvarchar(60)) AS maximo,
       s.is_cycling, s.is_cached, s.cache_size
  FROM sys.sequences s ORDER BY esquema, s.name;
"@
    Tablas = @"
SELECT t.object_id, SCHEMA_NAME(t.schema_id) AS esquema, t.name, t.temporal_type, t.is_memory_optimized,
       CAST(CASE WHEN EXISTS (SELECT 1 FROM sys.partitions p JOIN sys.indexes i ON i.object_id = p.object_id AND i.index_id = p.index_id
                               JOIN sys.partition_schemes ps ON ps.data_space_id = i.data_space_id
                              WHERE p.object_id = t.object_id) THEN 1 ELSE 0 END AS bit) AS particionada
  FROM sys.tables t
 WHERE t.is_ms_shipped = 0 AND t.name <> 'sysdiagrams'
 ORDER BY esquema, t.name;
"@
    Columnas = @"
SELECT c.object_id, c.column_id, c.name, ty.name AS type_name, SCHEMA_NAME(ty.schema_id) AS type_schema, ty.is_user_defined,
       c.max_length, c.precision, c.scale, c.is_nullable, c.is_identity,
       CAST(ic.seed_value AS nvarchar(60)) AS seed, CAST(ic.increment_value AS nvarchar(60)) AS incr,
       c.is_computed, cc.definition AS comp_def, cc.is_persisted, c.collation_name,
       dc.name AS df_name, dc.definition AS df_def, c.is_rowguidcol, c.is_sparse
  FROM sys.columns c
  JOIN sys.types ty ON ty.user_type_id = c.user_type_id
  LEFT JOIN sys.identity_columns ic ON ic.object_id = c.object_id AND ic.column_id = c.column_id
  LEFT JOIN sys.computed_columns cc ON cc.object_id = c.object_id AND cc.column_id = c.column_id
  LEFT JOIN sys.default_constraints dc ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
 WHERE c.object_id IN (SELECT object_id FROM sys.tables WHERE is_ms_shipped = 0
                       UNION ALL SELECT type_table_object_id FROM sys.table_types
                       UNION ALL SELECT object_id FROM sys.views WHERE is_ms_shipped = 0)
 ORDER BY c.object_id, c.column_id;
"@
    Indices = @"
SELECT i.object_id, i.index_id, i.name, i.type_desc, i.is_unique, i.is_primary_key, i.is_unique_constraint,
       i.has_filter, i.filter_definition, i.fill_factor, i.is_disabled, RTRIM(o.type) AS tipo_objeto
  FROM sys.indexes i
  JOIN sys.objects o ON o.object_id = i.object_id
 WHERE i.type > 0 AND i.is_hypothetical = 0 AND o.is_ms_shipped = 0 AND o.type IN ('U', 'V', 'TT')
 ORDER BY i.object_id, i.index_id;
"@
    IndiceColumnas = @"
SELECT ic.object_id, ic.index_id, ic.key_ordinal, ic.index_column_id, ic.is_descending_key, ic.is_included_column, c.name
  FROM sys.index_columns ic
  JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
  JOIN sys.objects o ON o.object_id = ic.object_id
 WHERE o.is_ms_shipped = 0 AND o.type IN ('U', 'V', 'TT')
 ORDER BY ic.object_id, ic.index_id, ic.key_ordinal, ic.index_column_id;
"@
    Checks = @"
SELECT cc.parent_object_id, cc.name, cc.definition, cc.is_not_for_replication
  FROM sys.check_constraints cc
  JOIN sys.objects o ON o.object_id = cc.parent_object_id
 WHERE o.is_ms_shipped = 0
 ORDER BY cc.parent_object_id, cc.name;
"@
    ClavesForaneas = @"
SELECT fk.object_id, fk.name, fk.parent_object_id, SCHEMA_NAME(rt.schema_id) AS ref_esquema, rt.name AS ref_tabla,
       fk.delete_referential_action_desc, fk.update_referential_action_desc, fk.is_not_for_replication, fk.is_disabled
  FROM sys.foreign_keys fk
  JOIN sys.tables rt ON rt.object_id = fk.referenced_object_id
 ORDER BY fk.parent_object_id, fk.name;
"@
    ClavesForaneasColumnas = @"
SELECT fkc.constraint_object_id, fkc.constraint_column_id, pc.name AS columna, rc.name AS ref_columna
  FROM sys.foreign_key_columns fkc
  JOIN sys.columns pc ON pc.object_id = fkc.parent_object_id AND pc.column_id = fkc.parent_column_id
  JOIN sys.columns rc ON rc.object_id = fkc.referenced_object_id AND rc.column_id = fkc.referenced_column_id
 ORDER BY fkc.constraint_object_id, fkc.constraint_column_id;
"@
    Modulos = @"
SELECT o.object_id, SCHEMA_NAME(o.schema_id) AS esquema, o.name, RTRIM(o.type) AS tipo, m.definition,
       m.uses_ansi_nulls, m.uses_quoted_identifier,
       OBJECT_SCHEMA_NAME(o.parent_object_id) AS padre_esquema, OBJECT_NAME(o.parent_object_id) AS padre,
       tr.is_disabled AS trigger_deshabilitado
  FROM sys.objects o
  LEFT JOIN sys.sql_modules m ON m.object_id = o.object_id
  LEFT JOIN sys.triggers tr ON tr.object_id = o.object_id
 WHERE o.is_ms_shipped = 0 AND o.type IN ('V', 'P', 'FN', 'IF', 'TF', 'TR')
   AND o.name NOT IN ('sp_upgraddiagrams', 'sp_helpdiagrams', 'sp_helpdiagramdefinition', 'sp_creatediagram',
                      'sp_renamediagram', 'sp_alterdiagram', 'sp_dropdiagram', 'fn_diagramobjects')
 ORDER BY esquema, o.name;
"@
    TriggersBase = @"
SELECT t.name, m.definition, m.uses_ansi_nulls, m.uses_quoted_identifier, t.is_disabled
  FROM sys.triggers t LEFT JOIN sys.sql_modules m ON m.object_id = t.object_id
 WHERE t.parent_class = 0 AND t.is_ms_shipped = 0
 ORDER BY t.name;
"@
    Dependencias = @"
SELECT DISTINCT d.referencing_id, d.referenced_id, RTRIM(o.type) AS tipo_referente
  FROM sys.sql_expression_dependencies d
  JOIN sys.objects o ON o.object_id = d.referencing_id
 WHERE d.referenced_id IS NOT NULL AND d.referencing_id <> d.referenced_id;
"@
    Sinonimos = @"
SELECT SCHEMA_NAME(schema_id) AS esquema, name, base_object_name FROM sys.synonyms ORDER BY esquema, name;
"@
    Otros = @"
SELECT SCHEMA_NAME(schema_id) AS esquema, name, type_desc FROM sys.objects
 WHERE is_ms_shipped = 0 AND type IN ('PC', 'FS', 'FT', 'TA', 'AF', 'SQ')
 ORDER BY esquema, name;
"@
}

function Formatear-Tipo($c) {
    if ($c.is_user_defined) { return (Q $c.type_schema) + '.' + (Q $c.type_name) }
    $t = [string]$c.type_name
    $largo = [int]$c.max_length
    if (@('varchar', 'char', 'varbinary', 'binary') -contains $t) {
        if ($largo -eq -1) { return "$t(max)" } else { return "$t($largo)" }
    }
    if (@('nvarchar', 'nchar') -contains $t) {
        if ($largo -eq -1) { return "$t(max)" } else { return "$t($([int]($largo / 2)))" }
    }
    if (@('decimal', 'numeric') -contains $t) { return "$t($($c.precision), $($c.scale))" }
    if (@('datetime2', 'time', 'datetimeoffset') -contains $t) { return "$t($($c.scale))" }
    return $t
}

function Formatear-Columna($c, [string]$collationBase) {
    $linea = '    ' + (Q $c.name) + ' '
    if ($c.is_computed) {
        $linea += 'AS ' + $c.comp_def
        if (V $c.is_persisted) {
            $linea += ' PERSISTED'
            if (-not $c.is_nullable) { $linea += ' NOT NULL' }
        }
        return $linea
    }
    $linea += Formatear-Tipo $c
    if ($c.is_sparse) { $linea += ' SPARSE' }
    $collation = V $c.collation_name
    if ($collation -and $collation -ne $collationBase -and -not $c.is_user_defined) { $linea += ' COLLATE ' + $collation }
    if ($c.is_identity) { $linea += " IDENTITY($($c.seed), $($c.incr))" }
    if ($c.is_rowguidcol) { $linea += ' ROWGUIDCOL' }
    if ($c.is_nullable) { $linea += ' NULL' } else { $linea += ' NOT NULL' }
    if (V $c.df_name) { $linea += ' CONSTRAINT ' + (Q $c.df_name) + ' DEFAULT ' + $c.df_def }
    return $linea
}

function Lista-Columnas($columnasIndice, [switch]$Incluidas) {
    $sel = $columnasIndice | Where-Object { [bool]$_.is_included_column -eq [bool]$Incluidas }
    if ($Incluidas) { $sel = $sel | Sort-Object { [int]$_.index_column_id } } else { $sel = $sel | Sort-Object { [int]$_.key_ordinal } }
    ($sel | ForEach-Object {
        $n = Q $_.name
        if (-not $Incluidas) { if ($_.is_descending_key) { $n += ' DESC' } else { $n += ' ASC' } }
        $n
    }) -join ', '
}

function Con-Opciones($indice) {
    $ff = [int]$indice.fill_factor
    if ($ff -gt 0 -and $ff -lt 100) { return " WITH (FILLFACTOR = $ff)" }
    return ''
}

# Orden topológico: cada módulo después de los que referencia. Los ciclos quedan al final con aviso.
function Ordenar-PorDependencia($modulos, $dependencias, $avisos) {
    $ids = @{}
    foreach ($m in $modulos) { $ids[[int]$m.object_id] = $m }
    $pendientes = @{}
    foreach ($m in $modulos) { $pendientes[[int]$m.object_id] = New-Object System.Collections.Generic.HashSet[int] }
    foreach ($d in $dependencias) {
        $a = [int]$d.referencing_id; $b = [int]$d.referenced_id
        if ($ids.ContainsKey($a) -and $ids.ContainsKey($b)) { [void]$pendientes[$a].Add($b) }
    }
    $orden = New-Object System.Collections.Generic.List[object]
    $listos = New-Object System.Collections.Generic.HashSet[int]
    do {
        $avance = $false
        foreach ($m in ($modulos | Sort-Object esquema, name)) {
            $id = [int]$m.object_id
            if ($listos.Contains($id)) { continue }
            $faltan = @($pendientes[$id] | Where-Object { -not $listos.Contains($_) })
            if ($faltan.Count -eq 0) { $orden.Add($m); [void]$listos.Add($id); $avance = $true }
        }
    } while ($avance)
    foreach ($m in $modulos) {
        if (-not $listos.Contains([int]$m.object_id)) {
            $avisos.Add("Dependencia circular o no resuelta: $($m.esquema).$($m.name); revisar el orden manualmente.")
            $orden.Add($m)
        }
    }
    return , $orden
}

function Bloque-Modulo([string]$definicion, $ansiNulls, $quotedId) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('SET ANSI_NULLS ' + $(if ($ansiNulls) { 'ON' } else { 'OFF' }))
    [void]$sb.AppendLine('GO')
    [void]$sb.AppendLine('SET QUOTED_IDENTIFIER ' + $(if ($quotedId) { 'ON' } else { 'OFF' }))
    [void]$sb.AppendLine('GO')
    # El código va tal cual, sin recortar espacios ni líneas: así la copia es idéntica al original.
    # Solo se agrega un salto final si falta, porque GO tiene que ir en su propia línea.
    [void]$sb.Append($definicion)
    if (-not $definicion.EndsWith("`n")) { [void]$sb.AppendLine() }
    [void]$sb.AppendLine('GO')
    # Volver a las opciones estándar: índices filtrados y vistas indexadas las necesitan en ON.
    if (-not $ansiNulls -or -not $quotedId) {
        [void]$sb.AppendLine('SET ANSI_NULLS ON')
        [void]$sb.AppendLine('SET QUOTED_IDENTIFIER ON')
        [void]$sb.AppendLine('GO')
    }
    return $sb.ToString()
}

function Exportar-BaseSql([string]$servidor, [string]$base, $credencial, [string]$destino) {
    $cn = Abrir-Sql $servidor $base $credencial
    try {
        $d = @{}
        foreach ($k in $SqlConsultas.Keys) { $d[$k] = Consultar $cn $SqlConsultas[$k] }
    } finally { $cn.Dispose() }

    $avisos = New-Object System.Collections.Generic.List[string]
    $info = $d.Base.Rows[0]
    $collation = [string]$info.collation

    $columnasPorObjeto = @{}
    foreach ($c in $d.Columnas.Rows) {
        $id = [int]$c.object_id
        if (-not $columnasPorObjeto.ContainsKey($id)) { $columnasPorObjeto[$id] = New-Object System.Collections.Generic.List[object] }
        $columnasPorObjeto[$id].Add($c)
    }
    $colsIndice = @{}
    foreach ($ic in $d.IndiceColumnas.Rows) {
        $k = "$($ic.object_id)/$($ic.index_id)"
        if (-not $colsIndice.ContainsKey($k)) { $colsIndice[$k] = New-Object System.Collections.Generic.List[object] }
        $colsIndice[$k].Add($ic)
    }
    $nombreObjeto = @{}
    foreach ($t in $d.Tablas.Rows) { $nombreObjeto[[int]$t.object_id] = (Q $t.esquema) + '.' + (Q $t.name) }
    foreach ($m in $d.Modulos.Rows) { $nombreObjeto[[int]$m.object_id] = (Q $m.esquema) + '.' + (Q $m.name) }

    $sql = New-Object System.Text.StringBuilder
    $sec = { param($titulo) [void]$sql.AppendLine(); [void]$sql.AppendLine('-- ' + ('=' * 90)); [void]$sql.AppendLine("-- $titulo"); [void]$sql.AppendLine('-- ' + ('=' * 90)) }

    [void]$sql.AppendLine("-- Estructura de la base [$base]")
    [void]$sql.AppendLine("-- Collation original: $collation · nivel de compatibilidad: $($info.compatibility_level)")
    [void]$sql.AppendLine('-- Ejecutar sobre una base VACÍA, por ejemplo:')
    [void]$sql.AppendLine("--   sqlcmd -S servidor -d NuevaBase -f 65001 -b -i estructura.sql")
    [void]$sql.AppendLine('-- Solo estructura: no contiene datos, usuarios ni permisos.')
    [void]$sql.AppendLine('SET NOCOUNT ON;')
    # sqlcmd arranca con QUOTED_IDENTIFIER OFF; índices filtrados y vistas indexadas requieren estas opciones.
    [void]$sql.AppendLine('SET ANSI_NULLS, ANSI_PADDING, ANSI_WARNINGS, ARITHABORT, CONCAT_NULL_YIELDS_NULL, QUOTED_IDENTIFIER ON;')
    [void]$sql.AppendLine('SET NUMERIC_ROUNDABORT OFF;')
    [void]$sql.AppendLine('GO')

    # ---- esquemas ----
    if ($d.Esquemas.Rows.Count -gt 0) {
        & $sec 'Esquemas'
        foreach ($s in $d.Esquemas.Rows) {
            [void]$sql.AppendLine("CREATE SCHEMA $(Q $s.name);")
            [void]$sql.AppendLine('GO')
        }
    }

    # ---- tipos ----
    if ($d.Tipos.Rows.Count -gt 0) {
        & $sec 'Tipos definidos por el usuario'
        foreach ($t in $d.Tipos.Rows) {
            $nombre = (Q $t.esquema) + '.' + (Q $t.name)
            if ($t.is_table_type) {
                $cols = $columnasPorObjeto[[int]$t.type_table_object_id] | ForEach-Object { Formatear-Columna $_ $collation }
                [void]$sql.AppendLine("CREATE TYPE $nombre AS TABLE (")
                [void]$sql.AppendLine(($cols -join ",`r`n"))
                [void]$sql.AppendLine(');')
            } else {
                $fake = [pscustomobject]@{ is_user_defined = $false; type_name = $t.base_type; max_length = $t.max_length; precision = $t.precision; scale = $t.scale }
                $nulo = $(if ($t.is_nullable) { 'NULL' } else { 'NOT NULL' })
                [void]$sql.AppendLine("CREATE TYPE $nombre FROM $(Formatear-Tipo $fake) $nulo;")
            }
            [void]$sql.AppendLine('GO')
        }
    }

    # ---- secuencias ----
    if ($d.Secuencias.Rows.Count -gt 0) {
        & $sec 'Secuencias'
        foreach ($s in $d.Secuencias.Rows) {
            $linea = "CREATE SEQUENCE $(Q $s.esquema).$(Q $s.name) AS $($s.tipo) START WITH $($s.inicio) INCREMENT BY $($s.incremento) MINVALUE $($s.minimo) MAXVALUE $($s.maximo)"
            if ($s.is_cycling) { $linea += ' CYCLE' } else { $linea += ' NO CYCLE' }
            if (-not $s.is_cached) { $linea += ' NO CACHE' } elseif (V $s.cache_size) { $linea += " CACHE $($s.cache_size)" }
            [void]$sql.AppendLine("$linea;")
            [void]$sql.AppendLine('GO')
        }
    }

    # ---- módulos: clasificación y orden ----
    $modulos = @($d.Modulos.Rows)
    foreach ($m in $modulos) {
        if (-not (V $m.definition)) { $avisos.Add("$($m.esquema).$($m.name) está cifrado (WITH ENCRYPTION): no se puede exportar su definición.") }
    }
    $exportables = @($modulos | Where-Object { V $_.definition })
    $deps = @($d.Dependencias.Rows)

    # Funciones que usan las tablas (columnas calculadas, checks o defaults): van antes que las tablas.
    $porId = @{}
    foreach ($m in $exportables) { $porId[[int]$m.object_id] = $m }
    $previas = New-Object System.Collections.Generic.HashSet[int]
    $cola = New-Object System.Collections.Generic.Queue[int]
    # La dependencia queda registrada en la tabla (columna calculada), en el default (D) o en el check (C).
    foreach ($dep in $deps) {
        if (@('U', 'D', 'C') -contains $dep.tipo_referente -and $porId.ContainsKey([int]$dep.referenced_id)) { $cola.Enqueue([int]$dep.referenced_id) }
    }
    while ($cola.Count -gt 0) {
        $id = $cola.Dequeue()
        if (-not $previas.Add($id)) { continue }
        foreach ($dep in $deps) {
            if ([int]$dep.referencing_id -eq $id) {
                $ref = [int]$dep.referenced_id
                if ($porId.ContainsKey($ref)) { $cola.Enqueue($ref) }
                elseif ($nombreObjeto.ContainsKey($ref)) { $avisos.Add("La función $($porId[$id].esquema).$($porId[$id].name) la usa una tabla y a la vez lee tablas: puede requerir ajustar el orden.") }
            }
        }
    }

    $funcionesPrevias = @($exportables | Where-Object { $previas.Contains([int]$_.object_id) })
    $vistasYFunciones = @($exportables | Where-Object { @('V', 'FN', 'IF', 'TF') -contains $_.tipo -and -not $previas.Contains([int]$_.object_id) })
    $procedimientos = @($exportables | Where-Object { $_.tipo -eq 'P' } | Sort-Object esquema, name)
    $triggers = @($exportables | Where-Object { $_.tipo -eq 'TR' } | Sort-Object padre_esquema, padre, name)

    if ($funcionesPrevias.Count -gt 0) {
        & $sec 'Funciones usadas por columnas calculadas, checks o defaults'
        foreach ($m in (Ordenar-PorDependencia $funcionesPrevias $deps $avisos)) {
            [void]$sql.Append((Bloque-Modulo $m.definition $m.uses_ansi_nulls $m.uses_quoted_identifier))
        }
    }

    # ---- tablas ----
    $indicesPorObjeto = @{}
    foreach ($i in $d.Indices.Rows) {
        $id = [int]$i.object_id
        if (-not $indicesPorObjeto.ContainsKey($id)) { $indicesPorObjeto[$id] = New-Object System.Collections.Generic.List[object] }
        $indicesPorObjeto[$id].Add($i)
    }
    $checksPorTabla = @{}
    foreach ($c in $d.Checks.Rows) {
        $id = [int]$c.parent_object_id
        if (-not $checksPorTabla.ContainsKey($id)) { $checksPorTabla[$id] = New-Object System.Collections.Generic.List[object] }
        $checksPorTabla[$id].Add($c)
    }

    if ($d.Tablas.Rows.Count -gt 0) { & $sec 'Tablas (con clave primaria, únicas, checks y defaults)' }
    foreach ($t in $d.Tablas.Rows) {
        $id = [int]$t.object_id
        $nombre = $nombreObjeto[$id]
        if ([int]$t.temporal_type -ne 0) { $avisos.Add("$($t.esquema).$($t.name) es una tabla temporal (system-versioned): se exporta como tabla común.") }
        if ($t.is_memory_optimized) { $avisos.Add("$($t.esquema).$($t.name) es In-Memory OLTP: se exporta como tabla en disco.") }
        if ($t.particionada) { $avisos.Add("$($t.esquema).$($t.name) está particionada: se exporta sin el esquema de particiones.") }

        $lineas = New-Object System.Collections.Generic.List[string]
        foreach ($c in $columnasPorObjeto[$id]) { $lineas.Add((Formatear-Columna $c $collation)) }

        if ($indicesPorObjeto.ContainsKey($id)) {
            foreach ($i in ($indicesPorObjeto[$id] | Where-Object { $_.is_primary_key -or $_.is_unique_constraint })) {
                $tipo = $(if ($i.is_primary_key) { 'PRIMARY KEY' } else { 'UNIQUE' })
                $cluster = $(if ($i.type_desc -eq 'CLUSTERED') { 'CLUSTERED' } else { 'NONCLUSTERED' })
                $cols = Lista-Columnas $colsIndice["$id/$($i.index_id)"]
                $lineas.Add("    CONSTRAINT $(Q $i.name) $tipo $cluster ($cols)$(Con-Opciones $i)")
            }
        }
        if ($checksPorTabla.ContainsKey($id)) {
            foreach ($c in $checksPorTabla[$id]) {
                $nfr = $(if ($c.is_not_for_replication) { ' NOT FOR REPLICATION' } else { '' })
                $lineas.Add("    CONSTRAINT $(Q $c.name) CHECK$nfr $($c.definition)")
            }
        }
        [void]$sql.AppendLine("CREATE TABLE $nombre (")
        [void]$sql.AppendLine(($lineas -join ",`r`n"))
        [void]$sql.AppendLine(');')
        [void]$sql.AppendLine('GO')
    }

    # ---- índices de tablas ----
    $emitirIndices = {
        param($tipoObjeto)
        foreach ($i in $d.Indices.Rows) {
            if ($i.tipo_objeto -ne $tipoObjeto -or $i.is_primary_key -or $i.is_unique_constraint) { continue }
            $id = [int]$i.object_id
            $nombre = $nombreObjeto[$id]
            $cols = $colsIndice["$id/$($i.index_id)"]
            switch ($i.type_desc) {
                'CLUSTERED COLUMNSTORE' { $linea = "CREATE CLUSTERED COLUMNSTORE INDEX $(Q $i.name) ON $nombre" }
                'NONCLUSTERED COLUMNSTORE' {
                    $todas = ($cols | Sort-Object { [int]$_.index_column_id } | ForEach-Object { Q $_.name }) -join ', '
                    $linea = "CREATE NONCLUSTERED COLUMNSTORE INDEX $(Q $i.name) ON $nombre ($todas)"
                }
                { @('CLUSTERED', 'NONCLUSTERED') -contains $_ } {
                    $unico = $(if ($i.is_unique) { 'UNIQUE ' } else { '' })
                    $linea = "CREATE $unico$($i.type_desc) INDEX $(Q $i.name) ON $nombre ($(Lista-Columnas $cols))"
                    $incluidas = Lista-Columnas $cols -Incluidas
                    if ($incluidas) { $linea += " INCLUDE ($incluidas)" }
                    if ($i.has_filter) { $linea += " WHERE $($i.filter_definition)" }
                    $linea += Con-Opciones $i
                }
                default {
                    $avisos.Add("Índice $($i.name) ($($i.type_desc)) sobre $nombre no se exporta: tipo no soportado por este script.")
                    $linea = $null
                }
            }
            if ($linea) {
                [void]$sql.AppendLine("$linea;")
                if ($i.is_disabled) { [void]$sql.AppendLine("ALTER INDEX $(Q $i.name) ON $nombre DISABLE;") }
                [void]$sql.AppendLine('GO')
            }
        }
    }
    & $sec 'Índices'
    & $emitirIndices 'U'

    # ---- claves foráneas ----
    $colsFk = @{}
    foreach ($fc in $d.ClavesForaneasColumnas.Rows) {
        $k = [int]$fc.constraint_object_id
        if (-not $colsFk.ContainsKey($k)) { $colsFk[$k] = New-Object System.Collections.Generic.List[object] }
        $colsFk[$k].Add($fc)
    }
    if ($d.ClavesForaneas.Rows.Count -gt 0) { & $sec 'Claves foráneas' }
    foreach ($fk in $d.ClavesForaneas.Rows) {
        $cols = $colsFk[[int]$fk.object_id] | Sort-Object { [int]$_.constraint_column_id }
        $origen = ($cols | ForEach-Object { Q $_.columna }) -join ', '
        $destinoCols = ($cols | ForEach-Object { Q $_.ref_columna }) -join ', '
        $linea = "ALTER TABLE $($nombreObjeto[[int]$fk.parent_object_id]) ADD CONSTRAINT $(Q $fk.name) FOREIGN KEY ($origen) REFERENCES $(Q $fk.ref_esquema).$(Q $fk.ref_tabla) ($destinoCols)"
        if ($fk.delete_referential_action_desc -ne 'NO_ACTION') { $linea += ' ON DELETE ' + ($fk.delete_referential_action_desc -replace '_', ' ') }
        if ($fk.update_referential_action_desc -ne 'NO_ACTION') { $linea += ' ON UPDATE ' + ($fk.update_referential_action_desc -replace '_', ' ') }
        if ($fk.is_not_for_replication) { $linea += ' NOT FOR REPLICATION' }
        [void]$sql.AppendLine("$linea;")
        if ($fk.is_disabled) { [void]$sql.AppendLine("ALTER TABLE $($nombreObjeto[[int]$fk.parent_object_id]) NOCHECK CONSTRAINT $(Q $fk.name);") }
        [void]$sql.AppendLine('GO')
    }

    # ---- vistas y funciones ----
    if ($vistasYFunciones.Count -gt 0) {
        & $sec 'Vistas y funciones (ordenadas por dependencia)'
        foreach ($m in (Ordenar-PorDependencia $vistasYFunciones $deps $avisos)) {
            if ($m.definition -notmatch [regex]::Escape($m.name)) {
                $avisos.Add("$($m.esquema).$($m.name) parece haber sido renombrado con sp_rename: su definición usa otro nombre.")
            }
            [void]$sql.Append((Bloque-Modulo $m.definition $m.uses_ansi_nulls $m.uses_quoted_identifier))
        }
        & $emitirIndices 'V'
    }

    # ---- sinónimos ----
    if ($d.Sinonimos.Rows.Count -gt 0) {
        & $sec 'Sinónimos'
        foreach ($s in $d.Sinonimos.Rows) {
            [void]$sql.AppendLine("CREATE SYNONYM $(Q $s.esquema).$(Q $s.name) FOR $($s.base_object_name);")
            [void]$sql.AppendLine('GO')
        }
    }

    # ---- procedimientos ----
    if ($procedimientos.Count -gt 0) {
        & $sec 'Procedimientos almacenados'
        foreach ($m in $procedimientos) {
            if ($m.definition -notmatch [regex]::Escape($m.name)) {
                $avisos.Add("$($m.esquema).$($m.name) parece haber sido renombrado con sp_rename: su definición usa otro nombre.")
            }
            [void]$sql.Append((Bloque-Modulo $m.definition $m.uses_ansi_nulls $m.uses_quoted_identifier))
        }
    }

    # ---- triggers ----
    if ($triggers.Count -gt 0 -or $d.TriggersBase.Rows.Count -gt 0) {
        & $sec 'Triggers'
        foreach ($m in $triggers) {
            [void]$sql.Append((Bloque-Modulo $m.definition $m.uses_ansi_nulls $m.uses_quoted_identifier))
            if ($m.trigger_deshabilitado) {
                [void]$sql.AppendLine("DISABLE TRIGGER $(Q $m.esquema).$(Q $m.name) ON $(Q $m.padre_esquema).$(Q $m.padre);")
                [void]$sql.AppendLine('GO')
            }
        }
        foreach ($t in $d.TriggersBase.Rows) {
            if (-not (V $t.definition)) { $avisos.Add("Trigger de base $($t.name) cifrado: no se exporta."); continue }
            [void]$sql.Append((Bloque-Modulo $t.definition $t.uses_ansi_nulls $t.uses_quoted_identifier))
            if ($t.is_disabled) { [void]$sql.AppendLine("DISABLE TRIGGER $(Q $t.name) ON DATABASE;"); [void]$sql.AppendLine('GO') }
        }
    }

    foreach ($o in $d.Otros.Rows) { $avisos.Add("$($o.esquema).$($o.name) ($($o.type_desc)) no se exporta: objeto CLR o de sistema.") }

    if ($avisos.Count -gt 0) {
        & $sec 'Avisos de la exportación'
        foreach ($a in $avisos) { [void]$sql.AppendLine("-- * $a") }
    }

    Escribir-Archivo (Join-Path $destino 'estructura.sql') $sql.ToString() $Utf8ConBom -Literal

    # ---- inventario ----
    $md = New-Object System.Text.StringBuilder
    [void]$md.AppendLine("# $base")
    [void]$md.AppendLine()
    [void]$md.AppendLine("SQL Server · collation ``$collation`` · compatibilidad $($info.compatibility_level)")
    [void]$md.AppendLine()
    $cuenta = [ordered]@{
        'Tablas' = $d.Tablas.Rows.Count
        'Vistas' = @($modulos | Where-Object { $_.tipo -eq 'V' }).Count
        'Procedimientos' = @($modulos | Where-Object { $_.tipo -eq 'P' }).Count
        'Funciones' = @($modulos | Where-Object { @('FN', 'IF', 'TF') -contains $_.tipo }).Count
        'Triggers' = @($modulos | Where-Object { $_.tipo -eq 'TR' }).Count + $d.TriggersBase.Rows.Count
        'Claves foráneas' = $d.ClavesForaneas.Rows.Count
    }
    [void]$md.AppendLine('| Objeto | Cantidad |')
    [void]$md.AppendLine('|---|---:|')
    foreach ($k in $cuenta.Keys) { [void]$md.AppendLine("| $k | $($cuenta[$k]) |") }

    $pks = @{}
    foreach ($i in $d.Indices.Rows) {
        if ($i.is_primary_key) { foreach ($c in $colsIndice["$($i.object_id)/$($i.index_id)"]) { $pks["$($i.object_id)/$($c.name)"] = $true } }
    }
    $fkCols = @{}
    foreach ($fk in $d.ClavesForaneas.Rows) {
        foreach ($c in $colsFk[[int]$fk.object_id]) { $fkCols["$($fk.parent_object_id)/$($c.columna)"] = "$($fk.ref_esquema).$($fk.ref_tabla)" }
    }

    $seccionObjetos = {
        param($titulo, $filas)
        if (@($filas).Count -eq 0) { return }
        [void]$md.AppendLine()
        [void]$md.AppendLine("## $titulo")
        foreach ($o in $filas) {
            $id = [int]$o.object_id
            [void]$md.AppendLine()
            [void]$md.AppendLine("### $($o.esquema).$($o.name)")
            [void]$md.AppendLine()
            [void]$md.AppendLine('| Columna | Tipo | Nulo | Default / cálculo | Clave |')
            [void]$md.AppendLine('|---|---|---|---|---|')
            foreach ($c in $columnasPorObjeto[$id]) {
                $tipo = $(if ($c.is_computed) { 'calculada' } else { Formatear-Tipo $c })
                if ($c.is_identity) { $tipo += ' identity' }
                $extra = $(if ($c.is_computed) { V $c.comp_def } else { V $c.df_def })
                $clave = @()
                if ($pks.ContainsKey("$id/$($c.name)")) { $clave += 'PK' }
                if ($fkCols.ContainsKey("$id/$($c.name)")) { $clave += 'FK → ' + $fkCols["$id/$($c.name)"] }
                $nulo = $(if ($c.is_nullable) { 'sí' } else { 'no' })
                [void]$md.AppendLine("| $(Celda $c.name) | $(Celda $tipo) | $nulo | $(Celda $extra) | $(Celda ($clave -join ', ')) |")
            }
        }
    }
    & $seccionObjetos 'Tablas' @($d.Tablas.Rows)
    & $seccionObjetos 'Vistas' @($modulos | Where-Object { $_.tipo -eq 'V' } | Sort-Object esquema, name)

    $otrosModulos = @($modulos | Where-Object { $_.tipo -ne 'V' } | Sort-Object tipo, esquema, name)
    if ($otrosModulos.Count -gt 0) {
        $tipos = @{ P = 'Procedimiento'; FN = 'Función escalar'; IF = 'Función de tabla en línea'; TF = 'Función de tabla'; TR = 'Trigger' }
        [void]$md.AppendLine()
        [void]$md.AppendLine('## Procedimientos, funciones y triggers')
        [void]$md.AppendLine()
        [void]$md.AppendLine('| Objeto | Tipo | Tabla |')
        [void]$md.AppendLine('|---|---|---|')
        foreach ($m in $otrosModulos) {
            $padre = $(if (V $m.padre) { "$($m.padre_esquema).$($m.padre)" } else { '' })
            [void]$md.AppendLine("| $($m.esquema).$($m.name) | $($tipos[[string]$m.tipo]) | $padre |")
        }
    }
    if ($avisos.Count -gt 0) {
        [void]$md.AppendLine()
        [void]$md.AppendLine('## Avisos')
        [void]$md.AppendLine()
        foreach ($a in $avisos) { [void]$md.AppendLine("- $a") }
    }
    Escribir-Archivo (Join-Path $destino 'INVENTARIO.md') $md.ToString() $Utf8SinBom

    return [pscustomobject]@{ Tablas = $cuenta['Tablas']; Vistas = $cuenta['Vistas']; Procs = $cuenta['Procedimientos']; Funciones = $cuenta['Funciones']; Avisos = $avisos.Count }
}

# ============================================================================================
# PostgreSQL
# ============================================================================================

function Buscar-PgBin {
    if ($PgBin) { return $PgBin }
    $cmd = Get-Command pg_dump -ErrorAction SilentlyContinue
    if ($cmd) { return (Split-Path $cmd.Source -Parent) }
    $instalados = Get-ChildItem 'C:\Program Files\PostgreSQL\*\bin\pg_dump.exe' -ErrorAction SilentlyContinue |
        Sort-Object { [int](Split-Path (Split-Path (Split-Path $_.FullName -Parent) -Parent) -Leaf) } -Descending
    if ($instalados) { return (Split-Path $instalados[0].FullName -Parent) }
    throw 'No encontré pg_dump. Indicar la carpeta con -PgBin "C:\Program Files\PostgreSQL\<versión>\bin".'
}

# En Windows PowerShell 5.1, con ErrorActionPreference = 'Stop', cualquier línea que un programa escriba en stderr
# (incluso un NOTICE o WARNING inofensivo) se vuelve un error que corta el script. Se ejecuta con 'Continue' y el
# éxito se decide solo por el código de salida.
function Invocar-Nativo([string]$exe, [string[]]$argumentos) {
    $anterior = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $salida = @(& $exe @argumentos 2>&1 | ForEach-Object { "$_" }) }
    finally { $ErrorActionPreference = $anterior }
    return , $salida
}

function Psql([string]$bin, [string]$base, [string]$consulta) {
    $salida = Invocar-Nativo (Join-Path $bin 'psql.exe') @('-h', $PgHost, '-p', $PgPuerto, '-U', $PgUsuario, '-d', $base, '-X', '-A', '-t', '-F', "`t", '-v', 'ON_ERROR_STOP=1', '-c', $consulta)
    if ($LASTEXITCODE -ne 0) { throw "psql falló en ${base}: $($salida -join ' ')" }
    return @($salida | Where-Object { $_ -ne '' -and $_ -notmatch '^(NOTICE|WARNING|HINT|DETAIL):' })
}

function Exportar-BasePg([string]$bin, [string]$base, [string]$destino) {
    $archivo = Join-Path $destino 'estructura.sql'
    if (-not (Test-Path $destino)) { New-Item -ItemType Directory -Force $destino | Out-Null }
    $temporal = [IO.Path]::GetTempFileName()
    try {
        $err = Invocar-Nativo (Join-Path $bin 'pg_dump.exe') @('-h', $PgHost, '-p', $PgPuerto, '-U', $PgUsuario, '-d', $base, '--schema-only', '--no-owner', '--no-privileges', '-f', $temporal)
        if ($LASTEXITCODE -ne 0) { throw "pg_dump falló en ${base}: $($err -join ' ')" }
        # pg_dump 17.6+ agrega \restrict con una clave aleatoria en cada ejecución: se quita para que git no vea cambios falsos.
        $lineas = [IO.File]::ReadAllLines($temporal, $Utf8SinBom) | Where-Object { $_ -notmatch '^\\(un)?restrict ' }
        Escribir-Archivo $archivo ($lineas -join "`n") $Utf8SinBom
    } finally { Remove-Item $temporal -ErrorAction SilentlyContinue }

    $filas = Psql $bin $base @"
SELECT c.table_schema, c.table_name, t.table_type, c.column_name,
       CASE WHEN c.data_type IN ('character varying','character') AND c.character_maximum_length IS NOT NULL
                 THEN c.data_type || '(' || c.character_maximum_length || ')'
            WHEN c.data_type = 'numeric' AND c.numeric_precision IS NOT NULL
                 THEN 'numeric(' || c.numeric_precision || ',' || c.numeric_scale || ')'
            WHEN c.data_type = 'USER-DEFINED' THEN c.udt_name
            ELSE c.data_type END,
       c.is_nullable, COALESCE(c.column_default, ''),
       COALESCE((SELECT string_agg(tc.constraint_type, ', ' ORDER BY tc.constraint_type)
                   FROM information_schema.key_column_usage k
                   JOIN information_schema.table_constraints tc ON tc.constraint_name = k.constraint_name AND tc.table_schema = k.table_schema
                  WHERE k.table_schema = c.table_schema AND k.table_name = c.table_name AND k.column_name = c.column_name), '')
  FROM information_schema.columns c
  JOIN information_schema.tables t ON t.table_schema = c.table_schema AND t.table_name = c.table_name
 WHERE c.table_schema NOT IN ('pg_catalog', 'information_schema') AND c.table_schema NOT LIKE 'pg_toast%'
 ORDER BY t.table_type, c.table_schema, c.table_name, c.ordinal_position;
"@
    $md = New-Object System.Text.StringBuilder
    [void]$md.AppendLine("# $base")
    [void]$md.AppendLine()
    [void]$md.AppendLine('PostgreSQL')
    $actual = $null; $tablas = 0; $vistas = 0; $seccion = $null
    foreach ($f in $filas) {
        $p = $f -split "`t"
        if ($p.Count -lt 8) { continue }
        $objeto = "$($p[0]).$($p[1])"
        $esVista = $p[2] -eq 'VIEW'
        $titulo = $(if ($esVista) { 'Vistas' } else { 'Tablas' })
        if ($titulo -ne $seccion) { [void]$md.AppendLine(); [void]$md.AppendLine("## $titulo"); $seccion = $titulo }
        if ($objeto -ne $actual) {
            if ($esVista) { $vistas++ } else { $tablas++ }
            [void]$md.AppendLine()
            [void]$md.AppendLine("### $objeto")
            [void]$md.AppendLine()
            [void]$md.AppendLine('| Columna | Tipo | Nulo | Default | Clave |')
            [void]$md.AppendLine('|---|---|---|---|---|')
            $actual = $objeto
        }
        $clave = $p[7] -replace 'PRIMARY KEY', 'PK' -replace 'FOREIGN KEY', 'FK' -replace 'UNIQUE', 'UQ'
        $nulo = $(if ($p[5] -eq 'YES') { 'sí' } else { 'no' })
        [void]$md.AppendLine("| $(Celda $p[3]) | $(Celda $p[4]) | $nulo | $(Celda $p[6]) | $(Celda $clave) |")
    }
    Escribir-Archivo (Join-Path $destino 'INVENTARIO.md') $md.ToString() $Utf8SinBom
    return [pscustomobject]@{ Tablas = $tablas; Vistas = $vistas }
}

# ============================================================================================
# Ejecución
# ============================================================================================

if ($SqlServidor.Count -gt 0) {
    $credencial = $SqlCredencial
    if (-not $credencial -and $SqlUsuario) { $credencial = Get-Credential -UserName $SqlUsuario -Message 'Contraseña de SQL Server' }

    foreach ($servidor in $SqlServidor) {
        Write-Host "SQL Server $servidor" -ForegroundColor Cyan
        $cn = Abrir-Sql $servidor 'master' $credencial
        try {
            $bases = Consultar $cn "SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 AND name NOT IN ('ReportServer', 'ReportServerTempDB', 'SSISDB', 'distribution') ORDER BY name"
            $version = (Consultar $cn "SELECT CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(40)) + ' ' + CAST(SERVERPROPERTY('Edition') AS nvarchar(80)) AS v").Rows[0].v
        } finally { $cn.Dispose() }

        $lista = @($bases.Rows | ForEach-Object { $_.name } | Where-Object { $SqlBases.Count -eq 0 -or $SqlBases -contains $_ })
        $Resumen.Add("## SQL Server ``$servidor``")
        $Resumen.Add('')
        $Resumen.Add("Versión: $version")
        $Resumen.Add('')
        $Resumen.Add('| Base | Tablas | Vistas | Procedimientos | Funciones | Avisos |')
        $Resumen.Add('|---|---:|---:|---:|---:|---:|')
        foreach ($base in $lista) {
            Write-Host "  $base ... " -NoNewline
            try {
                $destino = Join-Path $Salida ("sqlserver\" + (Nombre-Carpeta $servidor) + "\" + (Nombre-Carpeta $base))
                $r = Exportar-BaseSql $servidor $base $credencial $destino
                Write-Host "$($r.Tablas) tablas, $($r.Vistas) vistas, $($r.Procs) procedimientos" -ForegroundColor Green
                $Resumen.Add("| [$base](sqlserver/$(Nombre-Carpeta $servidor)/$(Nombre-Carpeta $base)/INVENTARIO.md) | $($r.Tablas) | $($r.Vistas) | $($r.Procs) | $($r.Funciones) | $($r.Avisos) |")
            } catch {
                Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
                $Resumen.Add("| $base | error: $(Celda $_.Exception.Message) | | | | |")
            }
        }
        $Resumen.Add('')
    }
}

if ($PgHost) {
    $bin = Buscar-PgBin
    # Si PGPASSWORD ya viene en el entorno (tarea programada, CI), se usa sin preguntar y no se borra al final.
    $claveDelEntorno = [bool]$env:PGPASSWORD
    $ptr = [IntPtr]::Zero
    if (-not $claveDelEntorno) {
        $clave = Read-Host "Contraseña de PostgreSQL para $PgUsuario@$PgHost" -AsSecureString
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($clave)
    }
    $codificacionConsola = [Console]::OutputEncoding
    try {
        # Sin esto, en Windows psql/pg_dump usan la página de códigos local y los acentos se dañan.
        $env:PGCLIENTENCODING = 'UTF8'
        [Console]::OutputEncoding = $Utf8SinBom
        # Solo vive en este proceso mientras corre la exportación.
        if (-not $claveDelEntorno) { $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
        Write-Host "PostgreSQL $PgHost`:$PgPuerto (herramientas en $bin)" -ForegroundColor Cyan
        $todas = Psql $bin 'postgres' "SELECT datname FROM pg_database WHERE NOT datistemplate AND datallowconn AND datname <> 'postgres' ORDER BY 1"
        $version = @(Psql $bin 'postgres' 'SHOW server_version')[0]   # @() evita que una sola línea se trate como texto
        $lista = @($todas | Where-Object { $PgBases.Count -eq 0 -or $PgBases -contains $_ })

        $Resumen.Add("## PostgreSQL ``$PgHost`:$PgPuerto``")
        $Resumen.Add('')
        $Resumen.Add("Versión: $version")
        $Resumen.Add('')
        $Resumen.Add('| Base | Tablas | Vistas |')
        $Resumen.Add('|---|---:|---:|')
        foreach ($base in $lista) {
            Write-Host "  $base ... " -NoNewline
            try {
                $carpeta = (Nombre-Carpeta "$PgHost-$PgPuerto") + '\' + (Nombre-Carpeta $base)
                $r = Exportar-BasePg $bin $base (Join-Path $Salida "postgresql\$carpeta")
                Write-Host "$($r.Tablas) tablas, $($r.Vistas) vistas" -ForegroundColor Green
                $Resumen.Add("| [$base](postgresql/$($carpeta -replace '\\', '/')/INVENTARIO.md) | $($r.Tablas) | $($r.Vistas) |")
            } catch {
                Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
                $Resumen.Add("| $base | error: $(Celda $_.Exception.Message) | |")
            }
        }
        $Resumen.Add('')
    } finally {
        if (-not $claveDelEntorno) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
        Remove-Item Env:PGCLIENTENCODING -ErrorAction SilentlyContinue
        [Console]::OutputEncoding = $codificacionConsola
        if ($ptr -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
    }
}

$encabezado = @('# Estructuras de bases de datos', '', "Última exportación: $(Get-Date -Format 'yyyy-MM-dd HH:mm')", '')
Escribir-Archivo (Join-Path $Salida 'RESUMEN.md') (($encabezado + $Resumen) -join "`n") $Utf8SinBom
Write-Host "Listo: $Salida" -ForegroundColor Cyan
