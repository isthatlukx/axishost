-- F8 -> panel : admin dostane jednorazovy kod do webového panelu (platí 5 minut)
local CHARS = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'
local last = {}

local function code()
    local t = {}
    for i = 1, 8 do
        local n = math.random(#CHARS)
        t[i] = CHARS:sub(n, n)
    end
    return table.concat(t)
end

RegisterCommand('panel', function(src)
    if src == 0 then return end
    if not IsPlayerAceAllowed(src, 'command') then
        return TriggerClientEvent('axis_panel:msg', src, 'Do panelu nemáš přístup. Požádej hostitele o admina.')
    end
    if last[src] and os.time() - last[src] < 10 then return end
    last[src] = os.time()

    local ids = {}
    for i = 0, GetNumPlayerIdentifiers(src) - 1 do
        local id = GetPlayerIdentifier(src, i)
        if id and not id:find('^ip:') then ids[#ids + 1] = id end
    end
    local c = code()
    local name = (GetPlayerName(src) or 'Hráč'):gsub('[%c%^]', ''):sub(1, 24)
    -- panel si tenhle řádek přečte z konzole a do logu ho neuloží
    print(('AXISLOGIN %s %s %s %s'):format(GetConvar('axis_panel_key', '-'), c, table.concat(ids, ','), name))
    TriggerClientEvent('axis_panel:msg', src, 'Kód do panelu: ' .. c .. ' (platí 5 minut)')
end, false)

AddEventHandler('playerDropped', function() last[source] = nil end)
