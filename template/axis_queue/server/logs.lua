local function send(url, embed)
    if not url or url == '' then return end
    PerformHttpRequest(url, function() end, 'POST', json.encode({
        username = Config.ServerName,
        embeds = { embed },
    }), { ['Content-Type'] = 'application/json' })
end

local function idsOf(src)
    local ids = Util.Identifiers(src)
    return {
        discord = ids.discord and ('<@%s>'):format(Util.Strip(ids.discord)) or '-',
        steam = ids.steam and Util.Strip(ids.steam) or '-',
        license = ids.license and Util.Strip(ids.license) or '-',
    }
end

local function fields(i, extra)
    local f = extra or {}
    f[#f + 1] = { name = 'Discord', value = i.discord, inline = true }
    f[#f + 1] = { name = 'Steam', value = i.steam, inline = true }
    f[#f + 1] = { name = 'License', value = ('`%s`'):format(i.license), inline = false }
    return f
end

AddEventHandler('playerJoining', function()
    local src = source
    send(Config.Webhooks.Join, {
        color = 0x46c37b,
        title = 'Joined',
        description = ('**%s** joined the server.'):format(GetPlayerName(src) or '?'),
        fields = fields(idsOf(src)),
        footer = { text = Config.ServerName },
        timestamp = os.date('!%Y-%m-%dT%H:%M:%SZ'),
    })
end)

AddEventHandler('playerDropped', function(reason)
    local src = source
    local ped = GetPlayerPed(src)
    local c = ped and ped ~= 0 and GetEntityCoords(ped)
    local where = (c and (math.abs(c.x) > 0.1 or math.abs(c.y) > 0.1)) and ('%.2f, %.2f, %.2f'):format(c.x, c.y, c.z) or 'not in game'
    send(Config.Webhooks.Leave, {
        color = 0xe5484d,
        title = 'Left',
        description = ('**%s** left.\n**Reason:** %s'):format(GetPlayerName(src) or '?', tostring(reason or '-')),
        fields = fields(idsOf(src), { { name = 'Position', value = ('```%s```'):format(where), inline = false } }),
        footer = { text = Config.ServerName },
        timestamp = os.date('!%Y-%m-%dT%H:%M:%SZ'),
    })
end)

if Config.DisableHardcap then
    AddEventHandler('onResourceStarting', function(res)
        if res == 'hardcap' then CancelEvent() end
    end)
    CreateThread(function()
        Wait(2000)
        if GetResourceState('hardcap') == 'started' then StopResource('hardcap') end
    end)
end
