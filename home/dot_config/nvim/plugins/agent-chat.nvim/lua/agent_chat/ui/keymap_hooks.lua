local M = {}
local register

function M.setup(callback)
  register = callback
end

function M.apply(scope, buf, actions)
  if register then register(scope, buf, actions) end
end

return M
