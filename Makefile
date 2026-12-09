# Makefile for Ostrich deployment and local management

# Load environment variables from .env file if it exists
-include .env

# Deployment Variables
PROJECT_ID ?= ostr-499118
REGION ?= us-central1
SERVICE_NAME ?= ostrich-controlplane

# Database Variables
INSTANCE_NAME ?= my-postgres-instance
DB_USER ?= postgres
DB_PASSWORD ?= postgres
DB_NAME ?= ostrich

# Construct the Cloud SQL connection string and socket name
CLOUDSQL_CONNECTION_NAME = $(PROJECT_ID):$(REGION):$(INSTANCE_NAME)
DATABASE_URL = "postgres://$(DB_USER):$(DB_PASSWORD)@/$(DB_NAME)?host=/cloudsql/$(CLOUDSQL_CONNECTION_NAME)"

# Local dev (agent-sandbox on minikube) Variables
PROFILE ?= ostrich
PUBSUB_EMULATOR_HOST ?= localhost:8085
DEV_CALLBACK_SECRET ?= dev-only-secret
SANDBOX_VERSION ?= v0.5.0
KUBECTL = kubectl --context $(PROFILE)
# gVisor release installed into the minikube node. The minikube gvisor addon still
# configures containerd and the RuntimeClass, but it downloads raw runsc binaries
# that gVisor no longer publishes (releases now ship as gvisor.tar.bz2), leaving
# an error page where the shim should be. See dev-gvisor.
GVISOR_RELEASE ?= 20261207
# Istio (Helm charts from Istio's official repo), pinned. ISTIO_MODE picks how pod
# traffic is redirected into the Envoy sidecar: init (istio-init container, needs
# NET_ADMIN) or cni (istio-cni node agent). Sandboxes run under gVisor, where only
# init works (see system_design/09_agent_sandbox_integration.md).
ISTIO_VERSION ?= 1.32.1
ISTIO_MODE ?= init
ISTIO_HELM = helm --kube-context $(PROFILE)

.PHONY: deploy help dev-cluster dev-gvisor dev-mesh dev-redis dev-backend dev-frontend dev-pubsub dev-pubsub-init dev-kube-proxy dev-dispatcher

help:
	@echo "Available commands:"
	@echo "  make deploy        - Deploys the controlplane to GCP Cloud Run"
	@echo "  make dev-cluster   - Bring up the local minikube 'ostrich' profile + agent-sandbox + warm pool"
	@echo "  make dev-mesh      - Install Istio $(ISTIO_VERSION) and inject an Envoy sidecar into every sandbox (ISTIO_MODE=init|cni)"
	@echo "  make dev-redis     - Port-forward in-cluster Redis to localhost:6380"
	@echo "  make dev-backend   - Run the control plane locally against the ostrich cluster"
	@echo "  make dev-frontend  - Run the Vite frontend"
	@echo "  make dev-pubsub    - Run the local Pub/Sub emulator (then 'make dev-pubsub-init' once)"
	@echo "  make dev-kube-proxy - kubectl proxy so the local dispatcher can reach sandbox pods"
	@echo "  make dev-dispatcher - Run the dispatcher locally (emulator + kube proxy)"

# One-shot local cluster: gVisor-capable minikube + agent-sandbox controller +
# the ostrich worker image, Redis, and the warm pool. Requires GEMINI_API_KEY.
dev-cluster:
	minikube start -p $(PROFILE) --driver=docker --container-runtime=containerd
	minikube addons enable gvisor -p $(PROFILE)
	$(MAKE) dev-gvisor
	$(KUBECTL) apply -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/$(SANDBOX_VERSION)/manifest.yaml
	$(KUBECTL) apply -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/$(SANDBOX_VERSION)/extensions.yaml
	docker build -f sandbox.Dockerfile -t ostrich-sandbox:latest .
	minikube image load ostrich-sandbox:latest -p $(PROFILE)
	$(KUBECTL) create namespace redis-system --dry-run=client -o yaml | $(KUBECTL) apply -f -
	$(KUBECTL) create namespace sandbox-chat --dry-run=client -o yaml | $(KUBECTL) apply -f -
	@# Local Redis password: generated once, then reused, so re-running this target
	@# never changes the password under a running Redis or warm pool.
	@pw=$$($(KUBECTL) get secret redis-auth -n redis-system -o jsonpath='{.data.REDIS_PASSWORD}' 2>/dev/null | base64 -d); \
	if [ -z "$$pw" ]; then pw=$$(openssl rand -hex 24); fi; \
	$(KUBECTL) create secret generic redis-auth -n redis-system --from-literal=REDIS_PASSWORD=$$pw --dry-run=client -o yaml | $(KUBECTL) apply -f -; \
	$(KUBECTL) create secret generic redis-auth -n sandbox-chat \
		--from-literal=REDIS_URL=redis://:$$pw@redis.redis-system.svc.cluster.local:6379 --dry-run=client -o yaml | $(KUBECTL) apply -f -
	$(KUBECTL) apply -f infrastructure/redis-k8s.yaml
	@$(KUBECTL) create secret generic ostrich-llm --from-literal=GEMINI_API_KEY=$(GEMINI_API_KEY) -n sandbox-chat --dry-run=client -o yaml | $(KUBECTL) apply -f -
	$(KUBECTL) apply -f infrastructure/gcp/sandbox-warmpool.yaml
	@echo "Cluster ready. Optionally 'make dev-mesh'. Then 'make dev-redis' (separate shell), 'make dev-backend' and 'make dev-frontend'."

# Install runsc + containerd-shim-runsc-v1 from a pinned, checksum-verified gVisor
# release tarball for the node's architecture. The node has no bzip2, so the
# tarball is unpacked here and copied over as a plain tar.
# Also turns on runsc net-raw: Istio's istio-init container programs iptables
# inside the gVisor sandbox, which needs raw sockets (off by default in gVisor).
# Only the init container has NET_RAW; the sandbox worker runs without it.
dev-gvisor:
	@set -e; arch=$$(minikube ssh -p $(PROFILE) -- uname -m | tr -d '\r'); \
	dir=$$(mktemp -d); url=https://storage.googleapis.com/gvisor/releases/release/$(GVISOR_RELEASE)/$$arch; \
	curl -sSfL -o $$dir/gvisor.tar.bz2 $$url/gvisor.tar.bz2; \
	curl -sSfL -o $$dir/gvisor.tar.bz2.sha512 $$url/gvisor.tar.bz2.sha512; \
	(cd $$dir && shasum -a 512 -c gvisor.tar.bz2.sha512); \
	mkdir $$dir/x && tar xjf $$dir/gvisor.tar.bz2 -C $$dir/x && tar --no-xattrs -cf $$dir/gvisor.tar -C $$dir/x runsc containerd-shim-runsc-v1 gvisor-bin; \
	minikube cp -p $(PROFILE) $$dir/gvisor.tar /tmp/gvisor.tar; \
	minikube ssh -p $(PROFILE) -- "sudo tar xf /tmp/gvisor.tar --no-same-owner -C /usr/bin && sudo chmod 755 /usr/bin/runsc /usr/bin/containerd-shim-runsc-v1 && sudo rm -f /tmp/gvisor.tar && runsc --version | head -1"; \
	minikube ssh -p $(PROFILE) -- 'printf "[runsc_config]\n  net-raw = \"true\"\n" | sudo tee /etc/containerd/runsc.toml >/dev/null; \
		grep -q io.containerd.runsc.v1.options /etc/containerd/config.toml || printf "%s\n" \
		"[plugins.\"io.containerd.grpc.v1.cri\".containerd.runtimes.runsc.options]" \
		"  TypeUrl = \"io.containerd.runsc.v1.options\"" \
		"  ConfigPath = \"/etc/containerd/runsc.toml\"" | sudo tee -a /etc/containerd/config.toml >/dev/null; \
		sudo systemctl restart containerd'; \
	rm -rf $$dir

# Istio control plane + Envoy sidecar for every sandbox pod (sandbox-chat only).
# Traffic behaviour is unchanged: Istio's default allows any outbound host.
dev-mesh:
	helm repo add istio https://blob.istio.io/istio-release/charts --force-update
	$(ISTIO_HELM) upgrade --install istio-base istio/base -n istio-system --create-namespace \
		--version $(ISTIO_VERSION) --set defaultRevision=default --wait
	@if [ "$(ISTIO_MODE)" = "cni" ]; then \
		$(ISTIO_HELM) upgrade --install istio-cni istio/cni -n istio-system --version $(ISTIO_VERSION) --wait; \
	fi
	$(ISTIO_HELM) upgrade --install istiod istio/istiod -n istio-system --version $(ISTIO_VERSION) \
		--set pilot.cni.enabled=$(if $(filter cni,$(ISTIO_MODE)),true,false) --wait
	$(KUBECTL) label namespace sandbox-chat istio-injection=enabled --overwrite
	@# Injection happens at pod creation: recreate the warm sandboxes so they get the sidecar.
	$(KUBECTL) delete pods -n sandbox-chat --all --wait=false

dev-redis:
	$(KUBECTL) port-forward -n redis-system svc/redis 6380:6379

dev-backend:
	cd backend && DATABASE_URL="sqlite://ostrich_local.db" GENERATE_SCHEMAS=true \
		PROJECT_ID=$(PROJECT_ID) REDIS_URL="redis://:$$($(KUBECTL) get secret redis-auth -n redis-system -o jsonpath='{.data.REDIS_PASSWORD}' | base64 -d)@localhost:6380" SANDBOX_KUBE_CONTEXT=$(PROFILE) \
		PUBSUB_EMULATOR_HOST=$(PUBSUB_EMULATOR_HOST) CALLBACK_SIGNING_SECRET=$(DEV_CALLBACK_SECRET) \
		CONTROLPLANE_PUBLIC_URL=http://host.minikube.internal:8001 \
		uv run uvicorn src.controlplane.server:app --port 8001

dev-frontend:
	cd frontend && VITE_API_URL=http://localhost:8001 npm run dev -- --port 5173 --strictPort

deploy:
	@echo "Deploying $(SERVICE_NAME) to Cloud Run in $(PROJECT_ID)..."
	gcloud run deploy $(SERVICE_NAME) \
		--source ./backend \
		--region $(REGION) \
		--project $(PROJECT_ID) \
		--port 8000 \
		--add-cloudsql-instances="$(CLOUDSQL_CONNECTION_NAME)" \
		--set-env-vars="DATABASE_URL=$(DATABASE_URL)"

dev-pubsub:
	gcloud beta emulators pubsub start --project=$(PROJECT_ID) --host-port=$(PUBSUB_EMULATOR_HOST)

dev-pubsub-init:
	cd dispatcher && PUBSUB_EMULATOR_HOST=$(PUBSUB_EMULATOR_HOST) PROJECT_ID=$(PROJECT_ID) uv run python scripts/init_emulator.py

# The API-server pod proxy lets the host-run dispatcher reach a sandbox by name.
dev-kube-proxy:
	kubectl proxy --port=8002 --context $(PROFILE)

dev-dispatcher:
	cd dispatcher && PUBSUB_EMULATOR_HOST=$(PUBSUB_EMULATOR_HOST) PROJECT_ID=$(PROJECT_ID) \
		DATABASE_URL="sqlite://$(CURDIR)/backend/ostrich_local.db" CALLBACK_SIGNING_SECRET=$(DEV_CALLBACK_SECRET) \
		SANDBOX_URL_TEMPLATE="http://localhost:8002/api/v1/namespaces/sandbox-chat/pods/{sandbox_name}:8080/proxy/deliver" \
		uv run python -m src.main
