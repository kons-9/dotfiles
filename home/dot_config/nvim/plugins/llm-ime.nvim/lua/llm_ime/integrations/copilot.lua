-- GitHub Copilot Chat Completions adapter using ~/.pi/agent/auth.json.
local M = {}

local token_cache = nil

local function default_auth_path()
    local pi_dir = vim.env.PI_CODING_AGENT_DIR or vim.fs.joinpath(vim.uv.os_homedir(), ".pi", "agent")
    return vim.fs.joinpath(pi_dir, "auth.json")
end

local function endpoint_from_token(tok)
    local proxy = type(tok) == "string" and tok:match("proxy%-ep=([^;]+)")
    if proxy and proxy ~= "" then
        return "https://" .. proxy:gsub("^proxy%.", "api.") .. "/chat/completions"
    end
    return "https://api.githubcopilot.com/chat/completions"
end

local function read_copilot_auth(path)
    local target = (type(path) == "string" and path ~= "") and path or default_auth_path()
    local f = io.open(target, "r")
    if not f then
        return nil, "auth.json not found: " .. target
    end
    local raw = f:read("*a")
    f:close()
    local ok, data = pcall(vim.json.decode, raw)
    if not ok or type(data) ~= "table" or type(data["github-copilot"]) ~= "table" then
        return nil, "github-copilot credentials not found in auth.json"
    end
    return data["github-copilot"], nil
end

local function resolve_token(timeout_sec, auth_path, cb)
    local now_ms = os.time() * 1000
    local cache_key = (type(auth_path) == "string" and auth_path ~= "") and auth_path or default_auth_path()
    if token_cache and token_cache.path == cache_key and token_cache.expires_ms > now_ms + 60000 then
        return cb(token_cache.token, token_cache.url, nil)
    end

    local auth, err = read_copilot_auth(cache_key)
    if not auth then
        return cb(nil, nil, err)
    end

    if type(auth.access) == "string" and auth.access ~= "" and type(auth.expires) == "number" and auth.expires > now_ms + 60000 then
        token_cache = {
            path = cache_key,
            token = auth.access,
            url = endpoint_from_token(auth.access),
            expires_ms = auth.expires,
        }
        return cb(token_cache.token, token_cache.url, nil)
    end

    if type(auth.refresh) ~= "string" or auth.refresh == "" then
        return cb(nil, nil, "github-copilot refresh token missing")
    end

    vim.system({
        "curl",
        "-sS",
        "--max-time",
        tostring(timeout_sec),
        "-H",
        "Authorization: Bearer " .. auth.refresh,
        "-H",
        "Accept: application/json",
        "-H",
        "User-Agent: Neovim-LLM-IME",
        "https://api.github.com/copilot_internal/v2/token",
    }, { text = true }, function(res)
        vim.schedule(function()
            if res.code ~= 0 then
                return cb(nil, nil, "token refresh failed: " .. vim.trim(res.stderr or ""))
            end
            local ok, decoded = pcall(vim.json.decode, res.stdout or "")
            if not ok or type(decoded) ~= "table" or type(decoded.token) ~= "string" then
                return cb(nil, nil, "invalid token refresh response")
            end
            local api_base = type(decoded.endpoints) == "table" and decoded.endpoints.api
            local url = (type(api_base) == "string" and api_base ~= "") and (api_base .. "/chat/completions")
                or endpoint_from_token(decoded.token)
            local exp_ms = (type(decoded.expires_at) == "number" and decoded.expires_at * 1000)
                or (os.time() * 1000 + 1500 * 1000)
            token_cache = { path = cache_key, token = decoded.token, url = url, expires_ms = exp_ms }
            cb(token_cache.token, token_cache.url, nil)
        end)
    end)
end

function M.complete(opts, cb)
    local timeout_sec = opts.timeout_sec or 15
    resolve_token(timeout_sec, opts.auth_path, function(token, url, err)
        if not token then
            return cb(nil, err)
        end

        local payload = vim.json.encode({
            model = opts.model,
            temperature = 0,
            stream = false,
            messages = {
                { role = "system", content = opts.system_prompt },
                { role = "user", content = opts.text },
            },
        })

        vim.system({
            "curl",
            "-sS",
            "--max-time",
            tostring(timeout_sec),
            "-X",
            "POST",
            "-H",
            "Authorization: Bearer " .. token,
            "-H",
            "Content-Type: application/json",
            "-H",
            "Copilot-Integration-Id: vscode-chat",
            "-H",
            "Editor-Version: Neovim/" .. tostring(vim.version().major) .. "." .. tostring(vim.version().minor),
            "--data-binary",
            "@-",
            url,
        }, { stdin = payload, text = true }, function(res)
            vim.schedule(function()
                if res.code ~= 0 then
                    return cb(nil, "curl failed: " .. vim.trim(res.stderr or ""))
                end
                local ok, decoded = pcall(vim.json.decode, res.stdout or "")
                if not ok or type(decoded) ~= "table" then
                    return cb(nil, "invalid API response")
                end
                if decoded.error then
                    local msg = type(decoded.error) == "table" and decoded.error.message or tostring(decoded.error)
                    return cb(nil, "API error: " .. tostring(msg))
                end
                local choice = type(decoded.choices) == "table" and decoded.choices[1]
                local content = choice and choice.message and choice.message.content
                if type(content) ~= "string" then
                    return cb(nil, "empty response from model")
                end
                cb(content, nil)
            end)
        end)
    end)
end

return M
