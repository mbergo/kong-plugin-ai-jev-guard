-- Upstream-response inspection, split out of ai-jev-guard.
-- Implementing `response` makes Kong buffer every proxied response on the
-- routes where this plugin runs (kong/runloop/plugins_iterator.lua:398 ->
-- kong/init.lua:1243 -> Kong.response(), ngx.location.capture). Attach it only
-- to non-streaming routes.
local jev_client = require "kong.plugins.ai-jev-guard.jev_client"
local state_mod  = require "kong.plugins.ai-jev-guard.state"
local rules_mod  = require "kong.plugins.ai-jev-guard.rules"
local common     = require "kong.plugins.ai-jev-guard.common"
local gzip       = require "kong.tools.gzip"


local NAME = "ai-jev-guard-response"

local plugin = {
  PRIORITY = 775,
  VERSION = "0.1.0",
}


--- Returns the upstream body as plain text, inflating gzip.
-- Any other content-encoding is refused rather than silently skipped, so a
-- compressed reply can never bypass inspection.
local function read_upstream_body(headers)
  local raw, rerr = kong.service.response.get_raw_body()
  if raw == nil then
    return nil, "unreadable upstream response body: " .. tostring(rerr)
  end

  local enc = (headers["content-encoding"] or ""):lower()
  if enc == "" or enc == "identity" then
    return raw
  end
  if enc == "gzip" or enc == "x-gzip" then
    local plain, gerr = gzip.inflate_gzip(raw)
    if not plain then
      return nil, "failed to inflate gzip response: " .. tostring(gerr)
    end
    return plain
  end
  return nil, "unsupported response content-encoding: " .. enc
end


function plugin:access(conf)
  -- Ask the upstream for an uncompressed body so it can be inspected; gzip is
  -- still handled below in case the upstream compresses anyway.
  kong.service.request.clear_header("Accept-Encoding")
  -- Kong already forces buffering because this handler has `response`;
  -- make it explicit (and future-proof) anyway.
  kong.service.request.enable_buffering()
end


function plugin:response(conf)
  local headers = kong.service.response.get_headers() or {}
  local content_type = headers["content-type"] or ""
  if content_type:find("text/event-stream", 1, true) then
    kong.log.set_serialize_value("ai_jev_guard.response_skipped", "sse_stream")
    kong.log.notice(NAME, ": skipping inspection on SSE stream (body was buffered)")
    return
  end

  -- Upstream errors (4xx/5xx) are not LLM output: pass them through untouched
  -- instead of turning them into a 503 from the decision service.
  local status = kong.service.response.get_status()
  if status and status >= 400 then
    kong.log.set_serialize_value("ai_jev_guard.response_skipped", "upstream_status_" .. status)
    return
  end

  local raw, berr = read_upstream_body(headers)
  if raw == nil then
    return common.fail(conf, NAME, berr)
  end

  local st, serr = state_mod.extract_response(conf, raw)
  if st == nil then
    return common.fail(conf, NAME, "response state extraction failed: " .. tostring(serr))
  end

  local answers, model, usage, latency_ms = jev_client.ask(common.client_conf(conf), st)
  if not answers then
    return common.fail(conf, NAME, tostring(model))   -- 2nd value is the error
  end
  common.log_call("ai_jev_guard.response_jev", model, usage, latency_ms)

  if conf.log_answers then
    kong.log.set_serialize_value("ai_jev_guard.response_answers", answers)
  end

  local expose = conf.headers and conf.headers.expose_to_client
  local prefix = conf.headers and conf.headers.upstream_prefix or "X-Jev-"

  local rule = rules_mod.evaluate(answers, conf.rules)
  if rule then
    kong.log.set_serialize_value("ai_jev_guard.response_rule", {
      action = rule.action,
      question = rule.when and rule.when.question,
    })

    if rule.action == "block" then
      return kong.response.exit(rule.status or 502, {
        message = rule.message or "response blocked by ai-jev-guard",
      })
    end

    if rule.action == "route" and expose then
      local value = common.scalar_answer(answers[rule.when and rule.when.question])
      if value then
        kong.response.set_header(rule.header or (prefix .. "Route"), value)
      end
    end
  end

  -- The upstream has already answered, so the only consumer of these headers
  -- is the client: send them only when explicitly allowed.
  if expose then
    for name, answer in pairs(answers) do
      local value = common.scalar_answer(answer)
      if value then
        kong.response.set_header(prefix .. name, value)
      end
    end
  end
end


return plugin
