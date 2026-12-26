-- Huella estructural de una base PostgreSQL: una línea por elemento, ordenadas.
SELECT x FROM (
    SELECT 'COL ' || table_schema || '.' || table_name || '.' || column_name || ' ' || data_type || ' ' || udt_name
           || ' null=' || is_nullable || ' def=' || coalesce(column_default, '') || ' gen=' || coalesce(generation_expression, '')
           || ' id=' || is_identity || coalesce(' ' || identity_generation, '') AS x
      FROM information_schema.columns WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
    UNION ALL
    SELECT 'IDX ' || schemaname || '.' || indexname || ' ' || indexdef
      FROM pg_indexes WHERE schemaname NOT IN ('pg_catalog', 'information_schema')
    UNION ALL
    SELECT 'CON ' || n.nspname || '.' || c.conname || ' ' || pg_get_constraintdef(c.oid)
      FROM pg_constraint c JOIN pg_namespace n ON n.oid = c.connamespace
     WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
    UNION ALL
    SELECT 'VIEW ' || schemaname || '.' || viewname || ' ' || md5(definition)
      FROM pg_views WHERE schemaname NOT IN ('pg_catalog', 'information_schema')
    UNION ALL
    SELECT 'MVIEW ' || schemaname || '.' || matviewname || ' ' || md5(definition) FROM pg_matviews
    UNION ALL
    SELECT 'FUNC ' || n.nspname || '.' || p.proname || ' ' || md5(pg_get_functiondef(p.oid))
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname NOT IN ('pg_catalog', 'information_schema') AND p.prokind IN ('f', 'p')
    UNION ALL
    SELECT 'TRG ' || t.tgname || ' ' || pg_get_triggerdef(t.oid) FROM pg_trigger t WHERE NOT t.tgisinternal
    UNION ALL
    SELECT 'TYPE ' || n.nspname || '.' || t.typname || ' ' || t.typtype::text   -- "char" necesita conversión explícita
      FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
     WHERE n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast') AND t.typtype IN ('e', 'd')
    UNION ALL
    SELECT 'SEQ ' || schemaname || '.' || sequencename || ' ' || start_value || ' ' || increment_by FROM pg_sequences
    UNION ALL
    SELECT 'CMT ' || c.relname || '.' || coalesce(a.attname, '') || ' ' || d.description
      FROM pg_description d
      JOIN pg_class c ON c.oid = d.objoid AND d.classoid = 'pg_class'::regclass
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = d.objsubid AND d.objsubid > 0
     WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
) h ORDER BY x;
