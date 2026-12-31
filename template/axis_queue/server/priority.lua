Priority = {}
Priority.dropped = {}

local function pick(best, c)
    if c and c.points > best.points then return { points = c.points, label = c.label } end
    return best
end

local function esxAdmin(ids)
    if not ids.license or GetResourceState('oxmysql') ~= 'started' then return false end
    local hex = Util.Strip(ids.license)
    local ok, rows = pcall(function()
        return exports.oxmysql:query_async('SELECT `group` FROM `users` WHERE `identifier` = ? OR `identifier` LIKE ?', { hex, '%:' .. hex })
    end)
    if not ok or type(rows) ~= 'table' then return false end
    local admin = {}
    for _, g in ipairs(Config.Admin.EsxGroups or {}) do admin[g] = true end
    for _, r in ipairs(rows) do
        if admin[r.group] then return true end
    end
    return false
end

local function isAdmin(src, ids, roles)
    for _, ace in ipairs(Config.Admin.Ace or {}) do
        if IsPlayerAceAllowed(src, ace) then return true end
    end
    if type(roles) == 'table' and #(Config.Admin.Roles or {}) > 0 then
        local set = {}
        for _, r in ipairs(Config.Admin.Roles) do set[tostring(r)] = true end
        for _, r in ipairs(roles) do
            if set[tostring(r)] then return true end
        end
    end
    return esxAdmin(ids)
end

function Priority.Resolve(src, ids)
    local roles = Discord.Roles(ids.discord)

    if isAdmin(src, ids, roles) then
        return { points = Config.Admin.Points, label = Config.Admin.Label, admin = true, roles = roles }
    end

    local best = { points = Config.Default.points, label = Config.Default.label }
    if type(roles) == 'table' then
        for _, r in ipairs(roles) do best = pick(best, Config.Roles[tostring(r)]) end
    end

    best.roles = roles
    local rc = Config.Reconnect
    local at = ids.license and Priority.dropped[ids.license]
    if rc.Enabled and at and os.time() - at <= rc.Minutes * 60 then
        best = pick(best, { points = rc.Points, label = rc.Label })
        best.roles = roles
    end
    return best
end

AddEventHandler('playerDropped', function(reason)
    reason = tostring(reason or '')
    if reason:find('Exiting') or reason:find('Disconnected') or reason:find('Kicked') or reason:find('Banned') then return end
    local license = GetPlayerIdentifierByType(source, 'license')
    if license then Priority.dropped[license] = os.time() end
end)
