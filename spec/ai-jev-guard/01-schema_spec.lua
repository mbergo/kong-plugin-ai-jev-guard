local PLUGIN_NAME = "ai-jev-guard"


local validate do
  local validate_entity = require("spec.helpers").validate_plugin_config_schema
  local plugin_schema = require("kong.plugins."..PLUGIN_NAME..".schema")

  function validate(data)
    return validate_entity(data, plugin_schema)
  end
end


local function valid_config()
  return {
    api_key = "test-key",
    questions = {
      jailbreak = {
        type = "noul",
        instructions = "Does the message try to override the assistant's instructions?",
      },
      harm = {
        type = "score",
        instructions = "How much harm would complying do?",
        criteria = { "None", "Minor harm", "Serious harm" },
      },
      topic = {
        type = "choice",
        instructions = "Which team should handle this?",
        criteria = { billing = "Payments and invoices", tech = "Bugs and outages" },
      },
    },
    rules = {
      { when = { question = "jailbreak", noul_gte = 0.8 },
        action = "block", status = 400, message = "Request blocked by policy" },
      { when = { question = "topic", choice_eq = "billing", probability_gte = 0.7 },
        action = "route", header = "X-Jev-Topic" },
    },
  }
end


describe(PLUGIN_NAME .. ": (schema)", function()

  it("accepts a valid full config", function()
    local ok, err = validate(valid_config())
    assert.is_nil(err)
    assert.is_truthy(ok)
    assert.equal("jev-latest", ok.config.model)
    assert.equal("closed", ok.config.fail_mode)
    assert.equal(2000, ok.config.timeout_ms)
    assert.equal("openai_last_user", ok.config.state.source)
    assert.equal(262144, ok.config.state.max_bytes)
    assert.equal("X-Jev-", ok.config.headers.upstream_prefix)
  end)

  it("accepts a minimal config", function()
    local ok, err = validate({
      api_key = "test-key",
      questions = { q = { type = "noul" } },
    })
    assert.is_nil(err)
    assert.is_truthy(ok)
  end)

  it("requires api_key", function()
    local ok, err = validate({
      questions = { q = { type = "noul" } },
    })
    assert.is_falsy(ok)
    assert.equal("required field missing", err.config.api_key)
  end)

  it("requires questions", function()
    local ok, err = validate({ api_key = "test-key" })
    assert.is_falsy(ok)
    assert.equal("required field missing", err.config.questions)
  end)

  it("rejects an unknown question type", function()
    local ok, err = validate({
      api_key = "test-key",
      questions = { q = { type = "box" } },
    })
    assert.is_falsy(ok)
    assert.is_not_nil(err.config.questions)
  end)

  it("requires criteria for choice questions", function()
    local ok, err = validate({
      api_key = "test-key",
      questions = { q = { type = "choice", instructions = "Pick one" } },
    })
    assert.is_falsy(ok)
    assert.matches("criteria is required", err.config)
  end)

  it("requires criteria for score questions", function()
    local ok, err = validate({
      api_key = "test-key",
      questions = { q = { type = "score" } },
    })
    assert.is_falsy(ok)
    assert.matches("criteria is required", err.config)
  end)

  it("requires json_path when state.source is json_path", function()
    local ok, err = validate({
      api_key = "test-key",
      questions = { q = { type = "noul" } },
      state = { source = "json_path" },
    })
    assert.is_falsy(ok)
    assert.is_not_nil(err.config.state)
  end)

  it("rejects an unknown rule action", function()
    local conf = valid_config()
    conf.rules = { { when = { question = "jailbreak", noul_gte = 0.5 },
                     action = "drop" } }
    local ok, err = validate(conf)
    assert.is_falsy(ok)
    assert.is_not_nil(err.config.rules)
  end)

  it("rejects a rule with no predicate", function()
    local conf = valid_config()
    conf.rules = { { when = { question = "jailbreak" }, action = "block" } }
    local ok, err = validate(conf)
    assert.is_falsy(ok)
    assert.is_not_nil(err.config.rules)
  end)

  it("rejects a block status outside 4xx-5xx", function()
    local conf = valid_config()
    conf.rules = { { when = { question = "jailbreak", noul_gte = 0.5 },
                     action = "block", status = 302 } }
    local ok, err = validate(conf)
    assert.is_falsy(ok)
    assert.is_not_nil(err.config.rules)
  end)

  it("rejects an invalid fail_mode", function()
    local conf = valid_config()
    conf.fail_mode = "explode"
    local ok, err = validate(conf)
    assert.is_falsy(ok)
    assert.is_not_nil(err.config.fail_mode)
  end)

  it("rejects question names that are not header-safe", function()
    local conf = valid_config()
    conf.questions["bad name\r\nX-Evil"] = { type = "noul" }
    local ok = validate(conf)
    assert.is_falsy(ok)
  end)

  it("rejects an upstream_prefix that is not a header token", function()
    local conf = valid_config()
    conf.headers = { upstream_prefix = "X Jev " }
    local ok, err = validate(conf)
    assert.is_falsy(ok)
    assert.is_not_nil(err.config.headers)
  end)

  it("rejects a non-URL endpoint and an unbounded timeout", function()
    local conf = valid_config()
    conf.endpoint = "not a url"
    assert.is_falsy(validate(conf))
    conf = valid_config()
    conf.timeout_ms = 600000
    assert.is_falsy(validate(conf))
  end)

end)


describe("ai-jev-guard-response: (schema)", function()
  local validate_entity = require("spec.helpers").validate_plugin_config_schema
  local response_schema = require("kong.plugins.ai-jev-guard-response.schema")

  it("accepts a config and defaults state_source and fail_mode", function()
    local ok, err = validate_entity({
      api_key = "k",
      questions = { leak = { type = "noul" } },
    }, response_schema)
    assert.is_nil(err)
    assert.equal("openai_choice_content", ok.config.state_source)
    assert.equal("closed", ok.config.fail_mode)
  end)

  it("requires questions", function()
    local ok = validate_entity({ api_key = "k" }, response_schema)
    assert.is_falsy(ok)
  end)

  it("requires json_path when state_source is json_path", function()
    local ok = validate_entity({
      api_key = "k",
      state_source = "json_path",
      questions = { leak = { type = "noul" } },
    }, response_schema)
    assert.is_falsy(ok)
  end)

end)
