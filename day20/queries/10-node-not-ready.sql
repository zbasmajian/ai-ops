-- Alert: a node is NOT Ready, or has stopped reporting. From the k8s_cluster receiver's node condition
-- (node_conditions_to_report: [Ready, ...] in Day 18's cluster-values.yaml): k8s.node.condition_ready = 1 means Ready.
-- Verify the name first: Day 18 query 01 (it may be in otel_metrics_sum in your version).
-- Always returns one row. "Not ready" = latest value != 1 in the last 3 minutes; "silent" = no point at all in 3 minutes
-- for a node that reported in the last hour.
SELECT countIf(latest != 1 OR last_seen < now() - INTERVAL 3 MINUTE) AS nodes_not_ready,
       arrayStringConcat(groupArrayIf(concat(node, ' ready=', toString(latest), ' last_seen=', toString(last_seen)),
                                      latest != 1 OR last_seen < now() - INTERVAL 3 MINUTE), ', ') AS detail,
       count() AS nodes_known
FROM (
  SELECT ResourceAttributes['k8s.node.name'] AS node,
         argMax(Value, TimeUnix) AS latest,
         max(TimeUnix) AS last_seen
  FROM otel.otel_metrics_gauge
  WHERE MetricName = 'k8s.node.condition_ready'
    AND TimeUnix > now() - INTERVAL 1 HOUR
    AND ResourceAttributes['k8s.cluster.name'] = 'ai-ops-training'
  GROUP BY node
);
