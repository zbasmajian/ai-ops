-- (1) count of rows per source
SELECT source, count(*) AS rows
FROM greetings
GROUP BY source
ORDER BY source;

-- (2) the newest row per source
SELECT DISTINCT ON (source) source, id, name, created_at
FROM greetings
ORDER BY source, created_at DESC;

-- (3) rows created in the last 10 minutes
SELECT id, source, name, created_at
FROM greetings
WHERE created_at > now() - interval '10 minutes'
ORDER BY created_at;
