SET NOCOUNT ON;
SELECT x FROM (
 SELECT CONCAT('COL ', s.name COLLATE DATABASE_DEFAULT, '.', t.name COLLATE DATABASE_DEFAULT, '.', c.name COLLATE DATABASE_DEFAULT, ' ', ty.name COLLATE DATABASE_DEFAULT,
        '(', c.max_length, ',', c.precision, ',', c.scale, ') null=', c.is_nullable, ' id=', c.is_identity,
        ' seed=', CAST(ic.seed_value AS varchar(40)), '/', CAST(ic.increment_value AS varchar(40)),
        ' calc=', cc.definition COLLATE DATABASE_DEFAULT, ' persist=', cc.is_persisted,
        ' def=', dc.name COLLATE DATABASE_DEFAULT, ':', dc.definition COLLATE DATABASE_DEFAULT,
        ' coll=', c.collation_name COLLATE DATABASE_DEFAULT) AS x
   FROM sys.columns c JOIN sys.tables t ON t.object_id = c.object_id JOIN sys.schemas s ON s.schema_id = t.schema_id JOIN sys.types ty ON ty.user_type_id = c.user_type_id
   LEFT JOIN sys.identity_columns ic ON ic.object_id = c.object_id AND ic.column_id = c.column_id
   LEFT JOIN sys.computed_columns cc ON cc.object_id = c.object_id AND cc.column_id = c.column_id
   LEFT JOIN sys.default_constraints dc ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
  WHERE t.is_ms_shipped = 0 AND t.name <> 'sysdiagrams'
 UNION ALL
 SELECT CONCAT('IDX ', OBJECT_SCHEMA_NAME(i.object_id) COLLATE DATABASE_DEFAULT, '.', o.name COLLATE DATABASE_DEFAULT, ' ', i.name COLLATE DATABASE_DEFAULT, ' ',
        i.type_desc COLLATE DATABASE_DEFAULT, ' uq=', i.is_unique, ' pk=', i.is_primary_key, ' uc=', i.is_unique_constraint, ' ff=', i.fill_factor,
        ' f=', i.filter_definition COLLATE DATABASE_DEFAULT, ' cols=',
        (SELECT STRING_AGG(CONCAT(c.name COLLATE DATABASE_DEFAULT, CASE WHEN ic.is_included_column = 1 THEN '+' WHEN ic.is_descending_key = 1 THEN '-' ELSE '' END), ',')
                WITHIN GROUP (ORDER BY ic.is_included_column, ic.key_ordinal, ic.index_column_id)
           FROM sys.index_columns ic JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
          WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id))
   FROM sys.indexes i JOIN sys.objects o ON o.object_id = i.object_id
  WHERE i.type > 0 AND o.is_ms_shipped = 0 AND o.name <> 'sysdiagrams' AND o.type IN ('U', 'V')
 UNION ALL
 SELECT CONCAT('FK ', fk.name COLLATE DATABASE_DEFAULT, ' ', OBJECT_NAME(fk.parent_object_id) COLLATE DATABASE_DEFAULT, '->', OBJECT_NAME(fk.referenced_object_id) COLLATE DATABASE_DEFAULT,
        ' ', fk.delete_referential_action_desc COLLATE DATABASE_DEFAULT, '/', fk.update_referential_action_desc COLLATE DATABASE_DEFAULT,
        ' cols=', (SELECT STRING_AGG(CONCAT(pc.name COLLATE DATABASE_DEFAULT, '>', rc.name COLLATE DATABASE_DEFAULT), ',') WITHIN GROUP (ORDER BY fkc.constraint_column_id)
                     FROM sys.foreign_key_columns fkc
                     JOIN sys.columns pc ON pc.object_id = fkc.parent_object_id AND pc.column_id = fkc.parent_column_id
                     JOIN sys.columns rc ON rc.object_id = fkc.referenced_object_id AND rc.column_id = fkc.referenced_column_id
                    WHERE fkc.constraint_object_id = fk.object_id))
   FROM sys.foreign_keys fk
 UNION ALL
 SELECT CONCAT('CK ', OBJECT_NAME(parent_object_id) COLLATE DATABASE_DEFAULT, ' ', name COLLATE DATABASE_DEFAULT, ' ', definition COLLATE DATABASE_DEFAULT) FROM sys.check_constraints
 UNION ALL
 SELECT CONCAT('MOD ', o.type COLLATE DATABASE_DEFAULT, ' ', SCHEMA_NAME(o.schema_id) COLLATE DATABASE_DEFAULT, '.', o.name COLLATE DATABASE_DEFAULT, ' ',
        CONVERT(varchar(64), HASHBYTES('SHA2_256', RTRIM(m.definition, CHAR(13) + CHAR(10))), 2), ' ansi=', m.uses_ansi_nulls, ' qi=', m.uses_quoted_identifier)
   FROM sys.objects o JOIN sys.sql_modules m ON m.object_id = o.object_id
  WHERE o.is_ms_shipped = 0 AND o.name NOT IN ('sp_upgraddiagrams','sp_helpdiagrams','sp_helpdiagramdefinition','sp_creatediagram','sp_renamediagram','sp_alterdiagram','sp_dropdiagram','fn_diagramobjects')
 UNION ALL
 SELECT CONCAT('SEQ ', name COLLATE DATABASE_DEFAULT, ' ', CAST(start_value AS varchar(40)), ' ', CAST(increment AS varchar(40))) FROM sys.sequences
 UNION ALL
 SELECT CONCAT('TYPE ', name COLLATE DATABASE_DEFAULT) FROM sys.types WHERE is_user_defined = 1
 UNION ALL SELECT CONCAT('FKSTATE ', name COLLATE DATABASE_DEFAULT, ' disabled=', is_disabled) FROM sys.foreign_keys
 UNION ALL SELECT CONCAT('TRSTATE ', name COLLATE DATABASE_DEFAULT, ' class=', parent_class, ' disabled=', is_disabled) FROM sys.triggers
 UNION ALL SELECT CONCAT('SYN ', name COLLATE DATABASE_DEFAULT, ' ', base_object_name COLLATE DATABASE_DEFAULT) FROM sys.synonyms
 UNION ALL SELECT CONCAT('DDLTR ', t.name COLLATE DATABASE_DEFAULT, ' ', CONVERT(varchar(64), HASHBYTES('SHA2_256', RTRIM(m.definition, CHAR(13) + CHAR(10))), 2)) FROM sys.triggers t JOIN sys.sql_modules m ON m.object_id = t.object_id WHERE t.parent_class = 0
 UNION ALL SELECT CONCAT('TTCOL ', tt.name COLLATE DATABASE_DEFAULT, '.', c.name COLLATE DATABASE_DEFAULT, ' ', TYPE_NAME(c.user_type_id) COLLATE DATABASE_DEFAULT, ' ', c.max_length, ' null=', c.is_nullable) FROM sys.table_types tt JOIN sys.columns c ON c.object_id = tt.type_table_object_id
 UNION ALL SELECT CONCAT('SEQFULL ', name COLLATE DATABASE_DEFAULT, ' ', CAST(minimum_value AS varchar(40)), ' ', CAST(maximum_value AS varchar(40)), ' cyc=', is_cycling, ' cache=', cache_size) FROM sys.sequences
) h ORDER BY x;