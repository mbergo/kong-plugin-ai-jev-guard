local plugin_name = "ai-jev-guard"
local package_name = "kong-plugin-" .. plugin_name
local package_version = "0.1.0"
local rockspec_revision = "1"

local github_account_name = "mbergo"
local github_repo_name = "kong-plugin-ai-jev-guard"
local git_checkout = package_version == "dev" and "master" or package_version


package = package_name
version = package_version .. "-" .. rockspec_revision
supported_platforms = { "linux", "macosx" }
source = {
  url = "git+https://github.com/"..github_account_name.."/"..github_repo_name..".git",
  branch = git_checkout,
}


description = {
  summary = "Kong plugin that asks TypeSafe Jev (System One) typed questions about HTTP traffic and blocks, routes, or tags based on calibrated answers.",
  detailed = "ai-jev-guard extracts a state from the request (and optionally the buffered upstream response), calls TypeSafe's /v1/systemone decision API, and evaluates declarative rules to block, allow, tag, or route traffic.",
  homepage = "https://github.com/"..github_account_name.."/"..github_repo_name,
  license = "Apache 2.0",
}


dependencies = {
}


build = {
  type = "builtin",
  modules = {
    ["kong.plugins."..plugin_name..".handler"] = "kong/plugins/"..plugin_name.."/handler.lua",
    ["kong.plugins."..plugin_name..".schema"] = "kong/plugins/"..plugin_name.."/schema.lua",
    ["kong.plugins."..plugin_name..".jev_client"] = "kong/plugins/"..plugin_name.."/jev_client.lua",
    ["kong.plugins."..plugin_name..".state"] = "kong/plugins/"..plugin_name.."/state.lua",
    ["kong.plugins."..plugin_name..".rules"] = "kong/plugins/"..plugin_name.."/rules.lua",
    ["kong.plugins."..plugin_name..".common"] = "kong/plugins/"..plugin_name.."/common.lua",
    ["kong.plugins.ai-jev-guard-response.handler"] = "kong/plugins/ai-jev-guard-response/handler.lua",
    ["kong.plugins.ai-jev-guard-response.schema"] = "kong/plugins/ai-jev-guard-response/schema.lua",
  }
}
