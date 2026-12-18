-- Day 18, Step 9: the course's 02-pod-memory-over-time.sql with the pod name prefix as a PARAMETER,
-- so you choose the pod without editing the file:
--   ch --param pod shop-frontend < heyjobs-labs\day18\queries\02-pod-memory-over-time-param.sql
--   ch --param pod clickhouse    < heyjobs-labs\day18\queries\02-pod-memory-over-time-param.sql
-- {pod:String} is filled in by clickhouse-client (--param_pod=...); concat adds the % for LIKE.
SELECT toStartOfMinute(TimeUnix) AS minute,
       round(max(Value) / 1048576, 1) AS memory_mib
FROM otel.otel_metrics_gauge
WHERE MetricName = 'k8s.pod.memory.working_set'
  AND ResourceAttributes['k8s.pod.name'] LIKE concat({pod:String}, '%')
  AND TimeUnix > now() - INTERVAL 30 MINUTE
GROUP BY minute
ORDER BY minute;
