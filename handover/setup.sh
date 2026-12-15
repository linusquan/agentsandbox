#!/usr/bin/env bash
# 在 devcontainer 里创建 kind 集群并安装 kagent 1.0.1。可重复运行（已存在的步骤会跳过）。
# 版本和命令都来自 kagent-lab.md（Step 1-5），那份又来自 kagent 官方 1.0 安装页。
set -euo pipefail
cd "$(dirname "$0")"

KAGENT_VERSION=v1.0.1
KIND_VERSION=v0.33.0
NODE_IMAGE='kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5'
ARCH=$(dpkg --print-architecture)   # amd64 或 arm64

echo "== 0. docker"
docker info >/dev/null || { echo "docker daemon 没起来：检查 docker-in-docker feature / privileged"; exit 1; }
sudo sysctl -w fs.inotify.max_user_watches=524288 fs.inotify.max_user_instances=512 >/dev/null 2>&1 || true

echo "== 1. kind $KIND_VERSION"
if ! command -v kind >/dev/null; then
  curl -fsSLo /tmp/kind "https://kind.sigs.k8s.io/dl/$KIND_VERSION/kind-linux-$ARCH"
  sudo install /tmp/kind /usr/local/bin/kind
fi

echo "== 2. helm 3（不要 Helm 4，见 kagent#3508）"
if ! helm version --short 2>/dev/null | grep -q '^v3'; then
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
fi

echo "== 3. kagent CLI $KAGENT_VERSION"
if ! command -v kagent >/dev/null; then
  curl -sL https://kagent.dev/install | bash -s -- --version "$KAGENT_VERSION"
  export PATH="$HOME/.local/bin:$PATH"   # 如果脚本装到这里；装到别处就按它的提示改 PATH
fi
kagent version --client

echo "== 4. kind cluster（Kubernetes 1.37 是硬要求）"
if ! kind get clusters | grep -qx kagent; then
  kind create cluster --name kagent --image "$NODE_IMAGE"
fi

echo "== 5. 公司根证书（可选）：把 .devcontainer/corp-ca.crt 放进 kind 节点  [to verify]"
if [ -f .devcontainer/corp-ca.crt ]; then
  for n in $(kind get nodes --name kagent); do
    docker cp .devcontainer/corp-ca.crt "$n":/usr/local/share/ca-certificates/corp-ca.crt
    docker exec "$n" update-ca-certificates
    docker exec "$n" systemctl restart containerd
  done
fi

echo "== 6. kagent install"
cat > sandbox-values.yaml <<'EOF'
config:
  sandboxes:
    guestImage: ghcr.io/kagent-dev/kagent/sandbox-guest@sha256:16e84a2285119ce02cc6ba45ea7f68181eb1527335de85477614fb9a6b5ecf03
    cpu: "1"
    memory: 1Gi
    defaultTtl: 3600s
    maxTtl: 86400s
EOF
cat > kagent-config.yaml <<'EOF'
install:
  kagent:
    valuesFiles: [sandbox-values.yaml]
EOF
if ! helm status kagent -n kagent >/dev/null 2>&1; then
  # 安装器要求默认 provider 的 key 有值；真正的模型之后用 Bedrock ModelConfig，所以这里放占位值
  export OPENAI_API_KEY="${OPENAI_API_KEY:-placeholder-not-a-real-key}"
  kagent --config kagent-config.yaml install
fi

echo "== 7. 检查"
kubectl get pods -n kagent
kubectl get workerpools -n kagent
kubectl get sandboxconfig gvisor-default -o jsonpath='{.spec.versions[*].assets.*.gvisor.url}{"\n"}'
echo "完成。下一步：看 HANDOVER.md 第 4、5 节（Bedrock + apply YAML）。"
