#!/usr/bin/env python3
"""Generate repetitive staging kustomize bases. Safe to re-run."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "base"

SERVICES = [
    # name, grpc, db, extra env
    ("identity", 50052, True),
    ("profiles", 50055, True),
    ("matching", 50051, True),
    ("calls", 50053, True),
    ("chat", 50056, True),
    ("moderation", 50054, True),
    ("presence", 50057, True),
    ("gateway", None, False),
]


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def deploy(name: str, grpc: int | None, has_db: bool) -> str:
    ports = ['        - name: http\n          containerPort: 8080']
    if grpc:
        ports.append(f'        - name: grpc\n          containerPort: {grpc}')
    env = [
        f'        - name: PARITY_CONFIG\n          value: /config/config.yaml',
        f'        - name: PARITY_SERVICE_NAME\n          value: {name}',
        '        - name: PARITY_SERVICE_PRIVATE_KEY\n          value: /keys/tls.key',
        '        - name: PARITY_SERVICE_REGISTRY\n          value: /keys/registry.yaml',
        '        - name: PARITY_GRPC_ALLOWLIST\n          value: /keys/allowlist.yaml',
        '        - name: PARITY_HTTP_ADDR\n          value: ":8080"',
    ]
    if grpc:
        env.append(f'        - name: PARITY_GRPC_ADDR\n          value: ":{grpc}"')
    if has_db:
        env.append(
            '        - name: PARITY_DATABASE_URL\n          valueFrom:\n            secretKeyRef:\n              name: db-'
            + name
            + '\n              key: url'
        )
    if name in ("matching", "gateway", "presence"):
        env += [
            '        - name: VALKEY_ADDR\n          value: valkey.valkey.svc.cluster.local:6379',
            '        - name: VALKEY_USERNAME\n          value: presence',
            '        - name: VALKEY_PRESENCE_PASSWORD\n          valueFrom:\n            secretKeyRef:\n              name: valkey-acl\n              key: presence_password',
        ]
    if name == "calls":
        env += [
            '        - name: VALKEY_ADDR\n          value: valkey.valkey.svc.cluster.local:6379',
            '        - name: VALKEY_CALLS_USERNAME\n          value: calls',
            '        - name: VALKEY_CALLS_PASSWORD\n          valueFrom:\n            secretKeyRef:\n              name: valkey-acl\n              key: calls_password',
            '        - name: PARITY_TURN_SECRET\n          valueFrom:\n            secretKeyRef:\n              name: turn-auth\n              key: secret',
            '        - name: PARITY_TURN_URLS\n          value: turn:coturn.coturn.svc.cluster.local:3478',
        ]
    if name == "gateway":
        env += [
            '        - name: PARITY_TELEMETRY_JWT_SECRET\n          valueFrom:\n            secretKeyRef:\n              name: telemetry\n              key: jwt_secret',
        ]
    if name == "identity":
        env += [
            '        - name: PARITY_USER_JWT_PRIVATE_KEY\n          value: /keys/jwt.key',
            '        - name: PARITY_CORS_ORIGINS\n          valueFrom:\n            secretKeyRef:\n              name: identity-app\n              key: cors_origins',
            '        - name: PARITY_WEBAUTHN_RP_ID\n          valueFrom:\n            secretKeyRef:\n              name: identity-app\n              key: webauthn_rp_id',
            '        - name: PARITY_WEBAUTHN_ORIGIN\n          valueFrom:\n            secretKeyRef:\n              name: identity-app\n              key: webauthn_origin',
            '        - name: PARITY_APP_ORIGIN\n          valueFrom:\n            secretKeyRef:\n              name: identity-app\n              key: app_origin',
        ]
    if name == "profiles":
        env += [
            '        - name: PARITY_PROFILES_S3_ENDPOINT\n          valueFrom:\n            secretKeyRef:\n              name: profiles-s3\n              key: endpoint',
            '        - name: PARITY_PROFILES_S3_BUCKET\n          valueFrom:\n            secretKeyRef:\n              name: profiles-s3\n              key: bucket',
            '        - name: PARITY_PROFILES_S3_ACCESS_KEY\n          valueFrom:\n            secretKeyRef:\n              name: profiles-s3\n              key: access_key',
            '        - name: PARITY_PROFILES_S3_SECRET_KEY\n          valueFrom:\n            secretKeyRef:\n              name: profiles-s3\n              key: secret_key',
            '        - name: PARITY_PROFILES_S3_USE_SSL\n          value: "1"',
            '        - name: PARITY_PROFILES_S3_REGION\n          value: nyc3',
        ]

    mounts = [
        '        - name: config\n          mountPath: /config/config.yaml\n          subPath: config.yaml',
        '        - name: keys\n          mountPath: /keys\n          readOnly: true',
    ]
    volumes = [
        f'      - name: config\n        configMap:\n          name: {name}-config',
        f'      - name: keys\n        secret:\n          secretName: {name}-keys',
    ]

    return f"""apiVersion: apps/v1
kind: Deployment
metadata:
  name: {name}
  labels:
    app: {name}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: {name}
  template:
    metadata:
      labels:
        app: {name}
    spec:
      securityContext:
        fsGroup: 65532
        runAsNonRoot: true
      containers:
      - name: {name}
        image: parity-{name}
        imagePullPolicy: IfNotPresent
        ports:
{chr(10).join(ports)}
        env:
{chr(10).join(env)}
        volumeMounts:
{chr(10).join(mounts)}
        resources:
          requests:
            cpu: 25m
            memory: 48Mi
          limits:
            memory: 128Mi
        readinessProbe:
          httpGet:
            path: /healthz
            port: http
          periodSeconds: 10
        livenessProbe:
          httpGet:
            path: /healthz
            port: http
          periodSeconds: 20
      volumes:
{chr(10).join(volumes)}
---
apiVersion: v1
kind: Service
metadata:
  name: {name}
spec:
  selector:
    app: {name}
  ports:
  - name: http
    port: 8080
    targetPort: http
""" + (
        f"""  - name: grpc
    port: {grpc}
    targetPort: grpc
"""
        if grpc
        else ""
    )


def config(name: str, grpc: int | None, has_db: bool) -> str:
    peers = """  identity: identity.parity.svc.cluster.local:50052
  matching: matching.parity.svc.cluster.local:50051
  profiles: profiles.parity.svc.cluster.local:50055
  chat: chat.parity.svc.cluster.local:50056
  moderation: moderation.parity.svc.cluster.local:50054
  calls: calls.parity.svc.cluster.local:50053
  presence: presence.parity.svc.cluster.local:50057"""
    listen = '      http: ":8080"'
    if grpc:
        listen = f'      grpc: ":{grpc}"\n      http: ":8080"'
    db = ""
    if has_db:
        db = '    database:\n      url: ""\n'
    valkey = ""
    if name in ("matching", "gateway", "presence"):
        valkey = """    valkey:
      addr: valkey.valkey.svc.cluster.local:6379
      username: presence
      disabled: false
"""
    peer_block = "\n".join("    " + line if line else line for line in peers.splitlines())
    return f"""apiVersion: v1
kind: ConfigMap
metadata:
  name: {name}-config
data:
  config.yaml: |
    service: {name}
    log_level: info
    listen:
{listen}
    auth:
      private_key: /keys/tls.key
      registry: /keys/registry.yaml
      allowlist: /keys/allowlist.yaml
{db}    peers:
{peer_block}
{valkey}"""


def external_keys(name: str) -> str:
    jwt = ""
    if name == "identity":
        jwt = """
    - secretKey: jwt.key
      remoteRef:
        key: secret/parity/staging/identity-jwt
        property: private_key"""
    return f"""apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {name}-keys
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: vault
    kind: ClusterSecretStore
  target:
    name: {name}-keys
    template:
      engineVersion: v2
      data:
        tls.key: "{{{{ .private_key }}}}"
        registry.yaml: "{{{{ .registry_yaml }}}}"
        allowlist.yaml: "{{{{ .allowlist_yaml }}}}"
        {"jwt.key: \"{{ .jwt_key }}\"" if name == "identity" else ""}
  data:
    - secretKey: private_key
      remoteRef:
        key: secret/parity/staging/{name}
        property: private_key
    - secretKey: registry_yaml
      remoteRef:
        key: secret/parity/staging/registry
        property: registry_yaml
    - secretKey: allowlist_yaml
      remoteRef:
        key: secret/parity/staging/allowlist
        property: allowlist_yaml
    {("- secretKey: jwt_key" + chr(10) + "      remoteRef:" + chr(10) + "        key: secret/parity/staging/identity-jwt" + chr(10) + "        property: private_key") if name == "identity" else ""}
"""


def main() -> None:
    apps = BASE / "apps"
    kustomize_resources = []
    for name, grpc, has_db in SERVICES:
        write(apps / name / "deploy.yaml", deploy(name, grpc, has_db))
        write(apps / name / "config.yaml", config(name, grpc, has_db))
        write(apps / name / "externalsecret.yaml", external_keys(name))
        write(
            apps / name / "kustomization.yaml",
            "resources:\n  - deploy.yaml\n  - config.yaml\n  - externalsecret.yaml\n",
        )
        kustomize_resources.append(f"  - {name}")
    write(apps / "kustomization.yaml", "namespace: parity\nresources:\n" + "\n".join(kustomize_resources) + "\n")


if __name__ == "__main__":
    main()
