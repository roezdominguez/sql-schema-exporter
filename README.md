# Exportar-Estructuras

[![Pruebas](https://github.com/roezdominguez/sql-schema-exporter/actions/workflows/pruebas.yml/badge.svg)](https://github.com/roezdominguez/sql-schema-exporter/actions/workflows/pruebas.yml)
![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)
![SQL Server](https://img.shields.io/badge/SQL%20Server-2016%2B-CC2927)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-12%2B-336791)

> **English summary.** A single PowerShell script that exports the current schema (no data) of every SQL Server and
> PostgreSQL database on a server into scripts that rebuild them on an empty server, plus a readable inventory.
> No installation needed: it runs on the Windows PowerShell 5.1 that ships with Windows Server. SQL Server objects are
> ordered by dependency so the script runs top to bottom. CI proves it with a **round trip**: create a database full of
> edge cases, export it, rebuild it from the export and compare both, object by object.

Exporta la estructura **actual** de todas las bases de un servidor SQL Server y PostgreSQL, sin datos, en scripts que
las recrean sobre un servidor vacío. Lo escribí para documentar y poder trasladar las bases de una plataforma en
producción que fueron cambiando durante años, cuando ya nadie tenía claro cuál era la estructura vigente.

## Por qué no otra herramienta

| | SSMS «Generar scripts» | `sqlpackage` / dacpac | **Exportar-Estructuras** |
|---|---|---|---|
| Instalación en el servidor | SSMS | sqlpackage + .NET | **Ninguna** |
| Todas las bases de una vez | No | No | **Sí, y de los dos motores** |
| Resultado legible y versionable en git | Parcial | No (binario) | **Sí, sin fechas ni ruido** |
| Inventario de tablas y columnas | No | No | **Sí** |
| Automatizable | No | Sí | **Sí** |

## Uso

```powershell
# SQL Server con autenticación de Windows + PostgreSQL (pide la contraseña sin mostrarla)
.\Exportar-Estructuras.ps1 -SqlServidor '.\SQLEXPRESS' -SqlConfiarCertificado -PgHost 127.0.0.1 -PgPuerto 5432 -PgUsuario postgres

# SQL Server con usuario SQL
.\Exportar-Estructuras.ps1 -SqlServidor 'servidor,1433' -SqlUsuario lector

# Sin preguntas, para una tarea programada
$env:PGPASSWORD = '...'
.\Exportar-Estructuras.ps1 -SqlServidor 'localhost' -SqlCredencial $cred -PgHost 127.0.0.1
```

`Get-Help .\Exportar-Estructuras.ps1 -Full` muestra todos los parámetros. Las contraseñas se piden en la consola,
o se toman de un `PSCredential` y de `PGPASSWORD`, y nunca se escriben en disco.

Resultado:

```
estructuras/
├── RESUMEN.md                          índice de todas las bases
├── sqlserver/<servidor>/<base>/
│   ├── estructura.sql                  script ejecutable, ordenado por dependencias
│   └── INVENTARIO.md                   tablas, vistas y columnas
└── postgresql/<host-puerto>/<base>/
    ├── estructura.sql                  pg_dump --schema-only, sin dueños ni permisos
    └── INVENTARIO.md
```

Ver [`ejemplo/`](ejemplo/RESUMEN.md): la salida real para la base de
[LogiFlow](https://github.com/roezdominguez/logistics-platform-demo), con su
[script](ejemplo/sqlserver/SQLEXPRESS/LogiFlow/estructura.sql) y su
[inventario](ejemplo/sqlserver/SQLEXPRESS/LogiFlow/INVENTARIO.md).

## Qué resuelve en SQL Server

El script se genera desde las vistas de catálogo (`sys.*`) en este orden, para que se ejecute de corrido:

1. Esquemas, tipos alias y de tabla, secuencias.
2. **Funciones que las tablas necesitan antes de existir**: las que usan columnas calculadas, defaults o checks.
   SQL Server registra esa dependencia en el default (`D`) o el check (`C`), no en la tabla; hay que buscarla ahí.
3. Tablas con identity, defaults, columnas calculadas, collation por columna, PK, UNIQUE y CHECK.
4. Índices: filtrados, con `INCLUDE`, columnas `DESC`, `FILLFACTOR`, columnstore, deshabilitados.
5. Claves foráneas con sus acciones, y su estado si estaban deshabilitadas.
6. Vistas y funciones en **orden topológico** según `sys.sql_expression_dependencies` (los ciclos se avisan), e índices
   de vistas indexadas.
7. Sinónimos, procedimientos y triggers de tabla y de base, con su estado.

Detalles que suelen romper otros exportadores y este contempla:

- El código de cada módulo se copia **byte a byte**, con sus saltos de línea originales (LF o CRLF), y con las opciones
  `ANSI_NULLS` y `QUOTED_IDENTIFIER` con las que se creó.
- `sqlcmd` arranca con `QUOTED_IDENTIFIER OFF`, y así no se pueden crear índices filtrados ni vistas indexadas: el script
  fija las opciones al inicio y las restaura después de cada módulo creado con otras.
- `sys.objects.type` es `char(2)`: una tabla es `'U '`, con espacio.
- Lo que no se puede reproducir (módulos cifrados, CLR, tablas temporales, In-Memory, particiones) se lista como aviso.

En PostgreSQL delega en `pg_dump --schema-only --no-owner --no-privileges` y quita las líneas `\restrict`, que desde la
versión 17.6 llevan una clave aleatoria y harían que git viera cambios en cada exportación.

## Cómo se prueba

[`tests/`](tests) hace una **ida y vuelta** con cada motor y la [CI](.github/workflows/pruebas.yml) la corre en Windows
con PowerShell 5.1:

1. Crea una base con casos difíciles ([SQL Server](tests/sqlserver/caso-complejo.sql), [PostgreSQL](tests/postgresql/caso-complejo.sql)).
2. La exporta.
3. La recrea desde el script exportado en una base vacía, con `sqlcmd` / `psql` tal como lo haría un usuario.
4. Compara las dos con una **huella estructural** ([SQL Server](tests/sqlserver/huella.sql), [PostgreSQL](tests/postgresql/huella.sql)):
   columnas, tipos, nulos, identity, defaults, columnas calculadas, collation, índices, restricciones, FKs, tipos,
   secuencias, sinónimos, estado de triggers y un hash del código de cada vista, función, procedimiento y trigger.
   Cualquier diferencia hace fallar la prueba.

Casos incluidos: vista que depende de otra con nombre posterior en orden alfabético; función usada por una columna
calculada y por un default; vista indexada; índice filtrado con `INCLUDE`; PK `DESC` no agrupada; FK y trigger
deshabilitados; trigger de base; procedimiento creado con `QUOTED_IDENTIFIER OFF`; columna con otra collation; tipos
alias y de tabla; secuencia; sinónimo. En PostgreSQL: enum, dominio con check, identity, columna `GENERATED … STORED`,
índice parcial y GIN, vista materializada, trigger en plpgsql y comentarios.

Para correrlas localmente:

```powershell
.\tests\sqlserver\Probar-IdaYVuelta.ps1 -Servidor '.\SQLEXPRESS' -ConfiarCertificado
$env:PGPASSWORD = '...'; .\tests\postgresql\Probar-IdaYVuelta.ps1 -PgHost 127.0.0.1 -PgPuerto 5432
```

## Recrear una base

```powershell
# SQL Server: crear la base con la collation que figura en la línea 2 del script
sqlcmd -S servidor -Q "CREATE DATABASE NuevaBase COLLATE Modern_Spanish_CI_AS"
sqlcmd -S servidor -d NuevaBase -f 65001 -b -i estructura.sql

# PostgreSQL
createdb -h servidor -U postgres nueva_base
psql -h servidor -U postgres -d nueva_base -v ON_ERROR_STOP=1 -f estructura.sql
```

No se exportan datos, usuarios, logins, permisos ni jobs del Agente: dependen de cada entorno.

## Licencia

[MIT](LICENSE) · Rodrigo Dominguez
