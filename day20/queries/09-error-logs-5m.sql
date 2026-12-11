-- Alert: error LOG lines from shop-backend in the last 5 minutes (log-based, complements the span-based error rate).
-- Always returns exactly one row. Threshold in the workflow: more than 10 lines.
SELECT 'shop-backend' AS service,
       count() AS error_lines,
       substring(any(Body), 1, 120) AS example
FROM otel.otel_logs
WHERE Timestamp > now() - INTERVAL 5 MINUTE
  AND ServiceName = 'shop-backend'
  AND SeverityText IN ('ERROR', 'Error', 'error', 'FATAL', 'Fatal', 'fatal');
