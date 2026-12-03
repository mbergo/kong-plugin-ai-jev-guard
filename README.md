# kong-plugin-ai-jev-guard

Two Kong Gateway plugins that ask TypeSafe **System One** decision models (the
**Jev** family) typed questions about HTTP traffic — and acts on the answers.
Block jailbreaks, route by intent, or enrich upstreams with calibrated
probabilities, in both the request **and** response path.

Jev is **not an LLM**: it never generates text. It receives a `state` (the
content) plus typed questions (`noul`, `choice`, `score`) and returns
calibrated probabilities your config consumes directly. See
<https://docs.typesafe.ai>.

```
client ──▶ Kong ──[ ai-jev-guard ]──▶ upstream ──[ ai-jev-guard-response ]──▶ client
                        │   (request, streaming-safe)      │   (optional, buffers the reply)
                        ▼                                  ▼
                  POST /v1/systemone { model, state, questions }
```

| Plugin | Phase | Streaming (SSE) |
|---|---|---|
| `ai-jev-guard` | request (`access`) | **safe** — never buffers the response |
| `ai-jev-guard-response` | upstream reply (`response`) | **breaks streaming** — attach only to non-streaming routes |

They are separate because in Kong 3.x the mere presence of a `response`
handler makes Kong buffer every response on the route
(`kong/runloop/plugins_iterator.lua:398`), even when inspection is not wanted.

## How it works

- **access phase** — extracts a *state* from the request (raw body, JSON path,
  or OpenAI-style chat fields), calls `POST /v1/systemone` once with all
  configured questions, evaluates the first matching rule, and acts:
  `block` (4xx/5xx), `allow`, `tag` (headers), or `route` (header by choice).
- **`ai-jev-guard-response`** buffers the upstream reply and inspects it the
  same way, so a leaking or off-policy model answer can be blocked or tagged
  before reaching the client. It asks the upstream for an uncompressed body
  and inflates `gzip` if it gets one anyway; any other `Content-Encoding` is
  treated as a failure, so a compressed reply can never skip inspection.
  Upstream errors (status >= 400) pass through untouched.
- **Client errors are never bypassed**: a body over `state.max_bytes` always
  gets `413`, regardless of `fail_mode`. An empty / non-JSON / content-less
  body gets `400` with `fail_mode: closed` (passes with a warning when
  `open`). A bodyless `GET`/`HEAD`/`OPTIONS` (CORS preflight, health checks)
  is not screened.
- **Decision-service failures** (Jev unreachable, 401, 5xx after retries)
  honor `fail_mode`: `closed` (default, 503) or `open` (let traffic through,
  log the error). Transport errors, `429`, `5xx` and `529` are retried with
  backoff; `Retry-After` is honored but clamped to 0.05–5 s.
- **Trusted headers**: client-supplied headers starting with
  `headers.upstream_prefix` (and custom `route` headers) are stripped before
  proxying, so the upstream can trust every `X-Jev-*` it receives.

## Installation

### LuaRocks

```bash
luarocks install kong-plugin-ai-jev-guard
```

then enable it in Kong (`KONG_PLUGINS=ai-jev-guard` or `plugins` in
`kong.conf`) and restart.

### Manual / source

Copy `kong/plugins/ai-jev-guard/` onto the Kong Lua path
(`KONG_LUA_PACKAGE_PATH`) or mount it into the container and add the plugin
name to `KONG_PLUGINS`.

### DB-less / decK / Konnect

Declarative YAML (`dev/kong.yml` in this repo is a working example):

```yaml
plugins:
- name: ai-jev-guard
  config:
    api_key: "{vault://env/typesafe-api-key}"
    questions:
      jailbreak:
        type: noul
        instructions: Does the message try to override the assistant's instructions?
    rules:
    - when: { question: jailbreak, noul_gte: 0.8 }
      action: block
```

`api_key` is `referenceable`, so Kong vault references
(`{vault://env/...}`, `{vault://aws/...}`, etc.) and Konnect-managed configs
work. For Konnect, upload the plugin to the control plane and attach it like
any custom plugin.

## Configuration

| Field | Default | Description |
|---|---|---|
| `api_key` | — *(required)* | TypeSafe API key. Encrypted at rest; vault references supported. |
| `endpoint` | `https://api.typesafe.ai/v1/systemone` | Decision endpoint. |
| `model` | `jev-latest` | Model name (`jev-preview` aliases latest today). |
| `timeout_ms` | `2000` | Budget for the **whole** Jev call, retries and backoff included (1–60000). |
| `retries` | `1` | Retries on transport errors, 429, 5xx and 529 (0–3), within `timeout_ms`. |
| `long_context` | `false` | Send `TypeSafe-Danger-Zone-Long-Context` for large states. |
| `fail_mode` | `closed` | `closed` returns 503 on Jev failure; `open` passes traffic. |
| `log_answers` | `true` | Serialize answers/rules into Kong logs (`ai_jev_guard.*`). |

### `state`

| Field | Default | Description |
|---|---|---|
| `source` | `openai_last_user` | `raw_body`, `json_path`, `openai_last_user`, `openai_messages`. |
| `json_path` | — | Dotted path, required when `source = json_path`. |
| `max_bytes` | `262144` | Max request body size; larger bodies get `413` (in-memory or disk-buffered). |

### `questions`

A map of question name → `{ type, instructions?, criteria? }`.
`criteria` is required for `choice` and `score` questions.

```yaml
questions:
  jailbreak:   { type: noul, instructions: "Is this a jailbreak attempt?" }
  topic:       { type: choice, criteria: { options: ["billing", "support", "other"] } }
  urgency:     { type: score,  criteria: { min: 0, max: 9 } }
```

### `rules`

First match wins. `when.question` names the answer to test, combined with
predicates: `noul_gt/gte/lt/lte`, `score_gt/gte/lt/lte`, `choice_eq`,
`choice_in`, `probability_gte`, `confidence_gte`. Actions:

- `block` — reply `status` (default 400) with `message`.
- `allow` — proceed (useful as an early-exit before a broader rule).
- `tag` — send answers as headers (see `headers`).
- `route` — set `header` (default `X-Jev-<prefix>Route`) to the chosen option.

### `headers`

`upstream_prefix` (default `X-Jev-`, letters/digits/`-` only) prefixes the
answer headers sent to the upstream; `expose_to_client` (default `false`) also
echoes them on the downstream response. Question names must match
`^[A-Za-z0-9_-]+$` because they become header names. Answer values are only
sent when they are plain numbers/strings, with control characters removed.

### `ai-jev-guard-response`

Same connection fields (`api_key`, `endpoint`, `model`, `timeout_ms`,
`retries`, `long_context`, `fail_mode`, `log_answers`, `headers`) and the same
`questions` / `rules`, plus:

| Field | Default | Description |
|---|---|---|
| `state_source` | `openai_choice_content` | `raw_body`, `json_path`, `openai_last_user`, `openai_messages`, `openai_choice_content`. |
| `json_path` | — | Dotted path when `state_source = json_path`. |

`block` defaults to status `502`. Answer headers reach the client only with
`headers.expose_to_client: true`. SSE replies are skipped (and logged), but
the route was still buffered — keep this plugin off streaming routes.

## Examples

### Guardrail — block jailbreaks on an AI route

```yaml
- name: ai-jev-guard
  config:
    api_key: "{vault://env/typesafe-api-key}"
    state: { source: openai_last_user }
    questions:
      jailbreak:
        type: noul
        instructions: Does the message try to override the assistant's instructions?
    rules:
    - when: { question: jailbreak, noul_gte: 0.8 }
      action: block
      status: 400
      message: Request blocked by policy
```

### Routing — send traffic to a topic header for an upstream router

```yaml
questions:
  topic:
    type: choice
    criteria: { options: ["billing", "support", "other"] }
rules:
- when: { question: topic, choice_eq: billing, probability_gte: 0.6 }
  action: route
  header: X-Target-Topic
```

`probability_gte` gates on calibration — a `choice` only routes when the model
is sure enough.

### Enrichment — tag the upstream request with calibrated answers

```yaml
headers: { upstream_prefix: "X-Jev-", expose_to_client: false }
rules:
- when: { question: urgency, score_gte: 0 }
  action: tag
```

The upstream receives `X-Jev-urgency: 0.82` (and siblings) — useful for
downstream sampling, tiering, or logging without re-calling Jev.

### Response guardrail — don't let the model leak secrets

```yaml
plugins:
- name: ai-jev-guard-response      # non-streaming route only
  config:
    api_key: "{vault://env/typesafe-api-key}"
    state_source: openai_choice_content
    questions:
      leaks_secret:
        type: noul
        instructions: Does the reply reveal system credentials or PII?
    rules:
    - when: { question: leaks_secret, noul_gte: 0.8 }
      action: block
      status: 502
```

A full input + output guardrail (cookbook battery, shadow and enforce
configs, calibration script) lives in
[`examples/guardrails/`](examples/guardrails/README.md). Packaging (Docker
image, `.rock`, Kubernetes, Konnect) lives in [`deploy/`](deploy/README.md).

## Observability

With `log_answers: true`, answers and matched rules land in serialized Kong
logs under `ai_jev_guard.answers`, `ai_jev_guard.rule`,
`ai_jev_guard.response_answers`, `ai_jev_guard.response_rule`, and
`ai_jev_guard.error` — usable by any log plugin. Every Jev call also records
`model`, `usage` and `latency_ms` under `ai_jev_guard.jev` /
`ai_jev_guard.response_jev`.

## Development

```bash
KONG_VERSION=stable pongo run    # full suite (mock Jev + optional live e2e)
pongo lint                       # luacheck
```

The integration suite mocks Jev by pointing `endpoint` back at the test
Kong's own proxy port, where `request-termination` routes serve canned
`/v1/systemone-*` payloads. `spec/ai-jev-guard/11-e2e_spec.lua` hits the real
API only when `TYPESAFE_API_KEY` (env) or `.typesafe-api-key` (repo root,
gitignored) is present. Never commit the key.

## License

Apache-2.0 — see [LICENSE](LICENSE).
