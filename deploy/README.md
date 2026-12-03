# Deploying ai-jev-guard

How to package and run the plugin, from a local container to Kubernetes and
Konnect. All commands run from the **repository root**.

| Path | What |
|---|---|
| `deploy/Dockerfile` | `kong:3.9` image with the plugin installed via `luarocks make` and `KONG_PLUGINS=bundled,ai-jev-guard,ai-jev-guard-response` |
| `deploy/Dockerfile.dockerignore` | Build context allow-list (keeps `.typesafe-api-key` out of the context) |
| `deploy/pack-rock.sh` | Builds the binary rock `kong-plugin-ai-jev-guard-0.1.0-1.all.rock` |
| `deploy/Dockerfile.rock` | Alternative image that installs from that `.rock` |
| `deploy/test/kong.yml`, `deploy/test/smoke.sh` | DB-less smoke test with a mocked Jev API and a mocked upstream |
| `deploy/kubernetes/` | Kong Ingress Controller manifests and Helm values |
| `deploy/konnect/README.md` | Konnect hybrid mode: schema upload and data plane install |

> **Security:** never publish Kong's Admin API (8001) on a public interface.
> The examples bind every port to `127.0.0.1`.

## 1. Container image

```bash
docker build -f deploy/Dockerfile -t kong-ai-jev-guard:0.1.0 .
```

The build runs `luarocks make` on the local tree, so the git `source.url` in
the rockspec is never fetched. The image runs as the `kong` user, and the
plugin is installed under `/usr/local/share/lua/5.1/kong/plugins/ai-jev-guard/`.
To use another base image, such as Kong Enterprise for Konnect data planes, pass
`--build-arg KONG_IMAGE=kong/kong-gateway:3.9`.

Run it DB-less with your own declarative config:

```bash
docker run -d --name kong \
  -e KONG_DATABASE=off -e KONG_DECLARATIVE_CONFIG=/kong/kong.yml \
  -e KONG_PROXY_LISTEN=0.0.0.0:8000 -e KONG_ADMIN_LISTEN=0.0.0.0:8001 \
  -e TYPESAFE_API_KEY \
  -v "$PWD/dev/kong.yml:/kong/kong.yml:ro" \
  -p 127.0.0.1:8000:8000 -p 127.0.0.1:8001:8001 \
  kong-ai-jev-guard:0.1.0
curl -s localhost:8001/plugins/enabled | jq '.enabled_plugins | index("ai-jev-guard")'
```

### Smoke test (no TypeSafe account needed)

```bash
deploy/test/smoke.sh kong-ai-jev-guard:0.1.0 8000 8001
```

`deploy/test/kong.yml` serves a fake `/v1/systemone` and an echo upstream on
the same Kong with `request-termination`. The plugin's `endpoint` points back at
the proxy, as in the integration specs. `api_key` is a vault reference,
`{vault://env/typesafe-api-key}`, resolved from a dummy `TYPESAFE_API_KEY`.
The script checks four things:

1. `GET /plugins/enabled` lists `ai-jev-guard`.
2. A benign chat request (`Host: benign.test`) reaches the upstream with 200.
3. The upstream received the `X-Jev-jailbreak: 0.05` tag header.
4. A request whose mock answer is `noul 0.99` (`Host: jailbreak.test`) gets
   `400 {"message":"Request blocked by policy"}`.

The container is removed on exit.

## 2. LuaRocks package

```bash
deploy/pack-rock.sh dist/          # -> dist/kong-plugin-ai-jev-guard-0.1.0-1.all.rock
```

The script runs inside `kong:3.9` because `luarocks pack` needs `zip`, which
the image does not ship. The script installs it in a throwaway container. The
rock is pure Lua (`.all.rock`). Install it on any Kong 3.x node with:

```bash
luarocks install kong-plugin-ai-jev-guard-0.1.0-1.all.rock
# then KONG_PLUGINS=bundled,ai-jev-guard and restart Kong
```

or build an image from it:

```bash
docker build -f deploy/Dockerfile.rock -t kong-ai-jev-guard:0.1.0 dist/
```

The project isn't published to luarocks.org yet, so `luarocks install
kong-plugin-ai-jev-guard` (in the main README) won't work until it is uploaded
(`luarocks upload`). A source rock (`luarocks pack <rockspec>`) clones
`source.url` at the `0.1.0` branch/tag, so that ref must exist on GitHub.

## 3. Kubernetes (Kong Ingress Controller)

There are two ways to load the code, both with the `kong/ingress` Helm chart:

- **Custom image** (recommended): push the image from step 1, then use
  `helm upgrade --install kong kong/ingress -n kong --create-namespace -f deploy/kubernetes/values-custom-image.yaml`.
- **ConfigMap** (stock image, documented KIC method):
  `kubectl -n kong create configmap kong-plugin-ai-jev-guard --from-file=kong/plugins/ai-jev-guard`,
  then `-f deploy/kubernetes/values-configmap.yaml`. The chart mounts it at
  `/opt/kong/plugins/ai-jev-guard` and sets `KONG_PLUGINS` and `KONG_LUA_PACKAGE_PATH`.

Then apply the plugin resources:

```bash
kubectl -n kong create secret generic typesafe-api-key --from-literal=api_key="$TYPESAFE_API_KEY"
kubectl apply -f deploy/kubernetes/10-kongplugin.yaml      # KongPlugin; api_key via configPatches → secretKeyRef
kubectl apply -f deploy/kubernetes/20-example-route.yaml   # Ingress with konghq.com/plugins: ai-jev-guard
```

- `11-kongclusterplugin.yaml` is the cluster-scoped and global variant.
- `12-kongplugin-vault.yaml` uses `{vault://env/typesafe-api-key}` instead. It
  needs the `customEnv` block in `values-custom-image.yaml`.
- `00-secret.yaml` is a template only. Prefer `kubectl create secret`.

## 4. Konnect hybrid

See [`konnect/README.md`](konnect/README.md). The steps:

1. Upload `schema.lua` to the control plane (`/core-entities/plugin-schemas`).
2. Run the step 1 image on every data plane.

## Verification status

| Item | Status |
|---|---|
| `deploy/Dockerfile` builds on `kong:3.9` (3.9.5); smoke test 4/4 | VERIFIED |
| Same Dockerfile with `--build-arg KONG_IMAGE=kong/kong-gateway:3.9` (Kong Enterprise 3.9.1.2, free mode); smoke test 4/4 | VERIFIED |
| `luarocks lint` on the rockspec | VERIFIED (no changes needed) |
| `pack-rock.sh` → `.all.rock`; `luarocks install` into a clean `kong:3.9`; `Dockerfile.rock` smoke test 4/4 | VERIFIED |
| K8s manifests: `kubeconform -strict` with Kong CRD schemas (datreeio CRDs-catalog), 5/5 valid | VERIFIED (schema only, no cluster) |
| Helm values render (`helm template kong/ingress`): image, `KONG_PLUGINS`, ConfigMap mount, `TYPESAFE_API_KEY` from Secret | VERIFIED (render only) |
| KIC runtime (pods start, configPatches resolves, traffic blocked) | NOT VERIFIED, no cluster |
| Konnect schema upload, DP join, config push | NOT VERIFIED, no Konnect account |
