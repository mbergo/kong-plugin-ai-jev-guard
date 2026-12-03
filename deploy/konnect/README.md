# ai-jev-guard on Konnect (hybrid mode)

A custom plugin in Konnect hybrid mode has two parts, deployed separately:

1. **Control plane (Konnect):** only `schema.lua` is uploaded. Konnect uses it
   to add `ai-jev-guard` to the plugin catalog of that control plane and to
   validate configs.
2. **Data planes (your nodes):** the full plugin code must be installed on
   every data plane node. Use the custom image from `deploy/Dockerfile`.

Source: <https://developer.konghq.com/custom-plugins/konnect-hybrid-mode/>
(min. Kong Gateway 3.4). Everything below follows that page.
Status labels: **VERIFIED** means it was run during this work.
**NOT VERIFIED** means it follows the docs but was not run, because there was
no Konnect account or token.

## 1. Upload the schema to the control plane (NOT VERIFIED)

The documented method is the Control Planes Config API, `plugin-schemas`
endpoint. Replace `us` with your region (`eu`, `au`, ...):

```bash
export KONNECT_TOKEN=kpat_...            # personal/system access token
export CONTROL_PLANE_ID=...              # from Gateway Manager

curl -i -X POST \
  "https://us.api.konghq.com/v2/control-planes/$CONTROL_PLANE_ID/core-entities/plugin-schemas" \
  --header "Authorization: Bearer $KONNECT_TOKEN" \
  --header 'Content-Type: application/json' \
  --data "{\"lua_schema\": $(jq -Rs . kong/plugins/ai-jev-guard/schema.lua)}"

# check it
curl -s "https://us.api.konghq.com/v2/control-planes/$CONTROL_PLANE_ID/core-entities/plugin-schemas/ai-jev-guard" \
  --header "Authorization: Bearer $KONNECT_TOKEN"
```

The docs give no decK or kongctl command for uploading a schema. I didn't
search exhaustively. The Konnect Terraform provider may also manage plugin
schemas (NOT VERIFIED). Once the schema exists, decK can manage plugin
*instances* (`deck gateway sync --konnect-control-plane-name ...`) like any
other plugin (NOT VERIFIED).

> **Open risk, check before the first upload.** The Konnect doc says
> "*The schema.lua file must not contain any require() statements*". Our
> `schema.lua` starts with `local typedefs = require "kong.db.schema.typedefs"`
> (it uses `typedefs.no_consumer`, `typedefs.protocols_http`, and
> `typedefs.header_name`). The same doc page shows a schema snippet that uses
> `typedefs.header_name`, so typedefs may be allowed. Not tested. If the upload
> is rejected, inline those three definitions in `schema.lua`. Their values in
> Kong 3.9 are in `kong/db/schema/typedefs.lua`.

## 2. Install the code on each data plane (image VERIFIED, DP join NOT VERIFIED)

Build the image (verified, see `deploy/README.md`):

```bash
docker build -f deploy/Dockerfile -t registry.example.com/kong-ai-jev-guard:0.1.0 .
docker push registry.example.com/kong-ai-jev-guard:0.1.0
```

In the data plane `docker run` that Konnect generates ("New Data Plane Node"
in Gateway Manager), swap `kong/kong-gateway:<ver>` for this image and keep
`KONG_PLUGINS=bundled,ai-jev-guard` (already set in the image).
A trimmed example (NOT VERIFIED; take the real values from Konnect):

```bash
docker run -d --name kong-dp \
  -e KONG_ROLE=data_plane -e KONG_DATABASE=off \
  -e KONG_KONNECT_MODE=on -e KONG_VITALS=off \
  -e KONG_CLUSTER_MTLS=pki \
  -e KONG_CLUSTER_CONTROL_PLANE=<id>.us.cp0.konghq.com:443 \
  -e KONG_CLUSTER_SERVER_NAME=<id>.us.cp0.konghq.com \
  -e KONG_CLUSTER_TELEMETRY_ENDPOINT=<id>.us.tp0.konghq.com:443 \
  -e KONG_CLUSTER_TELEMETRY_SERVER_NAME=<id>.us.tp0.konghq.com \
  -e KONG_CLUSTER_CERT=/certs/tls.crt -e KONG_CLUSTER_CERT_KEY=/certs/tls.key \
  -e KONG_LUA_SSL_TRUSTED_CERTIFICATE=system \
  -e KONG_PLUGINS=bundled,ai-jev-guard \
  -v "$PWD/certs:/certs:ro" \
  -p 127.0.0.1:8000:8000 \
  registry.example.com/kong-ai-jev-guard:0.1.0
```

Publish the proxy port on purpose; `127.0.0.1` is the safe default for a test.
Data planes have no Admin API to publish. On self-managed Kong, **never
publish the Admin API (8001) on a public interface**.

The image is based on OSS `kong:3.9`. Konnect data planes normally run
`kong/kong-gateway` (Enterprise). For Konnect, build with
`--build-arg KONG_IMAGE=kong/kong-gateway:3.9`. The build and the local DB-less
smoke test were VERIFIED on Kong Enterprise 3.9.1.2 (free mode, no license).
Joining Konnect is NOT VERIFIED.

On Kubernetes, use the same image through `deploy/kubernetes/values-custom-image.yaml`.
You can also mount the code from a ConfigMap (`values-configmap.yaml`).

## 3. Configure the plugin

Once steps 1 and 2 are done, `ai-jev-guard` shows up in the control plane's
plugin list. Configure it like a bundled plugin (UI, API, or decK). `api_key` is
`referenceable` and `encrypted`, so use a vault reference rather than a literal
key, for example the env vault `{vault://env/typesafe-api-key}` with
`TYPESAFE_API_KEY` set on the data planes, or a Konnect Config Store vault
(NOT VERIFIED on Konnect).

## Updating and removing

- Code-only change: roll new DP images. The CP schema stays the same.
- Schema change: update the schema in Konnect **first**, then roll the DPs.
  A new required field or default can break DP payload validation until
  both sides match. Konnect has no schema versioning. For a breaking change,
  upload under a new name (e.g. `ai-jev-guard-v2`).
- Removal: delete every plugin instance, then delete the schema, then remove
  the code from the DPs.

Konnect "streaming" custom plugins (code pushed from the CP) only support a single
handler plus schema. `ai-jev-guard` also ships `jev_client.lua`, `state.lua`,
and `rules.lua`, so it needs the file/image-based install above.
