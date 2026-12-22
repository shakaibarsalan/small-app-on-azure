-- Row count and content hash for every table, as one JSON object.
SELECT coalesce(json_object_agg(name, json_build_object('rows', n, 'md5', h) ORDER BY name), '{}')
FROM (
    SELECT t.table_name AS name,
           (xpath('//n/text()', x))[1]::text::bigint AS n,
           (xpath('//h/text()', x))[1]::text AS h
    FROM information_schema.tables t
    CROSS JOIN LATERAL query_to_xml(format(
        'SELECT count(*) AS n, md5(coalesce(string_agg(r::text, E''\n'' ORDER BY r::text), '''')) AS h FROM %I.%I r',
        t.table_schema, t.table_name), false, true, '') AS x
    WHERE t.table_schema = 'public' AND t.table_type = 'BASE TABLE'
) tables;
