# Agent Sandbox Integration

Ostrich provisions per-user sandboxes through the **kubernetes-sigs
[agent-sandbox](https://github.com/kubernetes-sigs/agent-sandbox)** controller
instead of hand-building Pods. This gives us controller-managed lifecycle, stable
identity, persistent storage, gVisor isolation, warm pools (fast cold-start), and
hibernate — while keeping our existing Redis-streaming agent worker unchanged.

## Why a hybrid (CRDs for lifecycle, Redis for the data plane)
agent-sandbox's Python SDK is built around an **exec** model (`commands.run()`),
which is buffered (no token streaming) and capped at ~60s. That conflicts with our
live token/tool-call streaming. So we adopt agent-sandbox for **provisioning and
lifecycle** via its CRDs, and keep **Redis pub/sub** as the streaming data plane.
We create the CRs with the standard `kubernetes` client (no SDK dependency); the
SDK's connection configs are exec/port-forward oriented and unused here.

## Components
- **`SandboxWarmPool` + `SandboxTemplate`** (`infrastructure/gcp/sandbox-warmpool.yaml`):
  a pool of pre-initialized sandboxes running the `ostrich-sandbox` worker under
  `runtimeClassName: gvisor`, with a PVC mounted at `/workspace`.
- **Control plane** (`services/orchestrator.py`): `claim_sandbox(user)` creates a
  `SandboxClaim` (idempotent, named `claim-<user_id>`) and returns the assigned
  sandbox's name; `release_sandbox(user)` deletes the claim (tears the pod down).
- **Worker** (`sandbox/src/main.py`): keys its Redis channel off its own hostname
  (`channel:sandbox:<hostname>`). Warm pods are generic until claimed, so identity
  comes from the stable sandbox/pod name, not an injected `USER_ID`.

## Request flow
```
WS connect ─► control plane: claim_sandbox(user)
                 └─ SandboxClaim ─► controller binds a warm Sandbox
                      └─ status.sandbox.name = "ostrich-warmpool-xxxxx"
            ─► bridge WS ⇄ Redis channel:sandbox:<that name>
user msg ─► Pub/Sub ─► dispatcher ─► worker /deliver (see 12_durable_delivery.md)
            worker streams token/tool_call frames on the channel; final reply via callback
WS disconnect ─► release_sandbox(user) ─► claim deleted ─► pod torn down
                 (warm pool auto-replenishes)
```

## Local development (minikube `ostrich` profile)
gVisor requires the **containerd** runtime, so local dev uses a dedicated profile:

```bash
make dev-cluster   # minikube (containerd) + gVisor + agent-sandbox + Redis (with generated auth) + warm pool
make dev-mesh      # optional: Istio + an Envoy sidecar in every sandbox pod (ISTIO_MODE=init|cni)
make dev-redis     # separate shell: control plane -> in-cluster Redis on localhost:6380
make dev-backend; make dev-frontend
```
`make dev-gvisor` (run by `dev-cluster`) installs runsc from a pinned, checksum-verified gVisor release tarball (`GVISOR_RELEASE`).
The minikube `gvisor` addon still configures containerd and the RuntimeClass, but its own download fetches raw binaries that gVisor no longer publishes.
`dev-gvisor` also enables runsc `net-raw` (`/etc/containerd/runsc.toml`), which Istio's `istio-init` needs to program iptables inside the gVisor sandbox.

Istio sidecars under gVisor (verified with Istio 1.32.1 and gVisor `release-20261207`):
- Redirection uses the `istio-init` container (`ISTIO_MODE=init`, the default). istio-cni does not work: its node agent cannot reach the gVisor pod's network namespace, so `istio-validation` fails.
- `istio-init` must use legacy iptables (`FORCE_IPTABLES_BINARY=legacy` in the SandboxTemplate's `proxy.istio.io/config`); its default nftables backend fails with `Failed to initialize nft: Protocol not supported`.
- The sandbox worker runs as UID 10001 (never 1337, the sidecar's UID, whose traffic Istio does not redirect) with all capabilities dropped, so only `istio-init` can use raw sockets.
- Changing the SandboxTemplate does not update existing warm sandboxes: delete the `sandboxes.agents.x-k8s.io` objects (not just pods) so the pool rebuilds them.

The control plane runs **locally** against the cluster via kubeconfig
(`SANDBOX_KUBE_CONTEXT=ostrich`) and reaches the in-cluster Redis through the
port-forward; the worker reaches the same Redis via cluster DNS.

## Production notes (not yet done)
- **RBAC**: an in-cluster control plane needs a Role/RoleBinding to create/delete
  `sandboxclaims` in `sandbox-chat`.
- **Egress lockdown**: the `SandboxTemplate` currently sets
  `networkPolicyManagement: Unmanaged`; the zero-trust egress allowlist is a
  separate hardening task.
- **State on hibernate**: conversation history is in-memory in the worker; surviving
  hibernate/restart would require persisting LangGraph state to the PVC/DB.
