# Lesson 6: Observability as Code

**Duration:** 60 minutes | **Level:** Advanced

## Table of Contents

- [Why Observability Belongs in the Same Repository](#why-observability-belongs-in-the-same-repository)
- [Log Groups and the Retention Cost Trap](#log-groups-and-the-retention-cost-trap)
- [Metric Filters: Turning Logs into Metrics](#metric-filters-turning-logs-into-metrics)
- [Alarms](#alarms)
- [Anomaly Detection Alarms](#anomaly-detection-alarms)
- [Composite Alarms](#composite-alarms)
- [SNS Topics and Subscriptions](#sns-topics-and-subscriptions)
- [Dashboards](#dashboards)
- [Alarming the Module 4 Stack](#alarming-the-module-4-stack)
- [CloudWatch Logs Insights](#cloudwatch-logs-insights)
- [Alerting Philosophy](#alerting-philosophy)
- [Tracing with X-Ray and OpenTelemetry](#tracing-with-x-ray-and-opentelemetry)
- [What to Monitor per Service](#what-to-monitor-per-service)
- [Hands-On: Alarms for the Module 4 Stack](#hands-on-alarms-for-the-module-4-stack)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why Observability Belongs in the Same Repository

Monitoring created by hand has a predictable life cycle: someone sets up an alarm during an incident, it works, nobody documents it, the resource it watched is replaced six months later, and the alarm sits in `INSUFFICIENT_DATA` forever. Nobody notices, because an alarm that never fires looks exactly like a healthy system.

Defining alarms in Terraform, next to the resources they watch, fixes four things at once:

- **The alarm is created with the resource**, from the same `for_each`, so a new environment is monitored on day one.
- **It is deleted with the resource**, so there are no orphans.
- **Dimensions cannot drift**, because they are references (`aws_lb.app.arn_suffix`), not strings someone typed.
- **Changes are reviewed.** Raising a threshold to stop a noisy page becomes a pull request with a reason attached, not a silent console edit.

The cost of this is that your monitoring is now subject to the same plan/apply discipline as everything else. That is the point.

## Log Groups and the Retention Cost Trap

AWS services create log groups for you. Lambda, ECS, API Gateway, VPC flow logs and RDS all do it on first write — and the group they create has **retention set to "Never expire"**. CloudWatch Logs bills for ingestion once and for storage every month thereafter, forever.

A chatty service can quietly accumulate years of debug logs that nobody has read since the week they were written. This is one of the most common surprise lines on an AWS bill, and it is entirely avoidable.

Create the group yourself, before the service does:

```hcl
resource "aws_cloudwatch_log_group" "app" {
  name              = "/aws/lambda/${var.function_name}"
  retention_in_days = 30
  log_group_class   = "STANDARD"

  tags = {
    ManagedBy = "terraform"
  }
}

resource "aws_lambda_function" "app" {
  function_name = var.function_name
  # ...

  # Ensure the group exists with retention before the first invocation.
  depends_on = [aws_cloudwatch_log_group.app]
}
```

The name must match exactly what the service would have used (`/aws/lambda/<function-name>`, `/aws/rds/instance/<id>/<log-type>`, and so on). If the implicit group already exists, `terraform import` it rather than fighting over the name.

| Setting | Guidance |
|---------|----------|
| `retention_in_days` | Always set it. Only a fixed list of values is accepted (1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653); `0` means never expire |
| `log_group_class` | `STANDARD` for anything you query or alarm on; `INFREQUENT_ACCESS` is cheaper to ingest but supports fewer features |
| `kms_key_id` | Required by most compliance baselines for application logs |
| `skip_destroy` | Keeps the group when the Terraform resource is removed. Useful for audit logs, dangerous for everything else |

A sensible default is 30 days for application logs, 90 for access logs, and a lifecycle-managed S3 export for anything with a legal retention requirement — S3 storage is far cheaper per GB-month than CloudWatch Logs storage. See [S3 lifecycle rules](../../04-aws-deep-dive/03-storage-s3/README.md).

> **Check what you already have.** `aws logs describe-log-groups --query 'logGroups[?!retentionInDays].logGroupName'` lists every group with no retention in the current account and region. Expect it to be long.

## Metric Filters: Turning Logs into Metrics

Alarms work on metrics, not on log text. A **metric filter** scans a log group as it ingests and emits a CloudWatch metric when a line matches a pattern.

```hcl
resource "aws_cloudwatch_log_metric_filter" "app_errors" {
  name           = "${var.service_name}-errors"
  log_group_name = aws_cloudwatch_log_group.app.name

  # Plain-text pattern: any line containing both words.
  pattern = "ERROR"

  metric_transformation {
    name          = "ApplicationErrors"
    namespace     = "Custom/${var.service_name}"
    value         = "1"
    unit          = "Count"
    default_value = "0"
  }
}

resource "aws_cloudwatch_log_metric_filter" "slow_requests" {
  name           = "${var.service_name}-slow-requests"
  log_group_name = aws_cloudwatch_log_group.app.name

  # JSON pattern against structured logs.
  pattern = "{ $.duration_ms > 2000 && $.level = \"warn\" }"

  metric_transformation {
    name      = "SlowRequests"
    namespace = "Custom/${var.service_name}"
    value     = "$.duration_ms"
    unit      = "Milliseconds"
  }
}
```

Three details that decide whether the resulting alarm is usable:

- **`default_value = "0"` is what makes "no errors" a data point.** Without it, the metric has gaps when nothing matches, and your alarm sits in `INSUFFICIENT_DATA` instead of `OK`. Set it for counters; leave it unset for value extractions such as `SlowRequests`, where a zero would corrupt the average.
- **Structured logs are worth the effort.** The `{ $.field = value }` syntax needs JSON log lines. If your application logs plain text, you are stuck with substring matching, which breaks the first time someone rewords a message.
- **Metric filters only apply from the moment they exist.** They do not backfill. Create them before you need them.

For high-cardinality metrics emitted by the application itself, the Embedded Metric Format (EMF) is a better fit than metric filters: the application writes a specially shaped JSON log line and CloudWatch extracts metrics with dimensions at no extra filter cost.

## Alarms

```hcl
resource "aws_cloudwatch_metric_alarm" "app_errors" {
  alarm_name          = "${var.service_name}-error-rate"
  alarm_description   = "More than 5 ERROR lines in 5 minutes. Runbook: https://wiki.example.com/runbooks/app-errors"
  namespace           = "Custom/${var.service_name}"
  metric_name         = "ApplicationErrors"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  tags = {
    Service = var.service_name
    Team    = var.owning_team
  }
}
```

### evaluation_periods and datapoints_to_alarm

- `period` is the width of one data point, in seconds.
- `evaluation_periods` is how many consecutive data points CloudWatch looks at.
- `datapoints_to_alarm` is how many of those must breach. Default: all of them.

`evaluation_periods = 5` with `datapoints_to_alarm = 3` is an **M-of-N** alarm: three breaches out of the last five periods. This is the right shape for metrics that spike harmlessly — it tolerates a single bad minute but fires on a sustained problem. Setting both to the same number means "must breach continuously", which is slower to fire and more likely to self-resolve before anyone looks.

The trade-off is always the same: a longer window means fewer false pages and a later real page. Choose per metric, not per team policy.

### treat_missing_data

This is the setting people get wrong most often, and it is invisible until an incident.

| Value | Missing data points are treated as | Use when |
|-------|-----------------------------------|----------|
| `missing` (AWS default) | Neither breaching nor OK — the alarm keeps its previous state | Rarely what you want. An alarm that goes quiet stays quiet |
| `notBreaching` | OK | The metric only appears when something is wrong (error counts, metric filters) |
| `breaching` | Breaching | The metric should always be present. **No data is itself the incident** — heartbeats, request counts on a service that must never be idle |
| `ignore` | Ignored entirely; the state never changes on missing data | Deliberately intermittent metrics such as a nightly batch job |

The classic failure: an alarm on `RequestCount` with the default `missing`. The service dies, stops emitting any metric at all, and the alarm never fires because there is no data to breach. `breaching` is the correct answer there.

### Other arguments worth knowing

- **`actions_enabled = false`** keeps an alarm evaluating but stops it notifying — the honest way to silence an alarm while you fix it, instead of deleting it.
- **`insufficient_data_actions`** usually should be empty. Routing `INSUFFICIENT_DATA` to a pager is how teams learn to ignore the pager.
- **`extended_statistic = "p99"`** replaces `statistic` for percentiles. Alarm on `p99` latency, not on `Average`, which hides every user-visible stall.
- **`unit`** must match the unit the metric is published in, or the alarm silently matches nothing.

## Anomaly Detection Alarms

A static threshold assumes you know the right number. For metrics with a daily or weekly shape — request volume, queue depth, database connections — "500 is fine at noon and alarming at 3 a.m." cannot be expressed as one number.

CloudWatch anomaly detection trains a band from the metric's own history. In Terraform you express it with `metric_query` and the `ANOMALY_DETECTION_BAND` expression:

```hcl
resource "aws_cloudwatch_metric_alarm" "request_count_anomaly" {
  alarm_name          = "${var.service_name}-request-count-anomaly"
  alarm_description   = "Request volume is outside its usual band for this time of day."
  comparison_operator = "LessThanLowerOrGreaterThanUpperThreshold"
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold_metric_id = "ad1"
  treat_missing_data  = "breaching"

  metric_query {
    id          = "m1"
    return_data = true

    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      stat        = "Sum"
      period      = 300

      dimensions = {
        LoadBalancer = aws_lb.app.arn_suffix
      }
    }
  }

  metric_query {
    id          = "ad1"
    expression  = "ANOMALY_DETECTION_BAND(m1, 3)"
    label       = "RequestCount (expected range)"
    return_data = true
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
}
```

The pieces:

- `threshold_metric_id` points at the band query instead of a numeric `threshold`. The two are mutually exclusive.
- The second argument to `ANOMALY_DETECTION_BAND` is the band width in standard deviations. `2` is the default and is noisy; `3` to `5` is realistic for production.
- `comparison_operator` must be one of the band operators: `LessThanLowerOrGreaterThanUpperThreshold`, `GreaterThanUpperThreshold`, or `LessThanLowerThreshold`. For "did traffic fall off a cliff" use `LessThanLowerThreshold` alone.

| | Static alarm | Anomaly detection |
|---|---|---|
| **You must know** | The right threshold | Nothing — the model learns it |
| **Handles daily or weekly cycles** | No | Yes |
| **Fires on day one** | Yes | No — it needs history (expect a couple of weeks for a weekly cycle) |
| **Explainable in a post-mortem** | Trivially | Harder: "the model thought it was unusual" |
| **Cost** | Alarm charge only | Alarm charge plus a charge for the anomaly detector |
| **Good for** | SLOs, hard limits, error rates, disk space | Traffic volume, queue depth, connection counts |

Use static alarms for anything with a correct answer (5xx rate, free storage, p99 latency against an SLO) and anomaly detection for shapes. Do not use anomaly detection for a metric where a slow drift is the failure mode — the model learns the drift.

`metric_query` is also how you build **math alarms**, which are often better than anomaly detection:

```hcl
# Alarm on the 5xx *rate*, not the count: a busy service and a quiet one
# can then share the same threshold.
metric_query {
  id          = "error_rate"
  expression  = "100 * errors / MAX([requests, 1])"
  label       = "5xx rate (%)"
  return_data = true
}
```

## Composite Alarms

A single user-visible failure usually lights up five alarms at once. A composite alarm combines child alarms with a boolean rule and notifies once.

```hcl
resource "aws_cloudwatch_composite_alarm" "service_unhealthy" {
  alarm_name        = "${var.service_name}-unhealthy"
  alarm_description = "The service is failing users. Runbook: https://wiki.example.com/runbooks/${var.service_name}"

  alarm_rule = join(" OR ", [
    "ALARM(${aws_cloudwatch_metric_alarm.alb_5xx.alarm_name})",
    "ALARM(${aws_cloudwatch_metric_alarm.unhealthy_hosts.alarm_name})",
    "ALARM(${aws_cloudwatch_metric_alarm.p99_latency.alarm_name})",
  ])

  alarm_actions = [aws_sns_topic.pager.arn]
  ok_actions    = [aws_sns_topic.pager.arn]

  actions_suppressor {
    alarm            = aws_cloudwatch_metric_alarm.deployment_in_progress.alarm_name
    wait_period      = 120
    extension_period = 180
  }
}
```

Two patterns make composites worth the extra resource:

- **Page on the composite, notify on the children.** The child alarms keep `alarm_actions` pointing at a low-priority topic (or none at all), and only the composite reaches the pager. One incident, one page, with the children available for diagnosis.
- **Suppression.** `actions_suppressor` mutes the composite while another alarm (a deployment marker, a maintenance window) is in `ALARM`. This is the supported alternative to commenting out alarms during a release.

`alarm_rule` also supports `AND`, `NOT`, `OK(...)` and `INSUFFICIENT_DATA(...)`, which lets you express "the database is slow **and** the application is erroring" — a much better page than either alone.

## SNS Topics and Subscriptions

Alarm actions are ARNs. SNS is the usual target because it fans out to email, chat, PagerDuty, Lambda and SQS from one topic.

```hcl
resource "aws_sns_topic" "alerts" {
  name              = "${var.service_name}-alerts"
  display_name      = "${var.service_name} alerts"
  kms_master_key_id = "alias/aws/sns"
}

# CloudWatch must be allowed to publish.
data "aws_iam_policy_document" "alerts" {
  statement {
    effect    = "Allow"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:cloudwatch:${var.aws_region}:${data.aws_caller_identity.current.account_id}:alarm:*"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

resource "aws_sns_topic_subscription" "oncall_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.oncall_email
}

resource "aws_sns_topic_subscription" "chat" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "https"
  endpoint  = var.chat_webhook_url
}
```

> **Email subscriptions need a human.** AWS sends a confirmation link to the address and the subscription stays unusable until someone clicks it. Terraform creates the resource successfully and the `pending_confirmation` attribute stays `true` — the apply goes green while the alert path is dead. Confirm the subscription, then verify with `aws sns list-subscriptions-by-topic`. The same applies to SMS in some regions.

This is a good reason to prefer a chat webhook or a PagerDuty endpoint for the paths that matter, and to treat email as a convenience. For Slack and Teams specifically, AWS Chatbot (`aws_chatbot_slack_channel_configuration`) subscribes to the topic and renders the alarm properly instead of pasting raw JSON.

A `check` block is a neat way to make the pending state visible on every plan — see [Custom Conditions](../../06-advanced-language-ops/01-custom-conditions/README.md):

```hcl
check "alert_email_confirmed" {
  assert {
    condition     = !aws_sns_topic_subscription.oncall_email.pending_confirmation
    error_message = "The on-call email subscription has not been confirmed. Alerts are not being delivered."
  }
}
```

## Dashboards

A dashboard body is a JSON document. Write it with `jsonencode` so the values are real references rather than copied strings:

```hcl
resource "aws_cloudwatch_dashboard" "service" {
  dashboard_name = "${var.service_name}-overview"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          title   = "ALB requests and 5xx"
          region  = var.aws_region
          view    = "timeSeries"
          stacked = false
          period  = 300
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", aws_lb.app.arn_suffix, { stat = "Sum" }],
            [".", "HTTPCode_ELB_5XX_Count", ".", ".", { stat = "Sum", color = "#d62728" }],
            [".", "HTTPCode_Target_5XX_Count", ".", ".", { stat = "Sum" }],
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "Target response time"
          region = var.aws_region
          view   = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", aws_lb.app.arn_suffix, { stat = "p50" }],
            ["...", { stat = "p99" }],
          ]
          annotations = {
            horizontal = [{ label = "SLO", value = 0.5 }]
          }
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 6
        width  = 24
        height = 6
        properties = {
          title  = "Recent errors"
          region = var.aws_region
          query  = "SOURCE '${aws_cloudwatch_log_group.app.name}' | fields @timestamp, @message | filter @message like /ERROR/ | sort @timestamp desc | limit 50"
          view   = "table"
        }
      },
    ]
  })
}
```

Why `jsonencode` rather than a heredoc or a `templatefile`:

- References such as `aws_lb.app.arn_suffix` are checked by Terraform. A string copied from the console silently breaks when the load balancer is replaced.
- `terraform plan` shows a readable diff of the structure.
- No escaping problems with the quotes inside Logs Insights queries.

The `"."` and `"..."` shorthands in the `metrics` array are CloudWatch's own notation for "same as the entry above" — they keep long widget definitions readable, and they are what the console produces when you copy a widget's source.

Keep dashboards small. A dashboard that needs scrolling is a dashboard nobody reads during an incident. One screen with the four metrics that answer "is it broken and where" beats forty widgets.

## Alarming the Module 4 Stack

Concrete alarms for the ALB + ASG + RDS stack built in [Module 4](../../04-aws-deep-dive/README.md).

### ALB 5xx returned by the load balancer itself

```hcl
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "${var.project_name}-alb-5xx"
  alarm_description   = "The load balancer is returning 5xx without reaching a target."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_ELB_5XX_Count"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.app.arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
}
```

`HTTPCode_ELB_5XX_Count` means the ALB could not get a response (no healthy targets, timeouts). `HTTPCode_Target_5XX_Count` means the application answered with a 5xx. Alarm on both, with different thresholds — the first is almost always infrastructure, the second almost always code.

The dimension is `arn_suffix`, not `arn`. CloudWatch wants `app/my-alb/50dc6c495c0c9188`, which is exactly what `aws_lb.app.arn_suffix` returns. Same for `aws_lb_target_group.app.arn_suffix`.

### Unhealthy targets

```hcl
resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  alarm_name          = "${var.project_name}-unhealthy-targets"
  alarm_description   = "At least one target has failed its health check for two minutes."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"

  dimensions = {
    LoadBalancer = aws_lb.app.arn_suffix
    TargetGroup  = aws_lb_target_group.app.arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
}
```

`treat_missing_data = "breaching"` is deliberate: if the target group stops reporting entirely, something is badly wrong. Pair this with a `HealthyHostCount` alarm using `LessThanThreshold` and a threshold of your minimum capacity — "two are unhealthy" matters much less than "none are healthy".

### ASG CPU

```hcl
resource "aws_cloudwatch_metric_alarm" "asg_cpu" {
  alarm_name          = "${var.project_name}-asg-cpu-high"
  alarm_description   = "Fleet CPU has been above 80% for 15 minutes; scaling may be stuck at max_size."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "missing"

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
}
```

This alarm is **not** a scaling trigger — target tracking already handles scaling. It exists to tell a human that scaling is no longer helping, which usually means the group has hit `max_size`. A `GroupInServiceInstances` alarm comparing against `max_size` says the same thing more directly.

### RDS free storage

```hcl
resource "aws_cloudwatch_metric_alarm" "rds_free_storage" {
  alarm_name          = "${var.project_name}-rds-free-storage"
  alarm_description   = "Less than 10 GiB free on the primary database."
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 10 * 1024 * 1024 * 1024 # bytes
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.main.identifier
  }

  alarm_actions = [aws_sns_topic.pager.arn]
}
```

`FreeStorageSpace` is in **bytes**. Writing the arithmetic out keeps the intent readable and stops the classic "I set the threshold to 10 and it never fired" mistake. A percentage-based alarm is better still if instances have different sizes — use `metric_query` to divide by `allocated_storage`.

### RDS connections

```hcl
resource "aws_cloudwatch_metric_alarm" "rds_connections" {
  alarm_name          = "${var.project_name}-rds-connections"
  alarm_description   = "Database connections are above 80% of max_connections; the pool is close to exhaustion."
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  threshold           = var.max_connections * 0.8
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.main.identifier
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
}
```

Also worth having on RDS: `CPUUtilization`, `ReadLatency`/`WriteLatency`, `FreeableMemory`, and for Multi-AZ, `ReplicaLag`. Connections and storage are the two that take a database down without warning.

## CloudWatch Logs Insights

Insights queries are how you answer "what actually happened" once an alarm has told you that something did. They are worth keeping in the repository, as dashboard widgets or as `aws_cloudwatch_query_definition` resources.

```hcl
resource "aws_cloudwatch_query_definition" "slowest_requests" {
  name = "${var.service_name}/slowest requests"

  log_group_names = [aws_cloudwatch_log_group.app.name]

  query_string = <<-QUERY
    fields @timestamp, request_id, path, duration_ms, status
    | filter duration_ms > 1000
    | sort duration_ms desc
    | limit 50
  QUERY
}
```

Queries worth saving for the Module 4 stack:

```text
# Error rate per minute
fields @timestamp, @message
| filter @message like /ERROR/
| stats count() as errors by bin(1m)
| sort @timestamp desc
```

```text
# p50/p90/p99 latency from structured logs
fields duration_ms
| stats pct(duration_ms, 50) as p50,
        pct(duration_ms, 90) as p90,
        pct(duration_ms, 99) as p99
  by bin(5m)
```

```text
# Which endpoints produce the 5xx responses
fields path, status
| filter status >= 500
| stats count() as failures by path
| sort failures desc
| limit 20
```

```text
# Follow one request across services (shared correlation id)
fields @timestamp, @log, @message
| filter request_id = "0f3c8a12-4e5b-4d2f-9a77-9c1b1d1f20aa"
| sort @timestamp asc
```

Insights is billed per gigabyte **scanned**, so always narrow the time range and the log groups before adding filters, and prefer `filter` on an indexed-looking field early in the pipeline.

## Alerting Philosophy

Tooling is the easy half. The hard half is deciding what deserves to wake someone up.

**Alarm on symptoms, not on causes.** Users do not experience CPU utilisation. They experience errors and slowness. A small set of symptom alarms — error rate, latency, availability, and queue age for asynchronous work — catches every failure mode including the ones you did not predict. Cause alarms (CPU, memory, disk, connection count) catch only the failure modes you thought of, and they fire constantly during harmless events like a deploy or a backup.

That does not mean cause metrics are useless. It means they belong on dashboards and in low-priority notifications, not on the pager. The rule of thumb:

| Signal | Destination |
|--------|-------------|
| Users are getting errors, or the service is slower than its SLO | **Page a human** |
| A resource will be exhausted within hours (disk, connections, IP addresses) | **Page a human** |
| A resource will be exhausted within days | Ticket or chat notification |
| CPU is high, a deploy is in progress, a retry succeeded | Dashboard only |

**Every alarm needs an owner and a runbook.** An alarm that nobody owns is noise, and noise trains people to ignore the channel. Put the runbook URL in `alarm_description` — it is the only field the notification carries — and tag the alarm with the owning team so an alarm inventory can be audited:

```hcl
tags = {
  Team     = var.owning_team
  Severity = "page"
  Runbook  = "https://wiki.example.com/runbooks/${var.service_name}"
}
```

**Route by severity, not by service.** Two SNS topics — `pager` and `alerts` — with alarms choosing between them is far easier to reason about than one topic per service that everyone subscribes to and then filters in their inbox.

**Delete alarms that have never fired, and alarms that always fire.** The first are untested (and probably watching a dimension that no longer exists); the second are being ignored. Review the alarm inventory quarterly; `aws cloudwatch describe-alarms --state-value INSUFFICIENT_DATA` is a good place to start.

**Tune, do not disable.** When a page is wrong, change the threshold or the evaluation window in a pull request with a reason. `actions_enabled = false` is for an outage in progress, not a permanent state.

## Tracing with X-Ray and OpenTelemetry

Metrics tell you that something is slow. Logs tell you what one component did. **Traces** tell you where the time went across components, which is the question you actually have in a distributed system.

| | What it is | Terraform's part |
|---|---|---|
| **AWS X-Ray** | AWS-native distributed tracing | `aws_xray_sampling_rule`, `aws_xray_group`; enabling tracing on resources (`tracing_config` on Lambda, `enable_execute_command`-style flags on other services) |
| **ADOT** (AWS Distro for OpenTelemetry) | Vendor-neutral collector and SDKs that can export to X-Ray, Prometheus, or a third party | The collector is a sidecar, DaemonSet, or Lambda layer — Terraform deploys it and grants its IAM role |
| **Application Signals** | Service map and SLO tracking built on OpenTelemetry data | Mostly agent configuration; check the [provider documentation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs) for the resources available in your provider version |

```hcl
resource "aws_xray_sampling_rule" "default" {
  rule_name      = "${var.service_name}-default"
  priority       = 1000
  version        = 1
  reservoir_size = 1
  fixed_rate     = 0.05
  service_name   = "*"
  service_type   = "*"
  host           = "*"
  http_method    = "*"
  url_path       = "*"
  resource_arn   = "*"
}
```

The instrumentation itself — adding the SDK, propagating trace headers — is application work, not Terraform work. What Terraform owns is the sampling rules, the collector deployment, and the IAM permissions that let it write. Prefer OpenTelemetry SDKs over the X-Ray SDK in new services: the instrumentation is portable even if the backend is not.

## What to Monitor per Service

| Service | Alarm on | Notes |
|---------|----------|-------|
| **ALB / NLB** | `HTTPCode_ELB_5XX_Count`, `HTTPCode_Target_5XX_Count`, `TargetResponseTime` (p99), `UnHealthyHostCount`, `HealthyHostCount` | Dimensions use `arn_suffix`. `HealthyHostCount` with `treat_missing_data = "breaching"` is the availability alarm |
| **EC2 / Auto Scaling** | `StatusCheckFailed`, `CPUUtilization` (as a saturation signal), `GroupInServiceInstances` vs `max_size` | Memory and disk need the CloudWatch agent; they are not EC2 metrics |
| **RDS / Aurora** | `FreeStorageSpace`, `DatabaseConnections`, `CPUUtilization`, `FreeableMemory`, `ReadLatency`/`WriteLatency`, `ReplicaLag`, `DiskQueueDepth` | Storage and connections are the two that cause outages without warning |
| **Lambda** | `Errors`, `Throttles`, `Duration` (p99 against the timeout), `ConcurrentExecutions` vs the account limit, dead-letter failures | Alarm on the error **rate** (`Errors / Invocations`) with `metric_query`, not the raw count |
| **SQS** | `ApproximateAgeOfOldestMessage`, `ApproximateNumberOfMessagesVisible`, `NumberOfMessagesSent` on the DLQ | Age is the symptom metric; depth alone is misleading |
| **ECS / Fargate** | `RunningTaskCount` vs desired, `CPUUtilization`, `MemoryUtilization`, service deployment failures via EventBridge | Memory pressure shows up as task restarts, not as a metric spike |
| **DynamoDB** | `ThrottledRequests`, `SystemErrors`, `ConsumedReadCapacityUnits` vs provisioned, `ReplicationLatency` for global tables | On-demand tables still throttle during sharp spikes |
| **CloudFront** | `5xxErrorRate`, `OriginLatency`, `CacheHitRate` | Metrics are in us-east-1 regardless of where anything else lives |
| **S3** | `4xxErrors`, `5xxErrors`, bucket size and object count (daily) | Request metrics must be enabled explicitly and are billed |
| **API Gateway** | `5XXError`, `4XXError`, `Latency` (p99), `IntegrationLatency`, `Count` | The gap between `Latency` and `IntegrationLatency` is API Gateway's own overhead |
| **NAT Gateway** | `BytesOutToDestination`, `ErrorPortAllocation`, `PacketsDropCount` | Bytes is a **cost** alarm as much as a health one — see the next lesson |
| **ACM** | `DaysToExpiry` | Only needed for certificates not renewed automatically (imported ones, or DNS validation that has broken) |

## Hands-On: Alarms for the Module 4 Stack

The Module 7 exercises add observability to the stack you have already built. Work from the existing [m04-alb-asg](../../labs/m04-alb-asg/README.md) and [m04-rds](../../labs/m04-rds/README.md) labs: create the log group with explicit retention first, add the ALB 5xx and unhealthy-target alarms, wire them to an SNS topic, confirm the email subscription by hand, and put the three metrics on a single dashboard built with `jsonencode`.

A cheap way to practise without running the stack is `terraform plan` with `mock_provider "aws" {}` in a test file: the alarm dimensions, `treat_missing_data` settings and dashboard JSON are all assertable offline. See the [m05-terraform-test](../../labs/m05-terraform-test/README.md) lab for the pattern.

## Best Practices

- **Create every log group in Terraform with `retention_in_days` set**, before the service creates it implicitly and keeps it forever.
- **Set `default_value = "0"` on counter metric filters**, so "nothing is wrong" produces a data point.
- **Choose `treat_missing_data` deliberately for every alarm.** `breaching` for metrics that must always exist, `notBreaching` for error counters.
- **Use M-of-N (`datapoints_to_alarm` < `evaluation_periods`)** for metrics that spike harmlessly.
- **Alarm on percentiles, not averages**, for anything latency-shaped.
- **Reference resource attributes for dimensions** (`arn_suffix`, `.name`, `.identifier`) instead of typing strings.
- **Put the runbook URL in `alarm_description`** and the owning team in tags.
- **Page on composites, notify on children**, so one incident produces one page.
- **Verify SNS email subscriptions**; the apply succeeding does not mean the alert path works.
- **Build dashboards with `jsonencode`**, keep them to one screen, and put the log query right next to the metrics.
- **Alarm on symptoms users feel**; keep cause metrics on dashboards.
- **Review the alarm inventory quarterly** and delete what never fires or always fires.

## Summary

- Observability defined alongside infrastructure is created, updated and deleted with it, and its thresholds are reviewed like code
- AWS-created log groups never expire; create them in Terraform with `retention_in_days` and export long-term data to S3
- `aws_cloudwatch_log_metric_filter` turns log lines into metrics; `default_value = "0"` is what keeps the resulting alarm out of `INSUFFICIENT_DATA`
- `treat_missing_data` decides whether a silent service pages anyone — `breaching` for metrics that must always be present
- `evaluation_periods` with `datapoints_to_alarm` gives M-of-N evaluation, trading alert latency against false positives
- Anomaly detection uses `metric_query` with `ANOMALY_DETECTION_BAND` and `threshold_metric_id`; it fits cyclical metrics but needs history and is harder to explain than a static threshold
- Composite alarms collapse a storm of child alarms into one page, and `actions_suppressor` mutes them during deployments
- SNS email subscriptions require a manual confirmation click; `pending_confirmation` stays `true` until someone does it
- Dashboards built with `jsonencode` keep metric dimensions as real references and diff readably
- The Module 4 stack needs alarms on ALB 5xx and target health, ASG CPU as a saturation signal, and RDS free storage and connections
- Alarm on symptoms users feel, route by severity, give every alarm an owner and a runbook, and delete alarms that never or always fire

## Next Steps

You can now see what the platform is doing. [Lesson 7: Private Networking and Cost Control](../07-private-networking/README.md) turns the same attention to what it costs — starting with the NAT Gateway bill that the monitoring in this lesson will have made visible.
