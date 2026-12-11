# Day 19, Exercises 2-4: a new dashboard "Service detail" with a single-select `service` variable.
# Paste this block into YOUR COPY of build_dashboards.py (heyjobs-labs\day19\dashboards\tools\),
# just ABOVE the final `for fname, build in [...]` loop, and add
#     ("service-detail.json", build_service_detail),
# to that loop's list. It reuses the helpers of the generator: panel(), row(), qvar(), dashboard(),
# nav_links(), DS, G, ERR_STATUS, ERR_SEV, SERVER_KIND.


def build_service_detail():
    one_service = qvar("service", "Service",
                       "SELECT DISTINCT ServiceName FROM otel.otel_traces WHERE $__timeFilter(Timestamp) ORDER BY 1",
                       multi=False, include_all=False)          # exactly ONE service at a time
    S = "ServiceName = '${service}'"
    panels = [
        row(100, "Exercise 2: three hand-written queries", 0),
        panel(1, "Requests by HTTP route", "timeseries", 0, 1, 8, 7,
              f"""SELECT $__timeInterval(Timestamp) AS time, SpanName AS route, count() AS requests
 FROM otel.otel_traces WHERE $__timeFilter(Timestamp) AND SpanKind IN {SERVER_KIND} AND {S}
 GROUP BY time, route ORDER BY time""", stacking=True),
        panel(2, "Error log volume by pod", "timeseries", 8, 1, 8, 7,
              f"""SELECT $__timeInterval(Timestamp) AS time, ResourceAttributes['service.instance.id'] AS pod, count() AS lines
 FROM otel.otel_logs WHERE $__timeFilter(Timestamp) AND SeverityText IN {ERR_SEV} AND {S}
 GROUP BY time, pod ORDER BY time""",
              description="If the SDK sets no service.instance.id, every line lands in one series: check mapKeys(ResourceAttributes)."),
        panel(3, "Memory growth per pod (MiB)", "timeseries", 16, 1, 8, 7,
              f"""SELECT $__timeInterval(TimeUnix) AS time, ResourceAttributes['k8s.pod.name'] AS series, max(Value) / 1048576 AS value
 FROM {G} WHERE MetricName = 'k8s.pod.memory.working_set' AND $__timeFilter(TimeUnix)
 AND ResourceAttributes['k8s.pod.name'] LIKE '${{service}}-%' GROUP BY time, series ORDER BY time"""),
        row(101, "Exercise 4: app next to infra", 8),
        panel(4, "Error rate by endpoint (%)", "timeseries", 0, 9, 12, 8,
              f"""SELECT $__timeInterval(Timestamp) AS time, SpanName AS endpoint,
 100 * countIf(StatusCode IN {ERR_STATUS}) / count() AS error_pct
 FROM otel.otel_traces WHERE $__timeFilter(Timestamp) AND SpanKind IN {SERVER_KIND} AND {S}
 GROUP BY time, endpoint ORDER BY time""", unit="percent"),
        panel(5, "Pod CPU (cores) of the same service", "timeseries", 12, 9, 12, 8,
              f"""SELECT $__timeInterval(TimeUnix) AS time, ResourceAttributes['k8s.pod.name'] AS series, avg(Value) AS value
 FROM {G} WHERE MetricName = 'k8s.pod.cpu.usage' AND $__timeFilter(TimeUnix)
 AND ResourceAttributes['k8s.pod.name'] LIKE '${{service}}-%' GROUP BY time, series ORDER BY time"""),
    ]
    return dashboard("service-detail", "Service detail", ["course", "app", "homework"], panels,
                     [one_service], nav_links("service-detail"))
