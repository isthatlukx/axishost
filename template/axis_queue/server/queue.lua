Queue = {}
Queue.list = {}
Queue.loading = {}

local function loadingCount()
    local n = 0
    for _ in pairs(Queue.loading) do n = n + 1 end
    return n
end

local function sort()
    table.sort(Queue.list, function(a, b)
        if a.points ~= b.points then return a.points > b.points end
        return a.order < b.order
    end)
end

local function positionOf(entry)
    for i, e in ipairs(Queue.list) do
        if e == entry then return i end
    end
end

local function remove(entry)
    local i = positionOf(entry)
    if i then table.remove(Queue.list, i) end
end

local startAt = GetGameTimer() + (Config.StartDelay or 0) * 1000

local function freeSlots()
    if GetGameTimer() < startAt then return 0 end
    return Util.MaxSlots() - GetNumPlayerIndices() - loadingCount()
end

local order = 0

local function connecting(src, name, deferrals)
    name = tostring(name or 'Player'):sub(1, 32)

    local ids = Util.Identifiers(src)

    local mode = Mode.Get()
    local checks = {
        { key = 'license', label = 'Rockstar', state = 'wait' },
        { key = 'discord', label = 'Discord', state = 'wait' },
        { key = 'access', label = mode == 'dev' and 'DEV TIME' or 'Whitelist', state = 'wait' },
        { key = 'priority', label = 'Priority', state = 'wait' },
    }
    if Config.Require.Steam then table.insert(checks, 2, { key = 'steam', label = 'Steam', state = 'wait' }) end

    local started = GetGameTimer()
    Wait(150)
    deferrals.presentCard(Card.Checking(name, checks))

    -- po padu hry tu stare spojeni jeste chvili visi
    if ids.license then
        local ghosts = {}
        for _, id in ipairs(GetPlayers()) do
            local other = tonumber(id)
            if other ~= src and GetPlayerIdentifierByType(other, 'license') == ids.license then
                ghosts[#ghosts + 1] = other
            end
        end
        if #ghosts > 0 then
            for _, g in ipairs(ghosts) do DropPlayer(g, 'You reconnected (previous connection closed).') end
            local untilTime = GetGameTimer() + 8000
            local alive = true
            while alive and GetGameTimer() < untilTime do
                alive = false
                for _, g in ipairs(ghosts) do if GetPlayerName(g) then alive = true end end
                Wait(200)
            end
            Wait(2500)
        end
        Queue.loading[ids.license] = nil
    end

    local prio, member

    local function reject(kind, reason)
        deferrals.presentCard(Card.Denied(name, kind))
        local untilTime = os.time() + 180
        while Util.Connected(src) and os.time() < untilTime do Wait(1000) end
        deferrals.done(('%s\n\n%s'):format(Config.ServerName, reason))
    end

    -- vysledky zjistime hned, animace pak bezi uvnitr jednoho obrazku (zadne problikavani)
    local failed
    for _, check in ipairs(checks) do
        if check.key == 'license' then
            check.state = ids.license and 'ok' or 'fail'
        elseif check.key == 'steam' then
            check.state = ids.steam and 'ok' or 'fail'
        elseif check.key == 'discord' then
            -- propojeni + clenstvi na discordu + blacklist v jednom radku
            if not ids.discord then
                check.state = Config.Require.Discord and 'fail' or 'skip'
            elseif not Config.RequireGuild or not Discord.Enabled() then
                check.state = 'ok'
            else
                member = Discord.Member(ids.discord)
                if member == nil then
                    Wait(2000)
                    member = Discord.Member(ids.discord)
                end
                check.state = member and 'ok' or 'fail'
                check.error = member == nil
                check.guild = member == false
                if member and #(Config.Blacklist.Roles or {}) > 0 then
                    local bl = {}
                    for _, r in ipairs(Config.Blacklist.Roles) do bl[tostring(r)] = true end
                    for _, r in ipairs(member.roles or {}) do
                        if bl[tostring(r)] then
                            prio = Priority.Resolve(src, ids)
                            if not prio.admin then check.state, check.blacklist = 'fail', true end
                            break
                        end
                    end
                end
            end
        elseif check.key == 'access' then
            prio = Priority.Resolve(src, ids)
            check.state = (mode == 'open' or Mode.Allowed(prio, prio.roles, ids)) and 'ok' or 'fail'
        elseif check.key == 'priority' then
            prio = prio or Priority.Resolve(src, ids)
            check.state = 'ok'
            check.wait = 'Priority'
            check.label = 'Priority · ' .. prio.label
        end
        if check.state == 'fail' then failed = check break end
    end
    if not Util.Connected(src) then return end

    local spent = (GetGameTimer() - started) / 1000
    local total = math.max(3.2, (Config.MinCheckTime or 5000) / 1000 - spent)
    local times, gap = {}, (total - 0.6) / #checks
    for i, check in ipairs(checks) do
        times[i] = 0.35 + gap * (i - 1) + gap * 0.55
        if check == failed then break end
    end

    -- karta se posle znovu po kazdem kroku a navaze, kde byla.
    -- kdyz se nektera k hraci nedostane (pomaly start pripojeni), dalsi ji nahradi
    local t0 = GetGameTimer()
    local function at() return (GetGameTimer() - t0) / 1000 end
    deferrals.presentCard(Card.Checking(name, checks, times, total, 0))
    for i = 1, #times do
        local waitMs = math.floor((times[i] + 0.08 - at()) * 1000)
        if waitMs > 0 then Wait(waitMs) end
        if not Util.Connected(src) then return end
        deferrals.presentCard(Card.Checking(name, checks, times, total, at()))
    end

    -- neni na seznamu: hostiteli vyskoci okno v Axis Hostu a muze ho pustit rovnou
    if failed and failed.key == 'access' and GetConvar('axis_panel_key', '') ~= '' then
        local list = {}
        for _, id in pairs(ids) do if not id:find('^ip:') then list[#list + 1] = id end end
        local line = ('AXISJOIN %s %s %s %s'):format(GetConvar('axis_panel_key', ''), GetPlayerEndpoint(src) or '-', table.concat(list, ','), (name:gsub('[%c%^]', '')))
        for i = 0, 179 do
            if not Util.Connected(src) then return end
            if i % 20 == 0 then print(line) end
            deferrals.update(('%s\n\nWaiting for the host to let you in'):format(Config.ServerName) .. ('.'):rep(i % 3 + 1))
            Wait(500)
            prio = Priority.Resolve(src, ids)
            if Mode.Allowed(prio, prio.roles, ids) then failed = nil break end
        end
    end

    if failed then
        Wait(2000)
        if failed.key == 'license' then
            return reject('license', 'Your Rockstar license could not be verified. Restart FiveM and try again.')
        elseif failed.key == 'discord' then
            if not ids.discord then
                return reject('discord', 'You need Discord linked with FiveM. Open Discord, restart FiveM and try again.')
            end
            if failed.error then return reject('error', 'Discord is not responding, try again shortly.') end
            if failed.blacklist then return reject('blacklist', 'Your access to this server is blocked.') end
            return reject('guild', 'You are not on our Discord. ' .. (Config.Links.Discord or ''))
        elseif failed.key == 'access' then
            if mode == 'dev' then
                return reject('dev', ('DEV TIME is in progress on this server.%s'):format(Mode.Note() and ('\n' .. Mode.Note()) or ''))
            end
            return reject('whitelist', 'Only whitelisted players can join right now.')
        else
            return reject('steam', 'Steam must be running to join.')
        end
    end

    local rest = math.floor((total - at()) * 1000) + 900
    if rest > 0 then Wait(rest) end
    if not Util.Connected(src) then return end

    for i = #Queue.list, 1, -1 do
        local e = Queue.list[i]
        if e.ids.license == ids.license then
            e.replaced = true
            table.remove(Queue.list, i)
        end
    end

    if #Queue.list >= (Config.MaxQueue or 50) then
        return reject('full', 'The queue is full, try again shortly.')
    end

    order = order + 1
    prio = prio or Priority.Resolve(src, ids)
    local entry = { src = src, name = name, ids = ids, points = prio.points, label = prio.label, joined = os.time(), order = order }
    Queue.list[#Queue.list + 1] = entry
    sort()

    -- karta se prekresli jen kdyz se neco zmeni nebo po RefreshMs, kontrola mista bezi porad
    local tick, lastDraw, lastKey = 0, 0, nil
    while true do
        if entry.replaced then return end
        if not Util.Connected(src) then
            remove(entry)
            return
        end

        local position = positionOf(entry) or 1
        if position == 1 and freeSlots() > 0 then break end

        local key = position .. ':' .. #Queue.list .. ':' .. GetNumPlayerIndices()
        local now = GetGameTimer()
        if key ~= lastKey or now - lastDraw >= (Config.RefreshMs or 5000) then
            tick = tick + 1
            lastKey, lastDraw = key, now
            deferrals.presentCard(Card.Queue(entry, position, #Queue.list, tick, checks))
        end
        Wait(500)
    end

    remove(entry)
    if ids.license then Queue.loading[ids.license] = { at = os.time(), entry = entry } end
    deferrals.presentCard(Card.Joining(entry))
    Wait(1400)
    if Config.DiscordName and type(SetPlayerName) == 'function' then
        local dn = Discord.Name(member or (ids.discord and Discord.Member(ids.discord)))
        if dn then pcall(SetPlayerName, src, dn:sub(1, 32)) end
    end
    deferrals.done()
end

AddEventHandler('playerConnecting', function(name, _, deferrals)
    local src = source
    deferrals.defer()
    Wait(0)
    deferrals.update(('%s  ·  Preparing connection…'):format(Config.ServerName))
    local ok, err = pcall(connecting, src, name, deferrals)
    if not ok then
        print(('^1[axis_queue] chyba pri pripojeni: %s^0'):format(tostring(err)))
        deferrals.done(('%s\n\nSomething went wrong while connecting, please try again.'):format(Config.ServerName))
    end
end)

AddEventHandler('playerJoining', function()
    local license = GetPlayerIdentifierByType(source, 'license')
    if license then Queue.loading[license] = nil end
end)

CreateThread(function()
    while true do
        Wait(5000)
        local now = os.time()
        for license, info in pairs(Queue.loading) do
            if now - info.at > (Config.LoadingTimeout or 240) then Queue.loading[license] = nil end
        end
    end
end)

RegisterCommand('queue', function(source)
    if source ~= 0 then return end
    print(('[axis_queue] Online %d/%d · in queue %d · loading %d'):format(GetNumPlayerIndices(), Util.MaxSlots(), #Queue.list, loadingCount()))
    for i, e in ipairs(Queue.list) do
        print(('  %02d. %s  [%s · %d]  waiting %s'):format(i, e.name, e.label, e.points, Util.Clock(os.time() - e.joined)))
    end
end, true)
