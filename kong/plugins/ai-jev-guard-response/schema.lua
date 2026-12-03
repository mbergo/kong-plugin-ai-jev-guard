-- Reuses the shared connection/question/rule field definitions of ai-jev-guard.
local base = require "kong.plugins.ai-jev-guard.schema"


local base_fields = {}
for _, f in ipairs(base.fields) do
  if f.config then
    for _, cf in ipairs(f.config.fields) do
      local name, def = next(cf)
      base_fields[name] = def
    end
  end
end


local function pick(name)
  return { [name] = base_fields[name] }
end


return {
  name = "ai-jev-guard-response",
  fields = {
    base.fields[1],  -- consumer = no_consumer
    base.fields[2],  -- protocols
    { config = {
        type = "record",
        fields = {
          pick("api_key"),
          pick("endpoint"),
          pick("model"),
          pick("timeout_ms"),
          pick("retries"),
          pick("long_context"),
          pick("fail_mode"),
          { state_source = { type = "string", default = "openai_choice_content",
                             one_of = { "raw_body", "json_path", "openai_last_user",
                                        "openai_messages", "openai_choice_content" } } },
          { json_path = { type = "string" } },
          pick("questions"),
          pick("rules"),
          pick("headers"),
          pick("log_answers"),
        },
        entity_checks = {
          { conditional = {
              if_field = "state_source", if_match = { match = "^json_path$" },
              then_field = "json_path", then_match = { required = true },
          } },
        },
        custom_validator = base.fields[3].config.custom_validator,
      },
    },
  },
}
