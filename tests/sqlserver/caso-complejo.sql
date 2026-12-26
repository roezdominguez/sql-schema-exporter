SET NOCOUNT ON;
GO
CREATE SCHEMA ventas;
GO
CREATE TYPE dbo.Codigo FROM nvarchar(20) NOT NULL;
GO
CREATE TYPE dbo.ListaIds AS TABLE (Id int NOT NULL, Nota nvarchar(50) NULL);
GO
CREATE SEQUENCE ventas.seq_pedido AS bigint START WITH 1000 INCREMENT BY 5 MINVALUE 1 MAXVALUE 999999999 NO CYCLE CACHE 20;
GO
-- Función usada por una columna calculada y por un default: tiene que crearse ANTES que la tabla
CREATE FUNCTION dbo.fn_iva(@neto decimal(18, 2)) RETURNS decimal(18, 2) WITH SCHEMABINDING AS
BEGIN
    RETURN @neto * 1.21;
END
GO
CREATE FUNCTION dbo.fn_hoy() RETURNS date AS BEGIN RETURN CAST(SYSUTCDATETIME() AS date); END
GO
CREATE TABLE ventas.clientes (
    Id int IDENTITY(10, 2) NOT NULL CONSTRAINT PK_clientes PRIMARY KEY CLUSTERED,
    Codigo dbo.Codigo,
    Nombre nvarchar(100) COLLATE Latin1_General_BIN NOT NULL,
    Email varchar(200) NULL CONSTRAINT UQ_clientes_email UNIQUE NONCLUSTERED,
    Notas nvarchar(max) NULL,
    Alta datetime2(3) NOT NULL CONSTRAINT DF_clientes_alta DEFAULT SYSUTCDATETIME(),
    Activo bit NOT NULL CONSTRAINT DF_clientes_activo DEFAULT 1,
    Guid uniqueidentifier ROWGUIDCOL NOT NULL CONSTRAINT DF_clientes_guid DEFAULT NEWSEQUENTIALID(),
    CONSTRAINT CK_clientes_nombre CHECK (LEN(Nombre) > 1)
);
GO
CREATE TABLE ventas.pedidos (
    Id bigint NOT NULL CONSTRAINT DF_pedidos_id DEFAULT NEXT VALUE FOR ventas.seq_pedido,
    ClienteId int NOT NULL,
    Neto decimal(18, 2) NOT NULL,
    Total AS dbo.fn_iva(Neto) PERSISTED,
    Fecha date NOT NULL CONSTRAINT DF_pedidos_fecha DEFAULT dbo.fn_hoy(),
    Estado char(3) NOT NULL,
    Peso float NULL,
    Hash varbinary(32) NULL,
    CONSTRAINT PK_pedidos PRIMARY KEY NONCLUSTERED (Id DESC),
    CONSTRAINT CK_pedidos_estado CHECK (Estado IN ('NUE', 'ENV', 'ENT')),
    CONSTRAINT CK_pedidos_neto CHECK NOT FOR REPLICATION (Neto >= 0)
);
GO
CREATE TABLE dbo.pedido_items (
    PedidoId bigint NOT NULL,
    Linea smallint NOT NULL,
    Sku varchar(30) NOT NULL,
    Cantidad int NOT NULL,
    CONSTRAINT PK_pedido_items PRIMARY KEY (PedidoId, Linea) WITH (FILLFACTOR = 80)
);
GO
CREATE CLUSTERED INDEX CX_pedidos_fecha ON ventas.pedidos (Fecha, ClienteId);
CREATE INDEX IX_pedidos_estado ON ventas.pedidos (Estado) INCLUDE (Neto, Total) WHERE Estado <> 'ENT';
CREATE UNIQUE INDEX UX_items_sku ON dbo.pedido_items (PedidoId, Sku DESC);
GO
ALTER TABLE ventas.pedidos ADD CONSTRAINT FK_pedidos_clientes FOREIGN KEY (ClienteId) REFERENCES ventas.clientes (Id) ON DELETE CASCADE;
ALTER TABLE dbo.pedido_items ADD CONSTRAINT FK_items_pedidos FOREIGN KEY (PedidoId) REFERENCES ventas.pedidos (Id) ON UPDATE NO ACTION ON DELETE CASCADE;
ALTER TABLE dbo.pedido_items NOCHECK CONSTRAINT FK_items_pedidos;
GO
-- Vista base con nombre que va DESPUÉS en orden alfabético: prueba el orden por dependencias
CREATE VIEW ventas.z_pedidos_base WITH SCHEMABINDING AS
SELECT p.Id, p.ClienteId, p.Neto, p.Estado FROM ventas.pedidos p;
GO
CREATE VIEW ventas.a_resumen AS
SELECT b.ClienteId, COUNT(*) AS Pedidos, SUM(b.Neto) AS Neto FROM ventas.z_pedidos_base b GROUP BY b.ClienteId;
GO
CREATE VIEW ventas.v_indexada WITH SCHEMABINDING AS
SELECT p.ClienteId, COUNT_BIG(*) AS Cantidad FROM ventas.pedidos p GROUP BY p.ClienteId;
GO
CREATE UNIQUE CLUSTERED INDEX CX_v_indexada ON ventas.v_indexada (ClienteId);
GO
CREATE FUNCTION ventas.fn_pedidos_de(@cliente int) RETURNS TABLE AS
RETURN SELECT * FROM ventas.a_resumen WHERE ClienteId = @cliente;
GO
CREATE FUNCTION dbo.fn_tabla() RETURNS @r TABLE (n int) AS BEGIN INSERT @r VALUES (1); RETURN; END
GO
SET QUOTED_IDENTIFIER OFF;
GO
CREATE PROCEDURE dbo.sp_legacy AS SELECT "texto con comillas dobles" AS x;
GO
SET QUOTED_IDENTIFIER ON;
GO
CREATE PROCEDURE ventas.sp_alta_pedido @cliente int, @neto decimal(18, 2), @items dbo.ListaIds READONLY AS
BEGIN
    INSERT ventas.pedidos (ClienteId, Neto, Estado) VALUES (@cliente, @neto, 'NUE');
    SELECT * FROM ventas.fn_pedidos_de(@cliente);
END
GO
CREATE TRIGGER ventas.tr_clientes_upd ON ventas.clientes AFTER UPDATE AS
BEGIN
    SET NOCOUNT ON;
    UPDATE c SET Notas = N'modificado' FROM ventas.clientes c JOIN inserted i ON i.Id = c.Id;
END
GO
DISABLE TRIGGER ventas.tr_clientes_upd ON ventas.clientes;
GO
CREATE TRIGGER tr_ddl_auditoria ON DATABASE FOR CREATE_TABLE AS BEGIN SET NOCOUNT ON; END
GO
CREATE SYNONYM dbo.Clientes FOR ventas.clientes;
GO
