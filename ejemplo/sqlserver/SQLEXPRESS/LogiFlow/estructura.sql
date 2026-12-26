-- Estructura de la base [LogiFlow]
-- Collation original: Modern_Spanish_CI_AS · nivel de compatibilidad: 160
-- Ejecutar sobre una base VACÍA, por ejemplo:
--   sqlcmd -S servidor -d NuevaBase -f 65001 -b -i estructura.sql
-- Solo estructura: no contiene datos, usuarios ni permisos.
SET NOCOUNT ON;
SET ANSI_NULLS, ANSI_PADDING, ANSI_WARNINGS, ARITHABORT, CONCAT_NULL_YIELDS_NULL, QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;
GO

-- ==========================================================================================
-- Secuencias
-- ==========================================================================================
CREATE SEQUENCE [dbo].[seq_tracking] AS int START WITH 1 INCREMENT BY 1 MINVALUE -2147483648 MAXVALUE 2147483647 NO CYCLE;
GO

-- ==========================================================================================
-- Tablas (con clave primaria, únicas, checks y defaults)
-- ==========================================================================================
CREATE TABLE [dbo].[jobs] (
    [Id] bigint IDENTITY(1, 1) NOT NULL,
    [Type] nvarchar(50) NOT NULL,
    [Payload] nvarchar(max) NOT NULL,
    [Status] nvarchar(20) NOT NULL CONSTRAINT [DF_jobs_status] DEFAULT ('PENDING'),
    [Attempts] int NOT NULL CONSTRAINT [DF_jobs_attempts] DEFAULT ((0)),
    [MaxAttempts] int NOT NULL CONSTRAINT [DF_jobs_max] DEFAULT ((3)),
    [AvailableAt] datetime2(3) NOT NULL CONSTRAINT [DF_jobs_available] DEFAULT (sysutcdatetime()),
    [IdempotencyKey] nvarchar(100) NULL,
    [WorkerId] nvarchar(120) NULL,
    [ClaimToken] uniqueidentifier NULL,
    [LeaseUntil] datetime2(3) NULL,
    [HeartbeatAt] datetime2(3) NULL,
    [StartedAt] datetime2(3) NULL,
    [CompletedAt] datetime2(3) NULL,
    [ProcessedBy] nvarchar(120) NULL,
    [Result] nvarchar(400) NULL,
    [ErrorMessage] nvarchar(2000) NULL,
    [CreatedAt] datetime2(3) NOT NULL CONSTRAINT [DF_jobs_created] DEFAULT (sysutcdatetime()),
    CONSTRAINT [PK__jobs__3214EC07E6F3FF16] PRIMARY KEY CLUSTERED ([Id] ASC)
);
GO
CREATE TABLE [dbo].[shipment_events] (
    [Id] bigint IDENTITY(1, 1) NOT NULL,
    [ShipmentId] bigint NOT NULL,
    [Status] nvarchar(20) NOT NULL,
    [Note] nvarchar(200) NULL,
    [Source] nvarchar(40) NOT NULL,
    [CreatedAt] datetime2(3) NOT NULL CONSTRAINT [DF_events_created] DEFAULT (sysutcdatetime()),
    CONSTRAINT [PK__shipment__3214EC0779A2231D] PRIMARY KEY CLUSTERED ([Id] ASC)
);
GO
CREATE TABLE [dbo].[shipments] (
    [Id] bigint IDENTITY(1, 1) NOT NULL,
    [TrackingCode] nvarchar(20) NOT NULL,
    [ExternalRef] nvarchar(40) NOT NULL,
    [Customer] nvarchar(100) NOT NULL,
    [City] nvarchar(60) NOT NULL,
    [Carrier] nvarchar(40) NOT NULL,
    [Warehouse] nvarchar(30) NOT NULL,
    [Packages] int NOT NULL,
    [Status] nvarchar(20) NOT NULL,
    [PromisedDate] date NOT NULL,
    [CreatedAt] datetime2(3) NOT NULL CONSTRAINT [DF_shipments_created] DEFAULT (sysutcdatetime()),
    [UpdatedAt] datetime2(3) NOT NULL CONSTRAINT [DF_shipments_updated] DEFAULT (sysutcdatetime()),
    CONSTRAINT [PK__shipment__3214EC078A2959D7] PRIMARY KEY CLUSTERED ([Id] ASC),
    CONSTRAINT [UQ_shipments_external] UNIQUE NONCLUSTERED ([ExternalRef] ASC),
    CONSTRAINT [UQ_shipments_tracking] UNIQUE NONCLUSTERED ([TrackingCode] ASC)
);
GO
CREATE TABLE [dbo].[sync_runs] (
    [Id] bigint IDENTITY(1, 1) NOT NULL,
    [Trigger] nvarchar(20) NOT NULL,
    [StartedAt] datetime2(3) NOT NULL,
    [FinishedAt] datetime2(3) NULL,
    [Updated] int NOT NULL CONSTRAINT [DF_sync_updated] DEFAULT ((0)),
    [Created] int NOT NULL CONSTRAINT [DF_sync_created] DEFAULT ((0)),
    [Error] nvarchar(1000) NULL,
    CONSTRAINT [PK__sync_run__3214EC0739488F84] PRIMARY KEY CLUSTERED ([Id] ASC)
);
GO
CREATE TABLE [dbo].[user_permissions] (
    [UserId] int NOT NULL,
    [Permission] nvarchar(50) NOT NULL,
    CONSTRAINT [PK_user_permissions] PRIMARY KEY CLUSTERED ([UserId] ASC, [Permission] ASC)
);
GO
CREATE TABLE [dbo].[users] (
    [Id] int IDENTITY(1, 1) NOT NULL,
    [Username] nvarchar(50) NOT NULL,
    [DisplayName] nvarchar(100) NOT NULL,
    [PasswordHash] nvarchar(200) NOT NULL,
    [Role] nvarchar(30) NOT NULL,
    [Warehouse] nvarchar(30) NULL,
    [IsActive] bit NOT NULL CONSTRAINT [DF_users_active] DEFAULT ((1)),
    CONSTRAINT [PK__users__3214EC07EE4E49A6] PRIMARY KEY CLUSTERED ([Id] ASC),
    CONSTRAINT [UQ_users_username] UNIQUE NONCLUSTERED ([Username] ASC)
);
GO

-- ==========================================================================================
-- Índices
-- ==========================================================================================
CREATE NONCLUSTERED INDEX [IX_shipments_warehouse_status] ON [dbo].[shipments] ([Warehouse] ASC, [Status] ASC) INCLUDE ([PromisedDate]);
GO
CREATE NONCLUSTERED INDEX [IX_shipment_events_shipment] ON [dbo].[shipment_events] ([ShipmentId] ASC, [Id] ASC);
GO
CREATE NONCLUSTERED INDEX [IX_jobs_claim] ON [dbo].[jobs] ([Status] ASC, [AvailableAt] ASC, [Id] ASC) INCLUDE ([LeaseUntil], [Attempts], [MaxAttempts]);
GO
CREATE UNIQUE NONCLUSTERED INDEX [UX_jobs_idempotency] ON [dbo].[jobs] ([IdempotencyKey] ASC) WHERE ([IdempotencyKey] IS NOT NULL);
GO

-- ==========================================================================================
-- Claves foráneas
-- ==========================================================================================
ALTER TABLE [dbo].[user_permissions] ADD CONSTRAINT [FK_user_permissions_user] FOREIGN KEY ([UserId]) REFERENCES [dbo].[users] ([Id]);
GO
ALTER TABLE [dbo].[shipment_events] ADD CONSTRAINT [FK_events_shipment] FOREIGN KEY ([ShipmentId]) REFERENCES [dbo].[shipments] ([Id]);
GO

-- ==========================================================================================
-- Procedimientos almacenados
-- ==========================================================================================
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

CREATE   PROCEDURE dbo.usp_ClaimJob
    @WorkerId     nvarchar(120),
    @LeaseSeconds int = 30
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @LeaseSeconds < 5 OR @LeaseSeconds > 3600
        THROW 50001, 'LeaseSeconds fuera de rango (5-3600).', 1;

    DECLARE @now datetime2(3) = SYSUTCDATETIME();

    -- Trabajos abandonados que ya agotaron los intentos: se cierran como ERROR en vez de reintentarse.
    UPDATE dbo.jobs
       SET Status = 'ERROR', CompletedAt = @now, ProcessedBy = WorkerId,
           ErrorMessage = 'Lease vencido sin intentos disponibles',
           WorkerId = NULL, ClaimToken = NULL, LeaseUntil = NULL, HeartbeatAt = NULL
     WHERE Status = 'PROCESSING' AND LeaseUntil < @now AND Attempts >= MaxAttempts;

    WITH candidate AS (
        SELECT TOP (1) *
          FROM dbo.jobs WITH (UPDLOCK, READPAST, ROWLOCK)
         WHERE Attempts < MaxAttempts
           AND (   (Status = 'PENDING'    AND AvailableAt <= @now)
                OR (Status = 'PROCESSING' AND LeaseUntil  <  @now))   -- recuperación de instancias caídas
         ORDER BY AvailableAt, Id
    )
    UPDATE candidate
       SET Status      = 'PROCESSING',
           WorkerId    = @WorkerId,
           ClaimToken  = NEWID(),
           LeaseUntil  = DATEADD(second, @LeaseSeconds, @now),
           HeartbeatAt = @now,
           StartedAt   = @now,
           Attempts    = Attempts + 1
    OUTPUT inserted.Id, inserted.Type, inserted.Payload, inserted.ClaimToken, inserted.Attempts, inserted.MaxAttempts;
END
GO
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

CREATE   PROCEDURE dbo.usp_EnqueueJob
    @Type           nvarchar(50),
    @Payload        nvarchar(max),
    @IdempotencyKey nvarchar(100) = NULL,
    @MaxAttempts    int = 3
AS
BEGIN
    SET NOCOUNT ON;

    IF @IdempotencyKey IS NOT NULL
    BEGIN
        DECLARE @existing bigint = (SELECT Id FROM dbo.jobs WHERE IdempotencyKey = @IdempotencyKey);
        IF @existing IS NOT NULL
        BEGIN
            SELECT @existing AS Id, CAST(0 AS bit) AS Created;
            RETURN;
        END
    END

    BEGIN TRY
        INSERT dbo.jobs (Type, Payload, IdempotencyKey, MaxAttempts)
        VALUES (@Type, @Payload, @IdempotencyKey, @MaxAttempts);
        SELECT CAST(SCOPE_IDENTITY() AS bigint) AS Id, CAST(1 AS bit) AS Created;
    END TRY
    BEGIN CATCH
        -- Dos solicitudes con la misma clave al mismo tiempo: gana una, la otra recibe el Id existente.
        IF ERROR_NUMBER() IN (2601, 2627)
            SELECT Id, CAST(0 AS bit) AS Created FROM dbo.jobs WHERE IdempotencyKey = @IdempotencyKey;
        ELSE
            THROW;
    END CATCH
END
GO
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

CREATE   PROCEDURE dbo.usp_FinishJob
    @Id      bigint,
    @Token   uniqueidentifier,
    @Success bit,
    @Result  nvarchar(400)  = NULL,
    @Error   nvarchar(2000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now datetime2(3) = SYSUTCDATETIME();

    -- En SQL Server todas las expresiones del SET leen los valores previos a la actualización.
    UPDATE dbo.jobs
       SET Status       = CASE WHEN @Success = 1 THEN 'COMPLETED'
                               WHEN Attempts >= MaxAttempts THEN 'ERROR'
                               ELSE 'PENDING' END,
           AvailableAt  = CASE WHEN @Success = 0 AND Attempts < MaxAttempts
                               THEN DATEADD(second, 5 * POWER(2, Attempts - 1), @now)   -- 5s, 10s, 20s...
                               ELSE AvailableAt END,
           CompletedAt  = CASE WHEN @Success = 1 OR Attempts >= MaxAttempts THEN @now ELSE NULL END,
           ProcessedBy  = CASE WHEN @Success = 1 OR Attempts >= MaxAttempts THEN WorkerId ELSE ProcessedBy END,
           Result       = @Result,
           ErrorMessage = CASE WHEN @Success = 1 THEN NULL ELSE @Error END,
           WorkerId = NULL, ClaimToken = NULL, LeaseUntil = NULL, HeartbeatAt = NULL
     WHERE Id = @Id AND ClaimToken = @Token AND Status = 'PROCESSING';

    SELECT @@ROWCOUNT AS Updated;   -- 0 = otra instancia ya recuperó el trabajo; este resultado se descarta
END
GO
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

CREATE   PROCEDURE dbo.usp_HeartbeatJob
    @Id           bigint,
    @Token        uniqueidentifier,
    @LeaseSeconds int = 30
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now datetime2(3) = SYSUTCDATETIME();

    UPDATE dbo.jobs
       SET LeaseUntil = DATEADD(second, @LeaseSeconds, @now), HeartbeatAt = @now
     WHERE Id = @Id AND ClaimToken = @Token AND Status = 'PROCESSING' AND LeaseUntil > @now;

    SELECT @@ROWCOUNT AS Updated;   -- 0 = se perdió el lease: el worker debe abandonar el trabajo
END
GO
