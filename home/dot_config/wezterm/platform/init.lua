local wezterm = require 'wezterm'

---@class Platform
---@field apply_config fun(config: table)
---@field local_dir fun(): string
---@field script_args fun(name: string, args?: string[]): string[]
---@field script_command fun(name: string, args?: string[]): string

local impl = wezterm.target_triple:find('windows')
    and require 'platform.windows'
    or require 'platform.posix'

local REQUIRED = { 'apply_config', 'local_dir', 'script_args', 'script_command' }
for _, method in ipairs(REQUIRED) do
    assert(type(impl[method]) == 'function', 'platform module missing method: ' .. method)
end

impl.merge = impl.apply_config
return impl
