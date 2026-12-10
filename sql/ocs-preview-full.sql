-- ocs-preview-full.sql
-- Full transcript preview for a single session (text + reasoning + tool calls).
-- :sid is replaced by sed before sqlite3 runs.
-- Output: "▶ user text" / "◆ assistant text" / "◆ (thinking) ..." / "◆ [tool: read]"
-- v2 schema: user messages are { text }, assistant messages are
-- { content: [{ type: "text"|"reasoning"|"tool", ... }] } inline in
-- session_message.data (tool items carry `name`).
-- Used by: ocs fish function (copy full transcript action)

SELECT line FROM (
  SELECT m.seq, '▶ ' || json_extract(m.data, '$.text') AS line
  FROM session_message m
  WHERE m.session_id = ':sid' AND m.type = 'user'
    AND json_extract(m.data, '$.text') IS NOT NULL
    AND json_extract(m.data, '$.text') != ''
  UNION ALL
  SELECT m.seq,
    CASE json_extract(je.value, '$.type')
      WHEN 'text' THEN '◆ ' || json_extract(je.value, '$.text')
      WHEN 'reasoning' THEN '◆ (thinking) ' || COALESCE(json_extract(je.value, '$.text'), '')
      WHEN 'tool' THEN '◆ [tool: ' || COALESCE(json_extract(je.value, '$.name'), '?') || ']'
    END AS line
  FROM session_message m, json_each(m.data, '$.content') je
  WHERE m.session_id = ':sid' AND m.type = 'assistant'
    AND json_extract(je.value, '$.type') IN ('text', 'reasoning', 'tool')
)
WHERE line IS NOT NULL
ORDER BY seq;
