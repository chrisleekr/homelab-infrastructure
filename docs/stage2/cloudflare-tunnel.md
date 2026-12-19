# Cloudflare Tunnel Module

Terraform module for deploying a remotely-managed [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/) connector (`cloudflared`) to Kubernetes. Exposes in-cluster services through Cloudflare's edge without inbound ports, bypassing ISP CGNAT.

## Architecture

This module runs **only the connector**. The tunnel definition, its public hostnames, DNS records, and Cloudflare Access policies are managed in the **Cloudflare dashboard**, not Terraform. The remotely-managed connector model keeps that config server-side and delivers it to the connector via the tunnel token, so Terraform needs only the token and never holds the routing config.

```mermaid
flowchart LR
  Internet["Internet"]:::aux -->|"HTTPS 443"| Edge["Cloudflare Edge"]:::aux
  Edge -->|"outbound tunnel<br/>TCP 7844"| Conn["cloudflared<br/>connector pods"]
  Conn -->|"per-hostname route<br/>HTTPS, Origin Server Name set"| Gateway["public-istio.istio-ingress.svc:443"]
  Gateway -->|"SNI selects the listener"| Apps["cluster services"]

  classDef aux stroke:#78909c,stroke-dasharray:2 2
```

Each public hostname points at the Istio gateway Service. Every HTTPS listener shares port 443 and the gateway picks between them by SNI, so a tunnel route must set Origin Server Name to the hostname or no filter chain matches and TLS fails before routing.

## Requirements

- The cluster must reach Cloudflare outbound on **TCP 7844** (tunnel) and **443**.
- The [Istio Gateway](istio-gateway.md) module must be deployed first, since its Service is the tunnel origin.
- A tunnel token from the Cloudflare dashboard (see below).

## Configuration

| Variable | Description | Default |
|----------|-------------|---------|
| `cloudflare_tunnel_token` | Tunnel token (sensitive). Cloudflare issues it per tunnel. | *(required when enabled)* |
| `cloudflare_tunnel_chart_version` | `cloudflare-tunnel-remote` Helm chart version (pinned). | `0.1.2` |
| `cloudflare_tunnel_image_tag` | `cloudflared` image tag. Empty uses the chart default, which is `latest`. | `"2026.12.2"` |
| `cloudflare_tunnel_replica_count` | Number of replicas. HA only; do not autoscale (downscaling drops live connections). | `2` |

Enable the module with `cloudflare_tunnel_enable = true` (top-level variable, default `false`).

### Getting the tunnel token

Dashboard > Zero Trust > Networks > Tunnels > Create a tunnel > `cloudflared` > name it > Save. On the install screen, copy the value after `--token` (the long `eyJ...` string). Set it via `TF_VAR_cloudflare_tunnel_token`.

The token is marked `sensitive` and passed via Helm `set_sensitive`, so it stays out of plan/apply output. It is still written to the Stage 2 state. The state is encrypted at rest, but anyone who can decrypt it can read the token.

## Chart

| Property | Value |
|----------|-------|
| Repository | <https://cloudflare.github.io/helm-charts> |
| Chart | cloudflare-tunnel-remote |
| Version | 0.1.2 |

## References

- [Cloudflare Tunnel docs](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/)
- [cloudflare/helm-charts](https://github.com/cloudflare/helm-charts) (chart: `cloudflare-tunnel-remote`)
- [cloudflared releases](https://github.com/cloudflare/cloudflared/releases)
