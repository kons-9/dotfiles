local M = {}
local sessions = {}
local unsubscribe

local function valid_revision(value)
  return type(value) == "number" and value >= 0 and value % 1 == 0
end

local function reconcile(id, session)
  for ticket in pairs(session.tickets) do
    if ticket.revision and session.queue_revision and ticket.revision <= session.queue_revision then
      session.tickets[ticket] = nil
    end
  end
  if next(session.tickets) then return end
  sessions[id] = nil
  if not next(sessions) then
    unsubscribe()
    unsubscribe = nil
  end
end

function M.observe(snapshot)
  local session = sessions[snapshot.id]
  local revision = snapshot.queueRevision
  if not session or not valid_revision(revision) then return end
  session.queue_revision = math.max(session.queue_revision or 0, revision)
  reconcile(snapshot.id, session)
end

function M.has_pending(id)
  return sessions[id] ~= nil
end

function M.begin(transport, id)
  local session = sessions[id] or { tickets = {} }
  local ticket = {}
  session.tickets[ticket] = true
  sessions[id] = session
  if not unsubscribe then
    -- Keep observing even when the user has hidden or switched away from the session.
    unsubscribe = transport.subscribe(function(snapshot)
      if snapshot then M.observe(snapshot) end
    end)
  end
  return function(err, result)
    if not err and type(result) == "table" and type(result.id) == "string" and result.id ~= ""
        and valid_revision(result.revision) then
      ticket.revision = result.revision
    else
      -- An older broker can accept a prompt without returning a revision. Do
      -- not wait for an impossible snapshot or retry an accepted prompt.
      session.tickets[ticket] = nil
    end
    reconcile(id, session)
  end
end

return M
