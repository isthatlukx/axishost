Util = {}

function Util.Identifiers(src)
    local ids = {}
    for i = 0, GetNumPlayerIdentifiers(src) - 1 do
        local id = GetPlayerIdentifier(src, i)
        local kind = id and id:match('^(%w+):')
        if kind and not ids[kind] then ids[kind] = id end
    end
    return ids
end

function Util.Strip(id)
    return id and id:gsub('^%w+:', '') or nil
end

function Util.Connected(src)
    return GetPlayerName(src) ~= nil and GetPlayerEndpoint(src) ~= nil
end

function Util.Clock(sec)
    sec = math.max(0, math.floor(sec or 0))
    local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), sec % 60
    if h > 0 then return ('%d:%02d:%02d'):format(h, m, s) end
    return ('%02d:%02d'):format(m, s)
end

function Util.MaxSlots()
    return Config.MaxSlots or GetConvarInt('sv_maxclients', 48)
end
