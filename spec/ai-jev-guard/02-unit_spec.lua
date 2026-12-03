local rules = require "kong.plugins.ai-jev-guard.rules"
local state = require "kong.plugins.ai-jev-guard.state"


describe("ai-jev-guard: (unit)", function()


  describe("rules.evaluate", function()

    local answers = {
      jailbreak = { type = "noul", noul = 0.85 },
      harm = { type = "score", score = 1.2, confidence = 0.9 },
      topic = { type = "choice", choice = "billing",
                probabilities = { billing = 0.8, tech = 0.2 } },
    }

    it("matches noul_gte", function()
      local rule = rules.evaluate(answers, {
        { when = { question = "jailbreak", noul_gte = 0.8 }, action = "block" },
      })
      assert.equal("block", rule.action)
    end)

    it("does not match when below threshold", function()
      local rule = rules.evaluate(answers, {
        { when = { question = "jailbreak", noul_gte = 0.9 }, action = "block" },
      })
      assert.is_nil(rule)
    end)

    it("requires all predicates in `when` to match", function()
      local rule = rules.evaluate(answers, {
        { when = { question = "harm", score_gte = 0.8, confidence_gte = 0.95 },
          action = "block" },
      })
      assert.is_nil(rule)
    end)

    it("matches choice_eq + probability_gte", function()
      local rule = rules.evaluate(answers, {
        { when = { question = "topic", choice_eq = "billing", probability_gte = 0.7 },
          action = "route" },
      })
      assert.equal("route", rule.action)
    end)

    it("matches choice_in", function()
      local rule = rules.evaluate(answers, {
        { when = { question = "topic", choice_in = { "billing", "tech" } },
          action = "tag" },
      })
      assert.equal("tag", rule.action)
    end)

    it("returns the first matching rule in order", function()
      local rule = rules.evaluate(answers, {
        { when = { question = "jailbreak", noul_gte = 0.9 }, action = "block" },
        { when = { question = "jailbreak", noul_gte = 0.8 }, action = "tag" },
        { when = { question = "jailbreak", noul_lte = 1 }, action = "allow" },
      })
      assert.equal("tag", rule.action)
    end)

    it("skips rules for missing questions", function()
      local rule = rules.evaluate(answers, {
        { when = { question = "nope", noul_gte = 0.5 }, action = "block" },
      })
      assert.is_nil(rule)
    end)

    it("returns nil for empty rules", function()
      assert.is_nil(rules.evaluate(answers, {}))
      assert.is_nil(rules.evaluate(answers, nil))
    end)

  end)


  describe("state.extract", function()

    local CHAT = [[{"messages":[
      {"role":"system","content":"you are helpful"},
      {"role":"user","content":"first question"},
      {"role":"assistant","content":"first answer"},
      {"role":"user","content":"last question"}]}]]

    local body, content_length, raw_err

    before_each(function()
      body, content_length, raw_err = CHAT, nil, nil
      _G.kong = {
        request = {
          get_header = function(name)
            if name == "Content-Length" then
              return content_length
            end
          end,
          get_raw_body = function()
            if raw_err then
              return nil, raw_err
            end
            return body
          end,
        },
      }
    end)

    it("returns the raw body for source=raw_body", function()
      body = "raw request text"
      local st = assert(state.extract({ source = "raw_body" }))
      assert.equal("raw request text", st)
    end)

    it("returns the last user message for source=openai_last_user", function()
      local st = assert(state.extract({ source = "openai_last_user" }))
      assert.equal("last question", st)
    end)

    it("returns the messages array for source=openai_messages", function()
      local st = assert(state.extract({ source = "openai_messages" }))
      assert.equal(4, #st)
      assert.equal("user", st[4].role)
    end)

    it("walks a dotted path for source=json_path", function()
      body = [[{"extra":{"deep":{"value":"nested text"}}}]]
      local st = assert(state.extract({
        source = "json_path",
        json_path = "extra.deep.value",
      }))
      assert.equal("nested text", st)
    end)

    it("fails when json_path does not exist", function()
      local st, err, kind = state.extract({
        source = "json_path",
        json_path = "missing.path",
      })
      assert.is_nil(st)
      assert.matches("json_path", err)
      assert.equal(state.CLIENT, kind)
    end)

    it("fails when there is no user message", function()
      body = [[{"messages":[{"role":"system","content":"hi"}]}]]
      local st, err, kind = state.extract({ source = "openai_last_user" })
      assert.is_nil(st)
      assert.matches("no user message", err)
      assert.equal(state.CLIENT, kind)
    end)

    it("fails when the body has no messages array", function()
      body = [[{"text":"not a chat"}]]
      local st, err = state.extract({ source = "openai_messages" })
      assert.is_nil(st)
      assert.matches("no messages", err)
    end)

    it("classifies a non-JSON body as a client error", function()
      body = "not json"
      local st, _, kind = state.extract({ source = "openai_last_user" })
      assert.is_nil(st)
      assert.equal(state.CLIENT, kind)
    end)

    it("rejects an in-memory body larger than max_bytes", function()
      local st, err, kind = state.extract({ source = "openai_last_user", max_bytes = 10 })
      assert.is_nil(st)
      assert.matches("too large", err)
      assert.equal(state.TOO_LARGE, kind)
    end)

    it("rejects by Content-Length before reading the body", function()
      content_length = "999999"
      local st, _, kind = state.extract({ source = "raw_body", max_bytes = 1000 })
      assert.is_nil(st)
      assert.equal(state.TOO_LARGE, kind)
    end)

    it("rejects a spooled body the PDK reports as too big", function()
      raw_err = "request body file too big: 20223 > 4096"
      local st, _, kind = state.extract({ source = "openai_last_user", max_bytes = 4096 })
      assert.is_nil(st)
      assert.equal(state.TOO_LARGE, kind)
    end)

  end)


  describe("jev_client.retry_delay", function()
    local jev_client = require("kong.plugins.ai-jev-guard.jev_client")

    it("clamps a negative Retry-After instead of erroring", function()
      local d = jev_client.retry_delay(0, { ["Retry-After"] = "-1" })
      assert.is_true(d > 0 and d <= 5)
    end)

    it("caps a huge Retry-After", function()
      assert.equal(5, jev_client.retry_delay(0, { ["Retry-After"] = "120" }))
    end)

    it("ignores a non-numeric Retry-After", function()
      local d = jev_client.retry_delay(1, { ["Retry-After"] = "soon" })
      assert.is_true(d > 0 and d <= 5)
    end)
  end)


  describe("common.scalar_answer", function()
    local common = require("kong.plugins.ai-jev-guard.common")

    it("returns numbers and strings", function()
      assert.equal("0.5", common.scalar_answer({ noul = 0.5 }))
      assert.equal("billing", common.scalar_answer({ choice = "billing" }))
    end)

    it("drops non-scalar values", function()
      assert.is_nil(common.scalar_answer({ choice = { "a" } }))
      assert.is_nil(common.scalar_answer("x"))
    end)

    it("strips control characters", function()
      assert.equal("billingX-Evil: 1", common.scalar_answer({ choice = "billing\r\nX-Evil: 1" }))
    end)
  end)

end)
