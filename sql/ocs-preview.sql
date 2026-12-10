-- ocs-preview.sql
-- Clean transcript preview for a single session (text only).
-- :sid is replaced by sed before sqlite3 runs.
-- Output: "▶ user text" / "◆ assistant text" lines, chronological by message seq.
-- v2 schema: user messages are { text }, assistant messages are
-- { content: [{ type: "text", text }] } inline in session_message.data.
-- Used by: ocs fish function (fzf --preview)

SELECT CASE type WHEN 'user' THEN '▶ ' ELSE '◆ ' END || txt
FROM (
  SELECT m.seq, m.type, json_extract(m.data, '$.text') AS txt
  FROM session_message m
  WHERE m.session_id = ':sid' AND m.type = 'user'
    AND json_extract(m.data, '$.text') IS NOT NULL
    AND json_extract(m.data, '$.text') != ''
  UNION ALL
  SELECT m.seq, m.type, json_extract(je.value, '$.text') AS txt
  FROM session_message m, json_each(m.data, '$.content') je
  WHERE m.session_id = ':sid' AND m.type = 'assistant'
    AND json_extract(je.value, '$.type') = 'text'
    AND json_extract(je.value, '$.text') IS NOT NULL
    AND json_extract(je.value, '$.text') != ''
)
ORDER BY seq;
