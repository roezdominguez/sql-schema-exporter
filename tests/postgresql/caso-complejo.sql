-- Casos difíciles para la prueba de ida y vuelta en PostgreSQL.
CREATE SCHEMA ventas;

CREATE TYPE ventas.estado AS ENUM ('nuevo', 'enviado', 'entregado');
CREATE DOMAIN ventas.email AS text CHECK (VALUE ~ '^[^@]+@[^@]+$');
CREATE SEQUENCE ventas.seq_pedido START 1000 INCREMENT 5;

CREATE TABLE ventas.clientes (
    id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre text NOT NULL CONSTRAINT ck_clientes_nombre CHECK (length(nombre) > 1),
    email  ventas.email CONSTRAINT uq_clientes_email UNIQUE,
    datos  jsonb NOT NULL DEFAULT '{}'::jsonb,
    alta   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE ventas.pedidos (
    id         bigint PRIMARY KEY DEFAULT nextval('ventas.seq_pedido'),
    cliente_id bigint NOT NULL REFERENCES ventas.clientes (id) ON DELETE CASCADE,
    estado     ventas.estado NOT NULL DEFAULT 'nuevo',
    neto       numeric(18, 2) NOT NULL,
    total      numeric(18, 2) GENERATED ALWAYS AS (neto * 1.21) STORED,
    creado     timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX ix_pedidos_pendientes ON ventas.pedidos (creado DESC) WHERE estado <> 'entregado';
CREATE INDEX ix_clientes_datos ON ventas.clientes USING gin (datos);

-- La vista base tiene un nombre posterior en orden alfabético: prueba el orden por dependencias.
CREATE VIEW ventas.z_base AS SELECT id, cliente_id, neto FROM ventas.pedidos;
CREATE VIEW ventas.a_resumen AS
    SELECT cliente_id, count(*) AS pedidos, sum(neto) AS neto FROM ventas.z_base GROUP BY cliente_id;
CREATE MATERIALIZED VIEW ventas.mv_por_estado AS SELECT estado, count(*) AS cantidad FROM ventas.pedidos GROUP BY estado;

CREATE FUNCTION ventas.tocar_creado() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.creado := now();
    RETURN NEW;
END
$$;
CREATE TRIGGER tr_pedidos_creado BEFORE UPDATE ON ventas.pedidos FOR EACH ROW EXECUTE FUNCTION ventas.tocar_creado();

CREATE FUNCTION ventas.total_cliente(p_id bigint) RETURNS numeric LANGUAGE sql STABLE AS $$
    SELECT coalesce(sum(neto), 0) FROM ventas.pedidos WHERE cliente_id = p_id
$$;

COMMENT ON TABLE ventas.clientes IS 'Clientes de la prueba';
COMMENT ON COLUMN ventas.pedidos.total IS 'Neto más IVA, calculado';
