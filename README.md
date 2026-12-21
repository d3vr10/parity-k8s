# parity-k8s

Cluster orchestration. No application source, no cloud accounts.

```
cluster/                         ClusterSecretStore, ClusterIssuer
base/apps|state|secrets|ingress  workloads + Traefik IngressRoutes
base/infra/traefik               Helm values (chart 43.3.1) + helmCharts
base/infra/cloudflared           Helm values (cloudflare-tunnel-remote) + helmCharts
overlays/environments/staging    env apply unit
```

**Helm install:** Traefik and cloudflared are defined here (`helmCharts` + `values.yaml`) and applied by `parity-infra` `helm_release` so CRDs exist before IngressRoutes. Do not also `kustomize --enable-helm` the same charts in the same cluster.

**Public HTTPS:** IngressRoutes bind only `websecure`. Traefik redirects `web` → HTTPS. Cloudflare Tunnel + Always Use HTTPS is the public edge. Origin TLS is Traefik's default cert (`tls: {}`); the tunnel uses `no_tls_verify`.

**Glue from Terraform:** hostname is patched by `scripts/render-staging.sh` (`APP_HOST`). Tunnel token is a Helm value from cloud remote state, not git.

```bash
kustomize build overlays/environments/staging
```
