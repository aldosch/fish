-- ocs-list.sql
-- Lists all non-archived opencode sessions globally as TSV (v2 storage).
-- Fields: id \t epoch_seconds \t date_str \t path \t title \t content_blob
-- date_str is YYYY-MM-DD from SQLite strftime (avoids spawning `date -r` per row in awk).
-- Uses session_v2.directory (actual cwd) not project data (git root, often '/')
-- Used by: ocs fish function (piped to fzf for fuzzy search)
--
-- v2 schema: sessions in session_v2, transcripts inline in session_message
-- (user messages as { text }, assistant messages as { content: [...] }). The
-- blob gathers user + assistant text via json_each; there is no per-row text
-- index like v1's part table had, so this scans session_message per query.
-- list mode + explicit tab separator: sqlite 3.54's tabs mode quotes any
-- field containing spaces, which leaks quotes into the TSV.

.headers off
.mode list
.separator "\t"
.nullvalue ''

SELECT s.id || char(9) ||
       CAST(s.time_updated/1000 AS TEXT) || char(9) ||
       strftime('%Y-%m-%d', s.time_updated/1000, 'unixepoch') || char(9) ||
       s.directory || char(9) ||
       s.title || char(9) ||
       COALESCE((
         SELECT REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(
           group_concat(txt, ' '),
           char(10), ' '), char(13), ' '), char(9), ' '), '"', ' '), '“', ' '), '”', ' ')
         FROM (
           SELECT json_extract(m.data, '$.text') AS txt
           FROM session_message m
           WHERE m.session_id = s.id AND m.type = 'user'
             AND json_extract(m.data, '$.text') IS NOT NULL
             AND json_extract(m.data, '$.text') != ''
           UNION ALL
           SELECT json_extract(je.value, '$.text') AS txt
           FROM session_message m, json_each(m.data, '$.content') je
           WHERE m.session_id = s.id AND m.type = 'assistant'
             AND json_extract(je.value, '$.type') = 'text'
             AND json_extract(je.value, '$.text') IS NOT NULL
             AND json_extract(je.value, '$.text') != ''
         )
       ), '')
FROM session_v2 s
WHERE s.time_archived IS NULL
ORDER BY s.time_updated DESC;
