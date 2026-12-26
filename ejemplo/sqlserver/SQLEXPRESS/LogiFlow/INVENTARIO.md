# LogiFlow

SQL Server · collation `Modern_Spanish_CI_AS` · compatibilidad 160

| Objeto | Cantidad |
|---|---:|
| Tablas | 6 |
| Vistas | 0 |
| Procedimientos | 4 |
| Funciones | 0 |
| Triggers | 0 |
| Claves foráneas | 2 |

## Tablas

### dbo.jobs

| Columna | Tipo | Nulo | Default / cálculo | Clave |
|---|---|---|---|---|
| Id | bigint identity | no |  | PK |
| Type | nvarchar(50) | no |  |  |
| Payload | nvarchar(max) | no |  |  |
| Status | nvarchar(20) | no | ('PENDING') |  |
| Attempts | int | no | ((0)) |  |
| MaxAttempts | int | no | ((3)) |  |
| AvailableAt | datetime2(3) | no | (sysutcdatetime()) |  |
| IdempotencyKey | nvarchar(100) | sí |  |  |
| WorkerId | nvarchar(120) | sí |  |  |
| ClaimToken | uniqueidentifier | sí |  |  |
| LeaseUntil | datetime2(3) | sí |  |  |
| HeartbeatAt | datetime2(3) | sí |  |  |
| StartedAt | datetime2(3) | sí |  |  |
| CompletedAt | datetime2(3) | sí |  |  |
| ProcessedBy | nvarchar(120) | sí |  |  |
| Result | nvarchar(400) | sí |  |  |
| ErrorMessage | nvarchar(2000) | sí |  |  |
| CreatedAt | datetime2(3) | no | (sysutcdatetime()) |  |

### dbo.shipment_events

| Columna | Tipo | Nulo | Default / cálculo | Clave |
|---|---|---|---|---|
| Id | bigint identity | no |  | PK |
| ShipmentId | bigint | no |  | FK → dbo.shipments |
| Status | nvarchar(20) | no |  |  |
| Note | nvarchar(200) | sí |  |  |
| Source | nvarchar(40) | no |  |  |
| CreatedAt | datetime2(3) | no | (sysutcdatetime()) |  |

### dbo.shipments

| Columna | Tipo | Nulo | Default / cálculo | Clave |
|---|---|---|---|---|
| Id | bigint identity | no |  | PK |
| TrackingCode | nvarchar(20) | no |  |  |
| ExternalRef | nvarchar(40) | no |  |  |
| Customer | nvarchar(100) | no |  |  |
| City | nvarchar(60) | no |  |  |
| Carrier | nvarchar(40) | no |  |  |
| Warehouse | nvarchar(30) | no |  |  |
| Packages | int | no |  |  |
| Status | nvarchar(20) | no |  |  |
| PromisedDate | date | no |  |  |
| CreatedAt | datetime2(3) | no | (sysutcdatetime()) |  |
| UpdatedAt | datetime2(3) | no | (sysutcdatetime()) |  |

### dbo.sync_runs

| Columna | Tipo | Nulo | Default / cálculo | Clave |
|---|---|---|---|---|
| Id | bigint identity | no |  | PK |
| Trigger | nvarchar(20) | no |  |  |
| StartedAt | datetime2(3) | no |  |  |
| FinishedAt | datetime2(3) | sí |  |  |
| Updated | int | no | ((0)) |  |
| Created | int | no | ((0)) |  |
| Error | nvarchar(1000) | sí |  |  |

### dbo.user_permissions

| Columna | Tipo | Nulo | Default / cálculo | Clave |
|---|---|---|---|---|
| UserId | int | no |  | PK, FK → dbo.users |
| Permission | nvarchar(50) | no |  | PK |

### dbo.users

| Columna | Tipo | Nulo | Default / cálculo | Clave |
|---|---|---|---|---|
| Id | int identity | no |  | PK |
| Username | nvarchar(50) | no |  |  |
| DisplayName | nvarchar(100) | no |  |  |
| PasswordHash | nvarchar(200) | no |  |  |
| Role | nvarchar(30) | no |  |  |
| Warehouse | nvarchar(30) | sí |  |  |
| IsActive | bit | no | ((1)) |  |

## Procedimientos, funciones y triggers

| Objeto | Tipo | Tabla |
|---|---|---|
| dbo.usp_ClaimJob | Procedimiento |  |
| dbo.usp_EnqueueJob | Procedimiento |  |
| dbo.usp_FinishJob | Procedimiento |  |
| dbo.usp_HeartbeatJob | Procedimiento |  |
