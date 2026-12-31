Discord = {}

local cache = {}

local function token()
    local t = GetConvar('axis_queue_token', '')
    if t == '' then t = Config.Bot.Token or '' end
    return (t:gsub('^[Bb]ot%s+', ''))
end

local function request(path)
    local p = promise.new()
    PerformHttpRequest('https://discord.com/api/v10' .. path, function(status, body)
        p:resolve({ status = status, body = body })
    end, 'GET', '', { ['Authorization'] = 'Bot ' .. token(), ['Accept'] = 'application/json' })
    return Citizen.Await(p)
end

function Discord.Enabled()
    return token() ~= '' and (Config.Bot.Guild or '') ~= ''
end

-- table = clen, false = neni na serveru, nil = discord neodpovedel
function Discord.Member(discordId)
    if not discordId or token() == '' or (Config.Bot.Guild or '') == '' then return nil end
    local id = discordId:gsub('^discord:', '')
    local c = cache[id]
    if c and os.time() - c.at < 60 then return c.member end

    local res = request(('/guilds/%s/members/%s'):format(Config.Bot.Guild, id))
    local member
    if res.status == 200 then
        local ok, data = pcall(json.decode, res.body or '')
        member = ok and type(data) == 'table' and data or {}
    elseif res.status == 404 then
        member = false
    else
        return nil
    end
    cache[id] = { at = os.time(), member = member }
    return member
end

function Discord.Roles(discordId)
    local m = Discord.Member(discordId)
    if m == nil or m == false then return m end
    return type(m.roles) == 'table' and m.roles or {}
end

function Discord.Name(member)
    if type(member) ~= 'table' then return nil end
    local function s(v) v = type(v) == 'string' and v:gsub('^%s+', ''):gsub('%s+$', '') or '' return v ~= '' and v or nil end
    local u = type(member.user) == 'table' and member.user or {}
    return s(member.nick) or s(u.global_name) or s(u.username)
end

CreateThread(function()
    if token() == '' then return end
    local res = request('/users/@me')
    if res.status ~= 200 then
        print(('^3[axis_queue] bot token nefunguje (%s)^0'):format(res.status))
    end
end)
