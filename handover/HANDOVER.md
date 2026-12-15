# kagent lab → 公司电脑（devcontainer + AWS Bedrock）Handover

写于 2026-12-15。目标：在只允许 devcontainer 的公司电脑上复现 Li 在 Mac 上的 kagent 实验，模型换成 AWS Bedrock 上的 Claude（用 inference profile）。

标记说明：**[verified]** = 来自官方文档（链接在文末）或 Li 的 lab 实测；**[to verify]** = 我没法确认，要在公司电脑上试。

## 1. 目标和现状

Mac 上已经跑通的（kagent 1.0.1，Agent Substrate 1.0.0，kind，Kubernetes 1.37.0，默认 gVisor sandbox，不需要 KVM）：

- Sandbox：SandboxTemplate、egress 默认拒绝、EgressPolicy 放行 npm、suspend/resume。
- Agent：`sonnet-agent`（claude harness = Claude Code 2.1.285，模型 Anthropic claude-sonnet-5-5）。
- A2A：controller 用 `kubectl port-forward -n kagent svc/kagent-controller 8083:8083` 暴露，`POST /agents/{ns}/{name}`。
- Artifact 出口：agent 在 sandbox 里 `wget --post-file` 到 receiver，EgressPolicy `host-artifacts` 给请求换上 actor JWT，`artifact-receiver.py` 存到 `test/<agent>/<session-id>/`。
- `session-loop-test.sh`：连续开新 session，让 agent 画 banana html，检查文件有没有落盘。

公司电脑要改的只有三件事：**环境**（devcontainer 里跑 kind）、**模型**（Bedrock 替代 Anthropic API key）、**网络**（代理、镜像、receiver 地址）。

## 2. 开始前的检查清单（先问 IT / 自己试）

| # | 检查 | 怎么试 |
| --- | --- | --- |
| 1 | devcontainer 允许 privileged + docker-in-docker | 起容器后 `docker run --rm hello-world` |
| 2 | 能拉 ghcr.io 镜像（kagent、substrate、harness 都在这里） | `docker pull ghcr.io/kagent-dev/kagent/sandbox-guest@sha256:16e84a2285119ce02cc6ba45ea7f68181eb1527335de85477614fb9a6b5ecf03`（不拉也行，`docker manifest inspect` 同样能测通） |
| 3 | 能拉 docker.io（sandbox-template 用 python:3.13-slim；kind 节点镜像在 docker.io/kindest） | `docker pull kindest/node:v1.37.0` |
| 4 | 节点能访问 gVisor 资产：`gs://gvisor/...`（公网 GCS） | 见第 7 节 gotcha 1 |
| 5 | 代理 + 公司根证书：docker daemon、kind 节点、egress gateway 都要信任 | 见第 7 节 gotcha 2 |
| 6 | Bedrock：账号里开了 Claude 模型访问，知道 **region** 和 **inference profile ID 或 ARN** | `aws bedrock list-inference-profiles --region <r>` |
| 7 | **公司允许生成 Bedrock API key**（第 4 节推荐路径的前提） | 控制台 Bedrock → API keys，或直接跑 `bedrock-token.sh` |
| 8 | 机器资源：lab 在 7.7GB / 12 CPU 上够用，没有官方最低配置 | devcontainer.json 里写了 4 CPU / 8GB 作为要求 |
| 9 | x86_64 还是 arm64 | 文档里 SandboxConfig 两种架构都有 gVisor 资产；Mac 上的 arm64 PAC bug（substrate#1769）在 x86 上不相关 |

## 3. devcontainer + setup.sh

文件（都在这个 handover 目录里）：

- `.devcontainer/devcontainer.json`：Docker-in-Docker feature、kubectl、aws-cli、python，转发 8083 / 8788，把宿主机 `~/.aws` 挂进来。
- `setup.sh`：装 kind v0.33.0 和 Helm 3，装 kagent CLI v1.0.1，建 kind 集群（`kindest/node:v1.37.0`，digest 固定），`kagent install`。可重复跑。

用法：把 `.devcontainer/`、`setup.sh`、`bedrock-token.sh`、`model-config-bedrock.yaml` 拷到公司电脑上的 agentsandbox 目录（和原来的 yaml 同级），用 VS Code 打开，选 "Reopen in Container"。`postCreateCommand` 会自动跑 `setup.sh`。

setup.sh 里的命令来自 kagent 官方安装页（kind v0.32.0+、Kubernetes 1.37+、Helm 3、`kagent install`）和 lab 的 Step 1–5。几点说明：

- **Helm 必须是 3**。Helm 4 下 `kagent install` 有已知 bug（kagent#3508），所以 devcontainer 里 helm 设成 none，setup.sh 单独装 Helm 3。
- 安装器要求默认 provider（OpenAI）的 key 有值，所以用占位值装。装好后 `default-model-config` 是个没用的 OpenAI 配置，不用管，我们用 Bedrock 的。 [to verify：占位 key 能否通过；lab 在 Mac 上是这样装的]
- **docker-in-docker vs docker-outside-of-docker**：推荐 DinD（环境全在容器里，换机器不留痕迹）。DooD 的话 kind 节点跑在宿主机 docker 上，第 5 节 receiver 的地址要改（见 gotcha 3）。
- 公司根证书：把证书放成 `.devcontainer/corp-ca.crt`，setup.sh 会拷进 kind 节点并重启 containerd。 [to verify：节点里 `update-ca-certificates` 和 `systemctl` 能用]

## 4. Bedrock 模型配置

### 4.1 官方文档怎么说 [verified]

- kagent ModelConfig **有原生 `Bedrock` provider**，文档说优先用它。字段：`provider: Bedrock`、`model`（Bedrock model ID）、`apiKeySecret`、`bedrock.region`（必填）。其余 `bedrock.*`（promptCaching、guardrail 等）存在，但 **claude harness 只接受 `region`**，多设一项 Agent 会 `Compatible=False`。
- 凭证**必须是 Bedrock API key（bearer token）**，Secret 里的 key 名固定为 `AWS_BEARER_TOKEN_BEDROCK`。
- **IAM access key / secret key 不行**：egress gateway 只能往请求里注入一个固定 header，而 IAM 要在本地对每个请求签名，所以会报 `cannot use gateway header injection`。
- **IAM role（IRSA 之类）也不行**：agent 是 Substrate Actor，没有可挂 role 的 ServiceAccount。
- 密钥不进 sandbox：agent 里只有占位值，egress gateway 出网时把真 token 注入 header。
- Bedrock API key 有两种（AWS 文档）：**short-term 最长 12 小时**，权限继承自生成它的 IAM 身份，AWS 推荐生产用；long-term 要建 IAM user，AWS 说只适合试验。short-term key 只能在生成它的 region 用。

### 4.2 推荐路径：原生 Bedrock provider + Bedrock short-term API key

理由：kagent 官方支持，不需要额外组件，凭证不进 sandbox，Claude Code（claude harness）和 kagent harness 都能用。代价是 12 小时过期要刷新（一条命令）。

1. 登录 AWS（凭证来自宿主机挂进来的 `~/.aws`，**不要把 key 粘贴进聊天或写进文件**）：

```bash
aws sso login --profile <your-profile>
export AWS_PROFILE=<your-profile> AWS_REGION=<region>
bash bedrock-token.sh          # 生成 short-term key，写入 Secret bedrock-credentials，不打印 token
```

2. 编辑 `model-config-bedrock.yaml`，填 `model`（inference profile ID）和 `bedrock.region`，然后：

```bash
kubectl apply -f model-config-bedrock.yaml
```

```yaml
# model-config-bedrock.yaml
apiVersion: api.kagent.dev/v1alpha3
kind: ModelConfig
metadata:
  name: bedrock-claude
  namespace: kagent
spec:
  provider: Bedrock
  model: us.anthropic.claude-sonnet-4-20250514-v1:0   # 换成你们的 inference profile ID（这是官方文档示例值）
  apiKeySecret: bedrock-credentials
  apiKeySecretKey: AWS_BEARER_TOKEN_BEDROCK
  bedrock:
    region: us-east-1
```

3. 把 `agent-template-sonnet.yaml` 里的 `modelConfig.name` 从 `anthropic-sonnet-5-5` 改成 `bedrock-claude`（只改这一行）。改完要**开新 session**，旧 session 不会用新 revision。

4. **Token 过期**：每 12 小时（或 SSO 过期）重新跑 `bash bedrock-token.sh`。Secret 更新后不用重建 Agent，但 egress gateway 缓存凭证，等一小会儿再测。长期跑的话可以用 `while true; do bash bedrock-token.sh; sleep 39600; done`，但 SSO session 本身也会过期，过期后要重新 `aws sso login`。

**Inference profile 要注意** [to verify]：

- 官方文档示例里的 `us.anthropic...` 就是 **system-defined cross-region inference profile ID**，可以确定能填进 `model`。
- 如果公司给的是 **application inference profile ARN**（`arn:aws:bedrock:<region>:<account>:application-inference-profile/<id>`）：Claude Code 本身支持 `ANTHROPIC_MODEL` 设成这种 ARN（Claude Code 官方文档），LiteLLM 也支持（`model_id` 参数）。但 kagent 文档里 `model` 只写 "Bedrock model ID"，**ARN 能不能直接填、claude harness 怎么把它传给 Claude Code，我没有查到，要实测**。
- Claude Code 后台任务默认还会用 Haiku。官方文档说用 `ANTHROPIC_DEFAULT_HAIKU_MODEL` 指定。kagent 的 claude harness 允不允许给它传 env（文档提到 reserved environment variable 会让 `Compatible` 失败），**没有查到**。如果公司只开通了一个 profile，后台调用可能失败，实测时看 agent 日志。
- IAM 权限（Claude Code 官方文档给的）：`bedrock:InvokeModel`、`bedrock:InvokeModelWithResponseStream`、`bedrock:ListInferenceProfiles`、`bedrock:GetInferenceProfile`，Resource 覆盖 inference-profile、application-inference-profile、foundation-model。

### 4.3 Bedrock 的 egress

kagent 文档说：每个设了 `apiKeySecret` 的 ModelConfig 会自动成为该 model host 的一条 egress 规则（带凭证注入），模型调用不需要你写 EgressPolicy。所以 Bedrock 的 `bedrock-runtime.<region>.amazonaws.com` 应该自动放行。lab 里 sonnet-agent 调 Anthropic 也没写任何 EgressPolicy，同样的机制。 [Bedrock 这条没实测 -> to verify]

如果日志里看到 Bedrock 被拒，再补一个：

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: EgressPolicy
metadata:
  name: bedrock
  namespace: kagent
spec:
  destinations:
    - origin: https://bedrock-runtime.us-east-1.amazonaws.com   # 换成你的 region
```

然后在 `agent-sonnet.yaml` 的 `egressPolicyRefs` 里加 `- name: bedrock`。

### 4.4 备选路径：LiteLLM 网关（公司禁用 Bedrock API key 时）

什么时候用：公司安全策略不让生成 Bedrock API key，只能用 IAM / SSO 凭证。**LiteLLM 用 AWS 凭证调 Bedrock**（官方支持 SSO profile、access key + session token，也支持 application inference profile ARN 的 `model_id`），再对 kagent 暴露 Anthropic `/v1/messages` 或 OpenAI 接口。kagent 官方文档里有 LiteLLM 作为 OpenAI-compatible 网关的例子（`baseUrl: http://litellm.kagent.svc.cluster.local:4000/v1`），lab 里 claude harness 的 ModelConfig 也确实接受 `baseUrl`。

做法（整套都是 [to verify]，我没在 kagent 上跑过）：

1. 用当前 AWS 登录导出临时凭证到 Secret（`aws configure export-credentials` 是 AWS CLI v2 的官方命令；临时凭证会过期，过期后重新跑并 `kubectl rollout restart deploy/litellm -n kagent`）：

```bash
aws configure export-credentials --profile "$AWS_PROFILE" --format env-no-export > /tmp/aws.env
kubectl create secret generic litellm-aws -n kagent --from-env-file=/tmp/aws.env --dry-run=client -o yaml | kubectl apply -f -
rm -f /tmp/aws.env
kubectl create secret generic litellm-key -n kagent --from-literal LITELLM_MASTER_KEY="sk-$(head -c 24 /dev/urandom | base64 | tr -dc A-Za-z0-9)" --dry-run=client -o yaml | kubectl apply -f -
```

2. 部署 LiteLLM（镜像 tag 请核对 LiteLLM 官方文档后再固定）：

```yaml
apiVersion: v1
kind: ConfigMap
metadata: { name: litellm-config, namespace: kagent }
data:
  config.yaml: |
    model_list:
      - model_name: claude-bedrock
        litellm_params:
          model: bedrock/us.anthropic.claude-sonnet-4-20250514-v1:0   # 你们的 profile
          # model_id: arn:aws:bedrock:<region>:<account>:application-inference-profile/<id>  # 如果是 application profile
          aws_region_name: us-east-1
---
apiVersion: apps/v1
kind: Deployment
metadata: { name: litellm, namespace: kagent }
spec:
  replicas: 1
  selector: { matchLabels: { app: litellm } }
  template:
    metadata: { labels: { app: litellm } }
    spec:
      containers:
        - name: litellm
          image: ghcr.io/berriai/litellm:main-stable
          args: ["--config", "/etc/litellm/config.yaml", "--port", "4000"]
          envFrom:
            - secretRef: { name: litellm-aws }
            - secretRef: { name: litellm-key }
          volumeMounts: [{ name: cfg, mountPath: /etc/litellm }]
      volumes: [{ name: cfg, configMap: { name: litellm-config } }]
---
apiVersion: v1
kind: Service
metadata: { name: litellm, namespace: kagent }
spec:
  selector: { app: litellm }
  ports: [{ port: 4000, targetPort: 4000 }]
```

3. ModelConfig 指向它（claude harness 用 Anthropic provider + `baseUrl`；key 用 LiteLLM master key）：

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: ModelConfig
metadata:
  name: bedrock-claude
  namespace: kagent
spec:
  provider: Anthropic
  model: claude-bedrock
  apiKeySecret: litellm-key
  apiKeySecretKey: LITELLM_MASTER_KEY
  anthropic:
    baseUrl: http://litellm.kagent.svc.cluster.local:4000   # 是否要带 /v1、集群内 http 目的地是否被 egress 放行 -> to verify
```

如果公司已经有内部 LLM 网关（OpenAI 或 Anthropic 兼容），直接用它的 URL 做 `baseUrl`，比自己部署 LiteLLM 简单。网关如果能认 Substrate 签发的 Actor 令牌，还可以用 ModelConfig 的 `actorJwt`（kagent 文档有说明），这样 kagent 里不需要存任何密钥。

## 5. YAML 应用顺序，以及每个文件在公司环境要改什么

先确定 receiver 地址（DinD 下 `host.docker.internal` 不适用，原因见 gotcha 3）：

```bash
RECEIVER_IP=$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Gateway}} {{end}}' | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1)
echo $RECEIVER_IP        # 通常是 172.18.0.1
```

| 顺序 | 文件 | 公司环境要改什么 |
| --- | --- | --- |
| 0 | `setup.sh`（集群 + kagent） | 公司有镜像仓库的话，改 `kagent-config.yaml` 的 `install.bundledPostgresImage`（官方文档说明过）；其他 ghcr.io 镜像要镜像化，见 gotcha 1 |
| 1 | Secret `bedrock-credentials` | `bash bedrock-token.sh`（4.2） |
| 2 | `model-config-bedrock.yaml`（新） | 填 inference profile ID 和 region |
| 3 | `egress.yaml`（node-dependencies） | 只有 `registry.npmjs.org` 和 `nodejs.org`。公司用内部 npm 镜像的话换成镜像的 origin；不需要 npm 就不 apply |
| 4 | `egress-artifacts.yaml`（host-artifacts） | `origin: http://host.docker.internal:8788` → `http://$RECEIVER_IP:8788` |
| 5 | `agent-template-sonnet.yaml` | ① `modelConfig.name` → `bedrock-claude`；② prompt 里的 wget URL `host.docker.internal:8788` → `$RECEIVER_IP:8788`（这两处和第 4 行必须一致） |
| 6 | `agent-sonnet.yaml` | 不用改（harnessRef `claude-default` 是 `kagent install` 自带的，egressPolicyRefs 引用 `host-artifacts`） |

```bash
sed -i "s#host.docker.internal:8788#$RECEIVER_IP:8788#g" egress-artifacts.yaml agent-template-sonnet.yaml
sed -i 's#anthropic-sonnet-5-5#bedrock-claude#' agent-template-sonnet.yaml
kubectl apply -f model-config-bedrock.yaml -f egress.yaml -f egress-artifacts.yaml
kubectl apply -f agent-template-sonnet.yaml -f agent-sonnet.yaml
kagent agent get sonnet-agent -n kagent          # READY=True（第一次要等 golden snapshot，约一分钟）
kubectl describe agent sonnet-agent -n kagent    # 不 Ready 时看 conditions: ResolvedRefs / Compatible / Ready
```

以下文件**不需要**带过去：`sandbox-template.yaml`（独立 Sandbox 实验，用 docker.io 的 python 镜像）、`harness.yaml` / `agent.yaml` / `agent-template.yaml` / `model-config.yaml`（OpenAI + kagent harness 的第一个 agent）、`model-config-anthropic.yaml`（被 Bedrock 取代）、`*.bak`、`.secret`（**不要拷，也不要提交**）。

## 6. 验证

终端 A（devcontainer 里）：

```bash
python3 artifact-receiver.py        # 监听 0.0.0.0:8788，文件存到 test/<agent>/<session-id>/
```

终端 B：

```bash
kubectl port-forward -n kagent svc/kagent-controller 8083:8083 &
kagent agent get sonnet-agent -n kagent
./session-loop-test.sh 2            # 开 2 个新 session，每个让 agent 画 banana html
```

通过的标准：

1. 每轮打印出 session id，agent 回复里有 receiver 的 `saved test/sonnet-agent/<session-id>/....html (N bytes)` 那一行。
2. `ls test/sonnet-agent/<session-id>/` 里有 html 文件，不同 session 在不同目录（session id 来自 JWT，agent 伪造不了）。
3. 用浏览器打开 html 能看到 banana（VS Code 会转发 8788 / 文件可直接预览）。

排查顺序：Agent 不 Ready → `kubectl describe agent` 的 conditions；模型调用 401/403 → token 过期或 region 不一致（先重跑 `bedrock-token.sh`）；model not found / AccessDenied → inference profile ID 或 IAM；receiver 没收到 → 检查 egress origin 和 prompt 里的 URL 是否一致，以及 `kubectl logs` egress gateway（lab Step 15 的方法）。

## 7. 已知的坑

1. **gVisor 资产从公网 GCS 下载。** 官方文档：节点从 SandboxConfig 里的 `gs://gvisor/releases/release/<版本>/<arch>/gvisor.tar.zstd` 取运行时，和你配的 snapshot 存储无关；受限网络要么放行这个 URL，要么让 SandboxConfig 指向你自己托管的副本。`kubectl get sandboxconfig gvisor-default -o yaml` 能看到 URL 和 sha256。镜像副本用什么 URL scheme（`gs://`、`s3://` 还是 `https://`）文档没写。 [to verify]
2. **代理和公司 CA。** 三处都可能卡：①dockerd（拉镜像；DinD 里的 dockerd 要吃到 HTTP_PROXY）；②kind 节点的 containerd（拉 ghcr.io）；③egress gateway 对外访问（它终止 TLS 再重新发起连接，如果公司网络做 TLS 检查，gateway 要信任公司 CA，**怎么给它配 CA 文档里没找到**）。最后一条如果卡住，Bedrock 调用和 npm 都会失败。 [to verify]
3. **receiver 地址。** Mac 的 Docker Desktop 里，kind 节点能解析 `host.docker.internal` 指向 Mac。DinD 里没有这个名字：kind 节点是内层 docker 的 `kind` 网络里的容器，而 receiver 跑在 devcontainer 里，**devcontainer 就是内层 docker 的宿主**，所以节点要访问的是 `kind` 网络的网关 IP（第 5 节命令，一般 `172.18.0.1`）。receiver 监听 `0.0.0.0`，所以这个 IP 能到。DooD 下不同：`kind` 网络网关是**真正的宿主机**，不是 devcontainer，要先 `docker network connect kind $(hostname)`，然后用 devcontainer 在 `kind` 网络里的 IP。 [两种都 to verify；另外 EgressPolicy 的 origin 能不能写 IP 文档没明说。如果不行，备选：用 CoreDNS hosts 把 `host.docker.internal` 指到该 IP，这样 YAML 不用改]
4. **改了 template / ModelConfig 要开新 session。** 配置变更产生新 revision，旧 session 不变。
5. **claude sandbox 里没有 curl 和 python**，只有 BusyBox `wget` 和 `nc`，所以 prompt 里用 `wget --post-file`，receiver 同时接受 POST 和 PUT。
6. **kagent 默认 auth 是 `insecure`**：任何调用方都能用 `X-User-Id` 冒充别人。devcontainer 本地用没问题；要给别人用，必须在前面加 trusted-proxy + OIDC（chart 带 oauth2-proxy）。`artifact-receiver.py` 只解码 JWT 不验签，**仅限 lab**。
7. **sandbox 有固定过期时间**（默认 1h，活动和 resume 不延长）。
8. **kind 在 DinD 里**：需要足够的 inotify 限制（setup.sh 会尽力设置，设不了就会出现 "too many open files"，kind 官方 known-issues 有说明），以及 cgroup v2 / privileged。 [to verify]
9. **Kubernetes 版本。** 必须 1.37+（`PodCertificateRequest` / `ClusterTrustBundle`）。kind 节点镜像 digest 已在 setup.sh 里固定。
10. **kagent 1.0 没有 Teams / Slack 通道**，和这次迁移无关，只是别指望。

## 8. 未确认清单（to verify on the company machine）

1. 公司是否允许生成 **Bedrock API key**（short-term）。不允许就走 4.4。
2. kagent `ModelConfig.model` 能否直接填 **application inference profile ARN**；cross-region profile ID 可以。
3. claude harness 如何把 `model` 传给 Claude Code；Haiku 后台模型怎么指定、能否传 env。
4. `bedrock-token.sh` 里 `--from-file=...=/dev/stdin` 的写法 kubectl 是否接受；`aws-bedrock-token-generator` 的 `provide_token()` 用哪个 region（我假设用 `AWS_REGION`，token 的 region 必须和 ModelConfig 的 `bedrock.region` 一致）。
5. Bedrock host 是否**自动**放行（不写 EgressPolicy）。
6. gVisor 资产镜像可用的 URL scheme。
7. 公司 TLS 检查下 egress gateway 如何信任 CA。
8. EgressPolicy origin 能否写 IP；receiver 在 DinD 里能否通过 kind 网关 IP 访问。
9. DinD 里 kind 1.37 能否正常起（privileged、cgroup、inotify）。
10. devcontainer feature 的版本号和选项名（`kubectl-helm-minikube` 的 `helm: none` 等）；kagent install 脚本把 CLI 装到哪里。
11. `kagent install` 用占位 OpenAI key 能否通过；`--provider Bedrock` 需要哪个环境变量（文档没写）。
12. 4.4 整条 LiteLLM 路径（镜像 tag、`baseUrl` 是否带 `/v1`、集群内 http 目的地的 egress）。

## 9. 参考资料（官方）

- kagent Bedrock：https://kagent.dev/docs/kagent/latest/setup/model-providers/amazon-bedrock
- kagent harness 与 provider 支持矩阵：https://kagent.dev/docs/kagent/latest/agents/agent-harness#model-provider-support
- kagent About model providers（凭证注入、被拒绝的凭证）：https://kagent.dev/docs/kagent/latest/setup/model-providers/about-model-providers
- kagent 安装：https://kagent.dev/docs/kagent/latest/setup/installation
- kagent 调优 Substrate（gVisor 资产、受限 egress）：https://kagent.dev/docs/kagent/latest/operations/tune-agent-substrate
- Claude Code on Bedrock：https://code.claude.com/docs/en/amazon-bedrock
- AWS Bedrock API keys：https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys.html
- AWS inference profiles：https://docs.aws.amazon.com/bedrock/latest/userguide/inference-profiles.html
- AWS CLI export-credentials：https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html
- LiteLLM Bedrock（含 application inference profile）：https://docs.litellm.ai/docs/providers/bedrock
- LiteLLM /v1/messages：https://docs.litellm.ai/docs/anthropic_unified
- devcontainers docker-in-docker feature：https://github.com/devcontainers/features/tree/main/src/docker-in-docker
- kind known issues：https://kind.sigs.k8s.io/docs/user/known-issues/
