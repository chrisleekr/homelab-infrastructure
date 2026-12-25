# LiteLLM

Self-hosted [LiteLLM](https://docs.litellm.ai/docs/proxy/deploy) proxy: one OpenAI-compatible `/v1` endpoint in front of many upstream providers, plus an admin console at `/ui`.

Disabled by default. Set `litellm_enable = true` (or `TF_VAR_litellm_enable`) to deploy.

## What this module creates

| Resource | Name | Notes |
|---|---|---|
| Namespace | `litellm` | |
| Secret | `litellm-masterkey` | Chart injects it as env `LITELLM_MASTER_KEY` and `PROXY_MASTER_KEY` |
| Secret | `litellm-env` | `LITELLM_SALT_KEY` + provider API keys, mounted with `envFrom` |
| Secret | `litellm-db` | Postgres `username` / `password` |
| StatefulSet + Service | `litellm-postgres` | Upstream `postgres:*-alpine` on a Longhorn PVC |
| Helm release | `litellm` | Chart vendored at `stage2/litellm/vendor/litellm`, monolith mode |
| ListenerSet | slug of `litellm_domain` | Contributes this host's HTTPS listener to the shared Istio Gateway |
| Certificate | `litellm-tls` | DNS-01 through `letsencrypt-gateway` |
| HTTPRoute | slug of `litellm_domain` | Every path, to `litellm:4000`, carrying the header filters |
| AuthorizationPolicy | `<slug>-require-auth` | In the Gateway namespace, gating `var.litellm_ui_paths` |

## Design notes

**Module-owned Postgres.** The chart ships no database. `database.writer.passwordSecret` points it at `litellm-db`, so both the Deployment and the Prisma migrations Job read the credentials via `secretKeyRef` and the password never enters the Helm release secret.

**Vendored chart.** Upstream retired the published `litellm-helm` chart in v1.111.0 and ships its replacement only in the source tree at `litellm/deploy/helm/litellm`. `stage2/litellm/vendor/litellm` is a byte-identical copy of its `Chart.yaml`, `values.yaml`, `values.schema.json` and `templates/` at the tag `litellm_image_tag` names. The `vendor/` segment exempts it from the repository's text gates.

**One route, a path-scoped gate.** The chart's single Ingress serves `/v1` and `/ui` together. The console is reachable with no credentials while the API enforces the virtual/master key, so the console HTML is effectively public and only the API is protected. The chart Ingress is disabled and the module writes one HTTPRoute carrying every path, with the open and gated split expressed per path on the AuthorizationPolicy. Path selection and auth selection are separate mechanisms, so both halves share one listener and one certificate.

`litellm_ui_paths` has to cover every path the console actually uses, because whatever it omits stays unauthenticated. Beyond `/ui` and `/sso` that means `/litellm-asset-prefix` (the console loads its JS and CSS from there, not from `/ui`), `/fallback/login` (the login form itself, served unauthenticated) and `/login` (the credential POST target). These paths track the upstream console, so recheck them when bumping the chart.

Each entry is emitted twice, as the bare path and as `<path>/*`. Istio matches a trailing `*` as a raw string prefix, so `/ui*` alone would also match `/uixyz`; the pair keeps matching element-wise, which is the `pathType: Prefix` semantics these paths carried before. An empty list is rejected by a `validation` block, because Istio reads an absent `paths` field as "any path", which would gate the API instead of the console.

**Residual public surface.** LiteLLM serves a fixed allow-list of unauthenticated routes under `/`. `NO_DOCS: "True"` only removes the `/docs` UI. `/openapi.json` still returns the full schema. So the introspection routes (`/docs`, `/redoc`, `/openapi.json`, `/routes`, `/config/yaml`, `/public`) are gated by `litellm_ui_paths` instead, and `NO_DOCS` is defence in depth. `/config/yaml` returns the proxy config and `/public/*` the model, agent, mcp and skill hubs, so both disclose which providers hold keys here; no OpenAI-SDK client requests either.

Still public by design, and deliberately not gated:

| Route | Why it stays open |
|-------|-------------------|
| `/` | Also the API catch-all prefix; gating it would break every client |
| `/health/liveliness`, `/health/liveness` | Probes and external monitoring. `/health/readiness` is not on the upstream allow-list and already requires auth |
| `/.well-known/*` | The only LiteLLM route beneath it returns UI routing metadata, no credentials. Certificates are issued by DNS-01, so no challenge arrives here |
| `/test` | Upstream public-route allow-list; returns a static response, discloses nothing |

**No `model_list` in git.** `store_model_in_db: true` lets an admin add models live in `/ui`, persisted in Postgres. To promote a model into git, add a `model_list` under `gateway.config.proxy_config` and keep API keys as `os.environ/<KEY>` references.

**Adding a provider** needs no Terraform change: add the key to the `TF_VAR_litellm_provider_secrets` JSON object and reference it from `proxy_config` as `os.environ/<KEY>`.

## Variables

| Variable | Type | Default | Purpose |
|---|---|---|---|
| `litellm_enable` | bool | `false` | Module gate. Everything below is inert while false |
| `litellm_domain` | string | `litellm.chrislee.local` | Single host serving both `/v1` and `/ui` |
| `litellm_ui_paths` | list(string) | `["/ui", "/sso", "/litellm-asset-prefix", "/fallback/login", "/login", "/docs", "/redoc", "/openapi.json", "/routes", "/config/yaml", "/public"]` | Paths gated by oauth2-proxy. Omissions stay unauthenticated |
| `litellm_image_tag` | string | `1.115.0` | `ghcr.io/berriai/litellm` pin. Must match the tag the vendored chart was copied from |
| `litellm_postgres_image_tag` | string | `19.0-alpine` | Must end in `-alpine`: the pod sets `fs_group = 70` |
| `litellm_replicas` | number | `1` | Proxy replicas, minimum 1 |
| `litellm_storage_class_name` | string | `longhorn` | Postgres volume storage class |
| `litellm_storage_size` | string | `10Gi` | Postgres volume size. See the resize caveat below |
| `litellm_master_key` | string, sensitive | `""` | Admin/API superuser key, must start with `sk-` |
| `litellm_salt_key` | string, sensitive | `""` | Encrypts DB-stored credentials, must start with `sk-`. Write once |
| `litellm_db_password` | string, sensitive | `""` | Postgres password, minimum 16 characters, restricted to `A-Z a-z 0-9 _ . ~ -` because it is interpolated into a `postgresql://` URI |
| `litellm_provider_secrets` | map(string), sensitive | `{}` | Provider API keys exported to the pod as env vars |
| `istio_gateway_name` | string | `public` | Shared Gateway this module's ListenerSet attaches to |
| `istio_gateway_namespace` | string | `istio-ingress` | Namespace of that Gateway, where the AuthorizationPolicy is created |

The three string credentials (`litellm_master_key`, `litellm_salt_key`, `litellm_db_password`) default to `""` so the module stays valid while disabled. Their `validation` blocks reject a malformed non-empty value; `precondition` blocks in `secrets.tf` make them mandatory once `litellm_enable = true`. `litellm_provider_secrets` carries neither layer and stays optional: a proxy with no providers configured yet is a valid state.

## Secrets

Supplied through Bitwarden Secrets Manager as `TF_VAR_*`; see [Bitwarden secrets setup](../operations/bitwarden-secrets.md).

| Variable | How to generate |
|---|---|
| `litellm_master_key` | `echo "sk-$(openssl rand -hex 24)"` |
| `litellm_salt_key` | `echo "sk-$(openssl rand -hex 24)"` |
| `litellm_db_password` | `openssl rand -hex 16` |
| `litellm_provider_secrets` | JSON object of provider keys |

> `litellm_salt_key` encrypts every provider credential stored in the database. **Write it once and never rotate it**. Rotating makes all stored credentials permanently unreadable.

## Operations

```bash
kubectl -n litellm get pods,sts,pvc,httproute
kubectl -n litellm logs job/litellm-migrations   # "All migrations have been successfully applied."
                                                 # Job self-deletes 1h after finishing
                                                 # (migrationJob.ttlSecondsAfterFinished)

curl -sS https://$DOMAIN/health/liveliness       # 200, no auth
curl -sS https://$DOMAIN/v1/models -H "Authorization: Bearer $MASTER_KEY"
```

`/v1/models` returns an empty list until models are added through `/ui`.

## Caveats

- **The database holds the only copy of model configuration.** With `model_list` empty in git, models added through `/ui` exist only in Postgres. Setting `litellm_enable = false` deletes the Namespace, and that is what reaps the PVC. Deleting a StatefulSet on its own leaves PVCs behind, since the default volume-claim retention policy is `Retain`. Promote anything important into `proxy_config`.
- **`helm rollback` does not re-run migrations.** The migration Job is a `pre-install,pre-upgrade` hook, and a rollback fires `pre-rollback` instead, so the old image would meet the new schema. Prisma migrations are forward-only: recover by rolling `litellm_image_tag` and the vendored chart forward, never back. Terraform never rolls back on its own, so this only applies to a manual `helm rollback`.
- **Growing `litellm_storage_size` does not resize the volume.** Changing it replaces the StatefulSet, but the existing PVC survives replacement and the controller only creates PVCs that are missing, so the new size is never applied. Expand the volume directly instead, then update the variable to match so the two do not diverge:

  ```bash
  kubectl -n litellm patch pvc data-litellm-postgres-0 \
    -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
  ```

  Longhorn supports online expansion, so no downtime is needed. Shrinking is not possible.
- **Rotating `litellm_db_password` breaks the deployment.** The postgres image only reads `POSTGRES_PASSWORD` when the data directory is empty, so a new value updates the Secret and the clients but not the database role, and every connection starts failing authentication. Change the role first, then the variable:

  ```bash
  kubectl -n litellm exec -it litellm-postgres-0 -- \
    psql -U litellm -d litellm -c "ALTER USER litellm WITH PASSWORD '<new>';"
  ```

- **A new Postgres major version does not start on the old data.** The server exits with `database files are incompatible with server`. Before applying a `litellm_postgres_image_tag` with a new major version, dump the database and restore it into the new version. Replace `<old>` with the current major version and `<tag>` with the new image tag:

  ```bash
  kubectl -n litellm scale deployment litellm --replicas=0   # wait until its pod is gone, so the dump misses no writes
  kubectl -n litellm exec litellm-postgres-0 -- pg_dump -U litellm -d litellm -Fc > ~/litellm.dump

  # Postgres writes to its data directory while it shuts down, so rename the directory only once the pod is gone.
  kubectl -n litellm scale statefulset litellm-postgres --replicas=0
  kubectl -n litellm wait --for=delete pod/litellm-postgres-0 --timeout=180s
  kubectl -n litellm run pgdata-rename --rm -i --restart=Never --image=postgres:<tag> --overrides='{"spec":{"containers":[{"name":"pgdata-rename","image":"postgres:<tag>","command":["mv","/data/pgdata","/data/pgdata-<old>"],"volumeMounts":[{"name":"data","mountPath":"/data"}]}],"volumes":[{"name":"data","persistentVolumeClaim":{"claimName":"data-litellm-postgres-0"}}]}}'

  kubectl -n litellm set image statefulset/litellm-postgres postgres=postgres:<tag>
  kubectl -n litellm scale statefulset litellm-postgres --replicas=1
  kubectl -n litellm rollout status statefulset/litellm-postgres
  kubectl -n litellm exec -i litellm-postgres-0 -- pg_restore -U litellm -d litellm --exit-on-error < ~/litellm.dump
  task stage2:opentofu:apply
  kubectl -n litellm scale deployment litellm --replicas=1   # or your litellm_replicas
  ```

  Stop at the first command that fails. The old data stays in `pgdata-<old>` on the same volume. To go back, stop the StatefulSet the same way, rename `pgdata` away and `pgdata-<old>` back to `pgdata`, then start it on the old image tag. Delete `pgdata-<old>` and the dump once the proxy works.

- **TLS on a `.local` domain never issues.** `letsencrypt-gateway` solves DNS-01 through Cloudflare, which holds no zone for `litellm.chrislee.local`. Certificates only issue once a real public domain is set. This is the repo-wide pattern, not specific to this module.
- **Chart and image versions move together.** On every `litellm_image_tag` bump, re-copy `stage2/litellm/vendor/litellm` from the same upstream tag. The chart version stays `1.0.0` across tags, so a re-copy alone does not roll a new Helm revision. A `TF_VAR_litellm_image_tag` stored in Bitwarden overrides the new default, so remove it or raise it in the same change: the chart calls image commands that an older image may not have, and then the migrations Job fails.
