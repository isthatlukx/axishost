-- access mode: open / whitelist / dev (set by the AXIS panel, or: queuemode dev|whitelist|open [message])
Mode = {}
local LABEL = { open = true, whitelist = true, dev = true }

function Mode.Get()
    local m = GetConvar('axis_mode', 'dev')
    return LABEL[m] and m or 'dev'
end

function Mode.Note()
    local n = GetConvar('axis_note', '')
    if n ~= '' then return n end
    return Mode.Get() == 'dev' and Config.Dev.Message or nil
end

local function listed(ids)
    if not ids then return false end
    for id in GetConvar('axis_allow', ''):gmatch('[^,%s]+') do
        local kind = id:match('^(%w+):')
        if not kind then kind, id = 'discord', 'discord:' .. id end
        if ids[kind] == id then return true end
    end
    return false
end

function Mode.Allowed(prio, _, ids)
    local m = Mode.Get()
    if m == 'open' or (prio and prio.admin) then return true end
    return m == 'whitelist' and listed(ids)
end

RegisterCommand('queuemode', function(source, args)
    if source ~= 0 then return end
    local m = args[1] and args[1]:lower()
    if m and LABEL[m] then
        SetConvar('axis_mode', m)
        table.remove(args, 1)
        SetConvar('axis_note', table.concat(args, ' '))
    end
    print(('[axis_queue] mode: %s'):format(Mode.Get()))
end, true)
