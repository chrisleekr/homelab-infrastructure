# Monitoring Module

Terraform module for deploying the [Prometheus Stack](https://prometheus.io/) (Prometheus, Grafana, AlertManager) and [ElastAlert2](https://elastalert2.readthedocs.io/) to Kubernetes. Prometheus Operator CRDs are owned by the standalone chart in the [Kubernetes module](kubernetes.md); this module disables the stack chart's CRD installation.

## Architecture

```mermaid
flowchart TB
    subgraph terraform [Stage 2 Terraform ordering]
        Preflight["module.preflight<br/>chart compatibility gate"]
        KubernetesModule["module.kubernetes"]
        CRDRelease["helm_release.prometheus_operator_crds"]
        CertManagerModule["module.cert_manager_letsencrypt"]
        LoggingModule["module.logging<br/>optional"]
        IstioModule["module.istio_gateway<br/>Gateway API CRDs"]
        MonitoringModule["module.monitoring"]
        RuleResources["kubectl_manifest.prometheus_rules"]
        StackValues["prometheus-stack-values.tftpl<br/>crds.enabled=false"]
        StackRelease["helm_release.prometheus_operator"]
    end

    subgraph external [External]
        User[User Browser]
        Slack[Slack]
    end

    subgraph k8s [Kubernetes Cluster]
        PrometheusCRDs["Cluster-scoped Prometheus Operator CRDs"]

        subgraph ingress [Gateway Layer]
            Gateway[Istio Gateway<br/>ListenerSet per host]
            OAuth[OAuth2 Proxy<br/>ext_authz provider]
        end

        subgraph ns [Namespace: monitoring]
            subgraph prom [Prometheus Stack]
                Prometheus[Prometheus]
                Grafana[Grafana]
                AlertManager[AlertManager]
            end

            subgraph elastic [ElastAlert2]
                ElastAlert[ElastAlert2]
            end

            subgraph rules [PrometheusRules]
                LonghornRules[Longhorn Rules]
                IstioRules[Istio Rules]
                OmniRouteRules[OmniRoute Rules]
                PostgresRules[PostgreSQL Rules]
                RedisRules[Redis Rules]
            end

            PromPVC[(Prometheus PVC)]
            GrafanaPVC[(Grafana PVC)]
        end

        subgraph targets [Scrape Targets]
            NodeExporter[Node Exporter]
            KubeStateMetrics[kube-state-metrics]
            MinIO[MinIO Metrics]
            ServiceMonitors[ServiceMonitors]
            Blackbox[Blackbox Exporter<br/>LAN, WAN and DNS probes]
        end

        subgraph logging [Logging Module]
            Elasticsearch[(Elasticsearch)]
        end
    end

    Preflight -->|must pass| KubernetesModule
    KubernetesModule -->|creates| CRDRelease
    KubernetesModule -->|dependency| IstioModule
    CertManagerModule -->|dependency| IstioModule
    CertManagerModule -->|dependency| LoggingModule
    CertManagerModule -->|dependency| MonitoringModule
    LoggingModule -->|dependency| MonitoringModule
    IstioModule -->|dependency| MonitoringModule
    MonitoringModule -->|creates| RuleResources
    MonitoringModule -->|renders| StackValues
    MonitoringModule -->|creates| StackRelease
    StackValues -->|configures| StackRelease
    CRDRelease -->|installs and owns| PrometheusCRDs
    PrometheusCRDs -->|schemas available before install| StackRelease
    RuleResources -->|creates| LonghornRules
    RuleResources -->|creates| IstioRules
    RuleResources -->|creates| OmniRouteRules
    RuleResources -->|creates| PostgresRules
    RuleResources -->|creates| RedisRules
    StackRelease -->|deploys| Prometheus
    StackRelease -->|deploys| Grafana
    StackRelease -->|deploys| AlertManager
    StackRelease -->|deploys| NodeExporter
    StackRelease -->|deploys| KubeStateMetrics
    MonitoringModule -->|deploys| Blackbox

    User --> Gateway
    Gateway -->|ext_authz check| OAuth
    Gateway -->|HTTPRoute| Grafana
    Gateway -->|HTTPRoute| Prometheus
    Gateway -->|HTTPRoute| AlertManager

    Prometheus -->|scrape| targets
    Prometheus --> PromPVC
    Prometheus -->|evaluate| rules
    rules -->|fire alerts| AlertManager
    AlertManager -->|notify| Slack

    ElastAlert -->|query| Elasticsearch
    ElastAlert -->|alert| Slack

    Grafana --> GrafanaPVC
    Grafana -->|query| Prometheus
```

## Alert Flow

```mermaid
sequenceDiagram
    participant Prometheus
    participant Rules as PrometheusRules
    participant AM as AlertManager
    participant Slack

    Prometheus->>Prometheus: Scrape metrics
    Prometheus->>Rules: Evaluate rules
    Rules-->>Prometheus: Alert firing
    Prometheus->>AM: Send alert
    AM->>AM: Group/Deduplicate
    AM->>Slack: Send notification
```

## CRD Ownership

`module.kubernetes.helm_release.prometheus_operator_crds` is the only Terraform resource that installs and owns Prometheus Operator CRDs. The preflight gate verifies that its chart and this module's `kube-prometheus-stack` chart package the same Prometheus Operator version before Terraform can begin the cluster dependency chain.

The stack values set `crds.enabled=false`. Do not enable it while the standalone release exists, because that would create two Helm releases claiming responsibility for the same cluster-scoped objects.

## Resources Created

- `kubernetes_namespace_v1.monitoring_namespace` - Dedicated namespace
- `random_password.grafana_admin_password` - Grafana admin password
- `kubernetes_secret_v1.grafana_admin` - Grafana admin credentials, read through `grafana.admin.existingSecret`
- `kubernetes_secret_v1.alertmanager_credentials` - Slack and webhook tokens, mounted into Alertmanager
- `kubernetes_secret_v1.prometheus_minio_tokens` - MinIO scrape tokens, mounted into Prometheus
- `kubectl_manifest.prometheus_rules` - Custom PrometheusRules, one per `*.tftpl` under `prometheus-rules/`, including the Istio gateway alerts
- `helm_release.prometheus_operator` - kube-prometheus-stack
- `helm_release.blackbox_exporter` - Blackbox exporter, with one ServiceMonitor per probe target
- `kubectl_manifest.listener` - one ListenerSet per host, contributing its HTTPS listener to the shared Gateway
- `kubectl_manifest.certificate` - one DNS-01 Certificate per host, reusing the Secret name the Ingress used
- `kubectl_manifest.route` - one HTTPRoute per host, carrying the header filters
- `kubectl_manifest.require_auth` - one CUSTOM AuthorizationPolicy per host, in the Gateway namespace
- `kubernetes_secret_v1.elastalert2_credentials` - ElastAlert2 credentials
- `kubernetes_secret_v1.elastalert2_config` - ElastAlert2 configuration
- `helm_release.elastalert2` - ElastAlert2 chart

## Variables

### Prometheus Stack

| Name | Description | Default |
|------|-------------|---------|
| `prometheus_alertmanager_domain` | AlertManager hostname | `alertmanager.chrislee.local` |
| `prometheus_grafana_domain` | Grafana hostname | `grafana.chrislee.local` |
| `istio_gateway_name` | Shared Istio Gateway this module adds its listeners to | `public` |
| `istio_gateway_namespace` | Namespace of that Gateway, and where the AuthorizationPolicy is created | `istio-ingress` |
| `prometheus_prometheus_domain` | Prometheus hostname | `prometheus.chrislee.local` |
| `prometheus_persistence_storage_class_name` | Storage class | `longhorn` |
| `prometheus_persistence_size` | Prometheus storage size | `10Gi` |
| `prometheus_alertmanager_slack_channel` | Slack channel for alerts | (required) |
| `prometheus_alertmanager_slack_credentials` | Slack bot token (`xoxb-`) with the `chat:write` scope | (required, sensitive) |
| `prometheus_alertmanager_webhook_url` | Webhook URL. When set, `default-receiver` posts there instead of Slack | `""` (direct Slack) |
| `prometheus_alertmanager_webhook_token` | Optional bearer token for the webhook | `""` (sensitive) |
| `prometheus_minio_job_bearer_token` | MinIO metrics token | (required, sensitive) |

### Blackbox Exporter

| Name | Description | Default |
|------|-------------|---------|
| `prometheus_blackbox_gateway_ip` | LAN gateway to ping | (required) |
| `prometheus_blackbox_lan_dns_servers` | LAN DNS resolvers (router, Pi-hole) to query directly | `[]` |
| `prometheus_blackbox_http_targets` | URLs to fetch and expect a 2xx from, keyed by name; each becomes target `https-<name>` | `{}` |

### External Hosts

| Name | Description | Default |
|------|-------------|---------|
| `prometheus_node_exporter_external_targets` | node_exporter endpoints outside the cluster, as `host:port`. See [Monitoring a host outside the cluster](../operations/external-host-node-exporter.md) | `[]` |

### ElastAlert2

| Name | Description | Default |
|------|-------------|---------|
| `elastalert2_elasticsearch_enabled` | Enable ElastAlert2 | `true` |
| `elastalert2_elasticsearch_host` | Elasticsearch host | (from logging module) |
| `elastalert2_elasticsearch_port` | Elasticsearch port | (from logging module) |
| `elastalert2_elasticsearch_username` | Elasticsearch username | (from logging module) |
| `elastalert2_elasticsearch_password` | Elasticsearch password | (from logging module, sensitive) |

## Usage

### Configure Slack Alerts

Alertmanager posts through the Slack Web API (`chat.postMessage`), not an incoming webhook, so the credential is a bot token and the bot has to be a member of the target channel. Give the channel name without a leading `#`, the template adds it.

```bash
TF_VAR_prometheus_alertmanager_slack_channel="alerts"
TF_VAR_prometheus_alertmanager_slack_credentials="xoxb-..."
```

Each alert group keeps one Slack message. The first notification posts it, and every later notification for the same group rewrites it via `chat.update`, so the resolve and the 12h repeat both land as edits rather than new messages. An edit does not ping. Two gaps follow and are accepted deliberately: a second instance of the same alert in the same namespace joins the group and arrives as a silent edit, and an alert that resolves and re-fires while the message reference is still held is edited back to red without pinging. `alertname` is in the group key so that different rules at least never collide this way. Alertmanager holds the reference in its notification log for twice the repeat interval, on an `emptyDir` volume that is lost when the pod is replaced, and either expiry starts a fresh message. Deleting an alert message in Slack stops that group notifying until the reference expires, because the failed edit is not retried and never falls back to posting.

### Send Alerts to a Webhook

Set `prometheus_alertmanager_webhook_url`, and `prometheus_alertmanager_webhook_token` if the endpoint expects a bearer token, to have `default-receiver` post Alertmanager's [webhook payload](https://prometheus.io/docs/alerting/latest/configuration/#webhook_config) there instead of Slack. The payload carries each alert's labels, fingerprint and start time, with `send_resolved: true`. Slack and the webhook are alternatives, not both, so a receiver that posts to Slack itself does not duplicate the message. Clear the URL and apply to return to direct Slack delivery.

```bash
TF_VAR_prometheus_alertmanager_webhook_url="https://example.com/alertmanager"
TF_VAR_prometheus_alertmanager_webhook_token="..."
```

### Access Dashboards

| Service | URL | Authentication |
|---------|-----|----------------|
| Grafana | <https://grafana.chrislee.local> | Gateway ext_authz, plus the Grafana admin password |
| Prometheus | <https://prometheus.chrislee.local> | Gateway ext_authz |
| AlertManager | <https://alertmanager.chrislee.local> | Gateway ext_authz |

### Network Probes

The Blackbox exporter probes every 30 seconds from inside the cluster. Each series carries a `target` label naming the probe, so after an outage the first failing probe in this order locates the fault:

| `target` | Failure means |
|----------|---------------|
| `icmp-gateway` | The node cannot reach the LAN gateway |
| `icmp-cloudflare`, `icmp-google` | The internet connection is down |
| `dns-cloudflare`, `dns-google` | Public DNS is unreachable while ICMP still passes |
| `dns-lan-*` | A LAN resolver (router or Pi-hole) is not answering |
| `dns-coredns` | Cluster DNS is failing |
| `https-google` | The full path, resolved through the pod's own DNS, is failing |
| `https-<name>` from `prometheus_blackbox_http_targets` | That URL is failing end to end, for example an app host through Cloudflare, a tunnel and the ingress gateway |

```promql
probe_success{job="prometheus-blackbox-exporter"} == 0
```

Prometheus has no persistent volume (see `prometheus-stack-values.tftpl`), so probe history only reaches back to its last restart.

### Get Grafana Admin Password

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath="{.data.admin-password}" | base64 -d
```

## Helm Charts

| Component | Repository | Chart |
|-----------|------------|-------|
| Prometheus Stack | prometheus-community | kube-prometheus-stack |
| Blackbox Exporter | prometheus-community | prometheus-blackbox-exporter |
| ElastAlert2 | jertel | elastalert2 |

## PrometheusRules

Custom alerting rules are defined in `prometheus-rules/`:

| File | Purpose |
|------|---------|
| `istio-rules.tftpl` | Istio gateway liveness, 5xx rate per backend, and certificate expiry |
| `longhorn-rules.tftpl` | Longhorn storage alerts |
| `omniroute-rules.tftpl` | OmniRoute AI gateway alerts |
| `postgres-rules.tftpl` | PostgreSQL database alerts |
| `redis-rules.tftpl` | Redis cache alerts |

The chart's default rules stay enabled except `KubeCPUOvercommit` and `KubeMemoryOvercommit`, which `templates/prometheus-stack-values.tftpl` disables because this cluster cannot tolerate losing a node by design.

## Pre-configured Dashboards

Grafana includes dashboards for:

- Kubernetes cluster overview
- Node metrics
- Pod resources
- Persistent volumes
- CoreDNS
- GitLab (if enabled)

## References

- [Prometheus Documentation](https://prometheus.io/docs/)
- [Grafana Documentation](https://grafana.com/docs/)
- [AlertManager Documentation](https://prometheus.io/docs/alerting/latest/alertmanager/)
- [kube-prometheus-stack Chart](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack)
- [ElastAlert2 Documentation](https://elastalert2.readthedocs.io/)
