Card = {}

local W = 720
local FONT = "'Segoe UI Variable Display','Segoe UI Variable Text','Segoe UI',Inter,Arial,sans-serif"
local RES = GetCurrentResourceName()

local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local enc = {}
for i = 0, 63 do enc[i] = B64:sub(i + 1, i + 1) end

local function base64(data)
    local out, n = {}, #data
    for i = 1, n, 3 do
        local a, b, c = data:byte(i, i + 2)
        local v = a * 65536 + (b or 0) * 256 + (c or 0)
        out[#out + 1] = enc[v >> 18 & 63] .. enc[v >> 12 & 63]
            .. (b and enc[v >> 6 & 63] or '=') .. (c and enc[v & 63] or '=')
    end
    return table.concat(out)
end

local function esc(text)
    return (tostring(text or ''):gsub('[&<>"\']', { ['&'] = '&amp;', ['<'] = '&lt;', ['>'] = '&gt;', ['"'] = '&quot;', ["'"] = '&apos;' }))
end

local function accent()
    local a = tostring(Config.Accent or '#ffffff')
    return a:match('^#%x%x%x%x%x%x$') and a or '#ffffff'
end

local function strong(name)
    return ('<tspan font-weight="600" fill="#eceef1">%s</tspan>'):format(name)
end

local logoUri
local function logo()
    if logoUri == nil then
        local raw = Config.Logo and LoadResourceFile(RES, Config.Logo)
        if raw and #raw > 0 then
            local mime = Config.Logo:lower():find('%.jpe?g$') and 'image/jpeg' or (Config.Logo:lower():find('%.webp$') and 'image/webp' or 'image/png')
            logoUri = ('data:%s;base64,%s'):format(mime, base64(raw))
        else
            logoUri = false
        end
    end
    return logoUri
end

local function phase(period)
    return (GetGameTimer() / 1000) % period
end

local function txt(x, y, value, size, weight, fill, opts)
    opts = opts or {}
    return ('<text x="%s" y="%s" font-family="%s" font-size="%s" font-weight="%s" fill="%s"%s%s>%s</text>'):format(
        x, y, FONT, size, weight, fill,
        opts.anchor and (' text-anchor="%s"'):format(opts.anchor) or '',
        opts.spacing and (' letter-spacing="%s"'):format(opts.spacing) or '',
        value)
end

local function header(pill, live)
    local p = phase(1.8)
    local parts = {}

    local lg = logo()
    parts[#parts + 1] = '<rect x="0" y="2" width="64" height="64" rx="18" fill="url(#logobg)"/>'
    parts[#parts + 1] = '<rect x=".5" y="2.5" width="63" height="63" rx="17.5" fill="none" stroke="url(#orbRing)"/>'
    if lg then
        parts[#parts + 1] = ('<image href="%s" x="9" y="11" width="46" height="46" preserveAspectRatio="xMidYMid meet"/>'):format(lg)
    else
        parts[#parts + 1] = txt(32, 46, 'Q', 30, 800, 'url(#silver)', { anchor = 'middle' })
    end

    parts[#parts + 1] = txt(82, 30, esc(GetConvar('axis_name', Config.ServerName)), 21, 700, '#f6f7f9', { spacing = 0.6 })
    parts[#parts + 1] = ('<rect x="82" y="42" width="54" height="18" rx="5" fill="%s" fill-opacity=".14" stroke="%s" stroke-opacity=".35"/>'):format(accent(), accent())
    parts[#parts + 1] = txt(109, 55, 'QUEUE', 9.5, 800, accent(), { anchor = 'middle', spacing = 1.4 })
    local tx = 146
    local m = Mode and Mode.Get and Mode.Get() or 'open'
    if m ~= 'open' then
        local label = m == 'dev' and 'DEV TIME' or 'WHITELIST'
        local col = m == 'dev' and '#f5b14a' or '#ffffff'
        local cw = 16 + #label * 7
        parts[#parts + 1] = ('<rect x="142" y="42" width="%d" height="18" rx="5" fill="%s" fill-opacity=".14" stroke="%s" stroke-opacity=".4"/>'):format(cw, col, col)
        parts[#parts + 1] = txt(142 + cw / 2, 55, label, 9.5, 800, col, { anchor = 'middle', spacing = 1.4 })
        tx = 142 + cw + 10
    end
    parts[#parts + 1] = txt(tx, 55, esc(Config.Tagline or ''), 11, 600, '#7d828b', { spacing = 1.6 })

    local pillW = 40 + utf8.len(pill) * 8.6
    local px = W - pillW
    parts[#parts + 1] = ('<rect x="%s" y="20" width="%s" height="28" rx="14" fill="#ffffff" fill-opacity=".05" stroke="#ffffff" stroke-opacity=".1"/>'):format(px, pillW)
    if live then
        parts[#parts + 1] = ('<circle cx="%s" cy="34" r="7" fill="%s" fill-opacity=".25"><animate attributeName="r" values="3.5;8;3.5" dur="1.8s" begin="-%.2fs" repeatCount="indefinite"/><animate attributeName="fill-opacity" values=".35;0;.35" dur="1.8s" begin="-%.2fs" repeatCount="indefinite"/></circle>'):format(px + 16, accent(), p, p)
    end
    parts[#parts + 1] = ('<circle cx="%s" cy="34" r="3.5" fill="%s"/>'):format(px + 16, live and accent() or '#6f7580')
    parts[#parts + 1] = txt(px + 28, 38.5, pill, 11, 700, '#d7dae0', { spacing = 1.5 })

    parts[#parts + 1] = ('<rect x="0" y="84" width="%d" height="1" fill="url(#fade)"/>'):format(W)
    return table.concat(parts)
end

local function bar(y, full)
    if full then
        return ('<rect x="0" y="%d" width="%d" height="4" rx="2" fill="url(#accentH)"/>'):format(y, W)
    end
    local p = phase(2.4)
    return ('<g clip-path="url(#barclip%d)"><rect x="0" y="%d" width="%d" height="4" fill="#fff" fill-opacity=".07"/>'
        .. '<rect x="-240" y="%d" width="240" height="4" fill="url(#shine)"><animate attributeName="x" from="-240" to="%d" dur="2.4s" begin="-%.2fs" repeatCount="indefinite"/></rect></g>'
        .. '<clipPath id="barclip%d"><rect x="0" y="%d" width="%d" height="4" rx="2"/></clipPath>'):format(y, y, W, y, W, p, y, y, W)
end

local function tile(x, y, w, label, value)
    return table.concat({
        ('<rect x="%s" y="%s" width="%s" height="64" rx="14" fill="#ffffff" fill-opacity=".035" stroke="#ffffff" stroke-opacity=".07"/>'):format(x, y, w),
        txt(x + 18, y + 25, label, 10.5, 700, '#7d828b', { spacing = 1.6 }),
        txt(x + 18, y + 49, esc(value), 17, 600, '#f1f2f4'),
    })
end

-- odpocet uvnitr obrazku, aby se karta nemusela prekreslovat kazdou vterinu
local function clockTicks(x, y, from, n)
    local out = {}
    for k = 0, n - 1 do
        local el = txt(x, y, Util.Clock(from + k), 17, 600, '#f1f2f4')
        if k == 0 then
            out[#out + 1] = ('<g>%s<set attributeName="opacity" to="0" begin="1s"/></g>'):format(el)
        elseif k == n - 1 then
            out[#out + 1] = ('<g opacity="0">%s<set attributeName="opacity" to="1" begin="%ds"/></g>'):format(el, k)
        else
            out[#out + 1] = ('<g opacity="0">%s<set attributeName="opacity" to="1" begin="%ds"/><set attributeName="opacity" to="0" begin="%ds"/></g>'):format(el, k, k + 1)
        end
    end
    return table.concat(out)
end

local function checkIcon(cx, cy, state)
    if state == 'ok' then
        return ('<circle cx="%s" cy="%s" r="9" fill="#ffffff" fill-opacity=".92"/><path d="M%s %s l3 3 l5.5 -6" fill="none" stroke="#111216" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>')
            :format(cx, cy, cx - 4.3, cy + 0.3)
    elseif state == 'fail' then
        return ('<circle cx="%s" cy="%s" r="9" fill="#e5484d"/><path d="M%s %s l6 6 M%s %s l-6 6" stroke="#fff" stroke-width="2" stroke-linecap="round"/>')
            :format(cx, cy, cx - 3, cy - 3, cx + 3, cy - 3)
    elseif state == 'skip' then
        return ('<circle cx="%s" cy="%s" r="8.5" fill="none" stroke="#ffffff" stroke-opacity=".22"/><path d="M%s %s h6" stroke="#ffffff" stroke-opacity=".45" stroke-width="2" stroke-linecap="round"/>')
            :format(cx, cy, cx - 3, cy)
    end
    return ('<circle cx="%s" cy="%s" r="8.5" fill="none" stroke="#ffffff" stroke-opacity=".12" stroke-width="2"/>'
        .. '<path d="M%s %s a8.5 8.5 0 0 1 8.5 8.5" fill="none" stroke="%s" stroke-width="2" stroke-linecap="round">'
        .. '<animateTransform attributeName="transform" type="rotate" from="0 %s %s" to="360 %s %s" dur=".9s" begin="-%.2fs" repeatCount="indefinite"/></path>')
        :format(cx, cy, cx, cy - 8.5, accent(), cx, cy, cx, cy, phase(0.9))
end

local STATE_TEXT = { ok = 'Verified', fail = 'Missing', skip = 'Optional', wait = 'Checking…' }

local function checks(y, list)
    local out = { txt(0, y, 'ACCOUNT CHECK', 10.5, 700, '#7d828b', { spacing = 1.6 }) }
    local colW = W / 2
    for i, c in ipairs(list) do
        local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
        local x, cy = col * colW, y + 28 + row * 34
        out[#out + 1] = checkIcon(x + 9, cy, c.state)
        out[#out + 1] = txt(x + 28, cy + 5, esc(c.label), 14, 600, c.state == 'wait' and '#9aa0a8' or '#eceef1')
        out[#out + 1] = txt(x + colW - (col == 0 and 28 or 0), cy + 5, STATE_TEXT[c.state] or '', 12, 500,
            c.state == 'fail' and '#ff8b8f' or '#7d828b', { anchor = 'end' })
    end
    return table.concat(out), y + 28 + math.ceil(#list / 2) * 34
end

local function tip(y, index)
    local tips = Config.Tips or {}
    if #tips == 0 then return '', y end
    local t = tips[index % #tips + 1]
    return table.concat({
        ('<rect x="0" y="%d" width="%d" height="1" fill="url(#fade)"/>'):format(y, W),
        ('<rect x="0" y="%d" width="34" height="20" rx="6" fill="#ffffff" fill-opacity=".08"/>'):format(y + 18),
        txt(17, y + 32, 'TIP', 10, 800, '#d7dae0', { anchor = 'middle', spacing = 1 }),
        txt(46, y + 32.5, esc(t), 12.5, 400, '#8b8f97'),
    }), y + 46
end

local function defs()
    local a = accent()
    return '<defs>'
        .. '<linearGradient id="silver" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ffffff"/><stop offset=".55" stop-color="#e3e5e9"/><stop offset="1" stop-color="#9aa0a8"/></linearGradient>'
        .. ('<linearGradient id="accentH" x1="0" x2="1"><stop offset="0" stop-color="%s" stop-opacity=".45"/><stop offset="1" stop-color="%s"/></linearGradient>'):format(a, a)
        .. ('<linearGradient id="shine" x1="0" x2="1"><stop offset="0" stop-color="%s" stop-opacity="0"/><stop offset=".5" stop-color="%s" stop-opacity=".95"/><stop offset="1" stop-color="%s" stop-opacity="0"/></linearGradient>'):format(a, a, a)
        .. '<linearGradient id="fade" x1="0" x2="1"><stop offset="0" stop-color="#fff" stop-opacity=".16"/><stop offset=".7" stop-color="#fff" stop-opacity=".06"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient>'
        .. '<radialGradient id="orb" cx=".35" cy=".3" r=".9"><stop offset="0" stop-color="#ffffff" stop-opacity=".14"/><stop offset="1" stop-color="#ffffff" stop-opacity=".02"/></radialGradient>'
        .. '<linearGradient id="orbRing" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".35"/><stop offset="1" stop-color="#fff" stop-opacity=".05"/></linearGradient>'
        .. ('<radialGradient id="logobg" cx=".5" cy=".42" r=".75"><stop offset="0" stop-color="%s" stop-opacity=".32"/><stop offset=".6" stop-color="%s" stop-opacity=".1"/><stop offset="1" stop-color="#0d0f14" stop-opacity=".9"/></radialGradient>'):format(a, a)
        .. '</defs>'
end

local function svg(height, body)
    local doc = ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">%s%s</svg>')
        :format(W, height, W, height, defs(), body)
    -- bez base64 = o tretinu mensi karta, rychleji se k hraci dostane
    return 'data:image/svg+xml;charset=utf-8,' .. doc:gsub('[%%#\128-\255"]', function(ch) return ('%%%02X'):format(ch:byte()) end)
end

local function actions()
    local list = {}
    for _, k in ipairs({ 'Discord', 'Rules' }) do
        local url = Config.Links[k]
        if url and url ~= '' then list[#list + 1] = { type = 'Action.OpenUrl', title = k, url = url } end
    end
    return list
end

local function card(image, alt)
    return json.encode({
        type = 'AdaptiveCard',
        ['$schema'] = 'http://adaptivecards.io/schemas/adaptive-card.json',
        version = '1.3',
        body = { { type = 'Image', url = image, size = 'Stretch', altText = alt or Config.ServerName } },
        actions = actions(),
    })
end

local function bigNumber(a, b, label)
    return txt(W, 140, ('%d<tspan font-size="17" fill="#7d828b" font-weight="500"> / %d</tspan>'):format(a, b), 46, 700, 'url(#silver)', { anchor = 'end' })
        .. txt(W, 164, label, 10.5, 700, '#7d828b', { anchor = 'end', spacing = 1.6 })
end

local function fadeIn(at, dur)
    return ('<animate attributeName="opacity" from="0" to="1" begin="%.2fs" dur="%.2fs" fill="freeze"/>'):format(at, dur or .35)
end

local function fadeOut(at, dur)
    return ('<animate attributeName="opacity" from="1" to="0" begin="%.2fs" dur="%.2fs" fill="freeze"/>'):format(at, dur or .25)
end

-- jeden radek overeni, ktery se v case t sam prepne z "overuji" na vysledek
local function staticRow(x, cy, colW, col, c, state)
    local right = x + colW - (col == 0 and 28 or 0)
    local done = state ~= 'wait'
    return checkIcon(x + 9, cy, state)
        .. txt(x + 28, cy + 5, esc(done and c.label or (c.wait or c.label)), 14, 600, done and '#eceef1' or '#9aa0a8')
        .. txt(right, cy + 5, STATE_TEXT[state] or '', 12, 500, state == 'fail' and '#ff8b8f' or '#7d828b', { anchor = 'end' })
end

-- jeden radek, ktery se v case t sam prepne z "overuji" na vysledek
local function timedRow(x, cy, colW, col, c, t)
    if not t then return staticRow(x, cy, colW, col, c, 'wait') end
    if t <= 0 then return staticRow(x, cy, colW, col, c, c.state) end

    local out = {}
    out[#out + 1] = ('<g>%s%s</g>'):format(checkIcon(x + 9, cy, 'wait'), fadeOut(t))
    out[#out + 1] = ('<g opacity="0"><g transform="translate(%s %s)"><g>%s<animateTransform attributeName="transform" type="scale" values=".4;1.18;1" keyTimes="0;.6;1" begin="%.2fs" dur=".45s" fill="freeze"/></g></g>%s</g>')
        :format(x + 9, cy, checkIcon(0, 0, c.state), t, fadeIn(t, .2))
    out[#out + 1] = ('<g>%s%s</g>'):format(txt(x + 28, cy + 5, esc(c.wait or c.label), 14, 600, '#9aa0a8'), fadeOut(t))
    out[#out + 1] = ('<g opacity="0">%s%s</g>'):format(txt(x + 28, cy + 5, esc(c.label), 14, 600, '#eceef1'), fadeIn(t))
    local right = x + colW - (col == 0 and 28 or 0)
    out[#out + 1] = ('<g>%s%s</g>'):format(txt(right, cy + 5, STATE_TEXT.wait, 12, 500, '#7d828b', { anchor = 'end' }), fadeOut(t))
    out[#out + 1] = ('<g opacity="0">%s%s</g>'):format(txt(right, cy + 5, STATE_TEXT[c.state] or '', 12, 500,
        c.state == 'fail' and '#ff8b8f' or '#7d828b', { anchor = 'end' }), fadeIn(t))
    return table.concat(out)
end

-- list: kontroly s vysledkem, times: kdy se ktera overi (s od zacatku),
-- at: kolik sekund uz ubehlo (karta se posila znovu a navaze tam, kde byla)
function Card.Checking(name, list, times, dur, at)
    at = at or 0
    local total = #list
    local y = 236
    local out = { txt(0, y, 'ACCOUNT CHECK', 10.5, 700, '#7d828b', { spacing = 1.6 }) }
    local colW = W / 2
    local rel = {}
    if times then
        for i, t in ipairs(times) do rel[i] = t - at end
    end
    for i, c in ipairs(list) do
        local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
        out[#out + 1] = timedRow(col * colW, y + 28 + row * 34, colW, col, c, times and rel[i])
    end
    local height = y + 28 + math.ceil(total / 2) * 34 + 6

    local num = {}
    for k = 1, total do
        local el = txt(W, 140, ('%d<tspan font-size="17" fill="#7d828b" font-weight="500"> / %d</tspan>'):format(k, total), 46, 700, 'url(#silver)', { anchor = 'end' })
        if not times then
            if k == 1 then num[#num + 1] = el end
        elseif k <= #rel then
            local from = k == 1 and -1 or rel[k - 1]
            local to = k < #rel and rel[k] or nil
            if not (to and to <= 0) then
                if from <= 0 then
                    num[#num + 1] = ('<g>%s%s</g>'):format(el, to and fadeOut(to, .2) or '')
                else
                    num[#num + 1] = ('<g opacity="0">%s%s%s</g>'):format(el, fadeIn(from, .3), to and fadeOut(to, .2) or '')
                end
            end
        end
    end

    local barSvg = ('<rect x="0" y="190" width="%d" height="4" rx="2" fill="#fff" fill-opacity=".07"/>'):format(W)
    if times then
        local span = (times[#times] or dur) + .3
        local fill = W * (#times / total)
        local from = fill * math.min(1, math.max(0, at / span))
        local left = span - at
        if left > .05 then
            barSvg = barSvg .. ('<rect x="0" y="190" width="%.1f" height="4" rx="2" fill="url(#accentH)"><animate attributeName="width" from="%.1f" to="%.1f" begin="0s" dur="%.2fs" fill="freeze"/></rect>')
                :format(from, from, fill, left)
        else
            barSvg = barSvg .. ('<rect x="0" y="190" width="%.1f" height="4" rx="2" fill="url(#accentH)"/>'):format(fill)
        end
    end

    return card(svg(height, table.concat({
        header('CHECKING', true),
        txt(0, 136, 'Checking your account', 27, 600, '#f6f7f9'),
        txt(0, 164, ('Welcome, %s. One moment, you will be in the queue shortly.'):format(strong(esc(name))), 14, 400, '#8b8f97'),
        table.concat(num),
        txt(W, 164, 'KROK', 10.5, 700, '#7d828b', { anchor = 'end', spacing = 1.6 }),
        barSvg,
        table.concat(out),
    })))
end

function Card.Queue(entry, position, total, tick, list)
    local waited = os.time() - entry.joined
    local first = position == 1
    local tw = (W - 24) / 3
    local c, y = checks(312, list)
    local parts = {
        header(first and 'YOUR TURN' or 'IN QUEUE', true),
        txt(0, 136, first and 'You are next' or 'You are in the queue', 27, 600, '#f6f7f9'),
        txt(0, 164, first and 'Waiting for a free slot, you will be let in shortly.'
            or ('Welcome, %s. Thanks for your patience.'):format(strong(esc(entry.name))), 14, 400, '#8b8f97'),
        bigNumber(position, total, 'POSITION'),
        bar(190),
        tile(0, 214, tw, 'PRIORITY', entry.label or 'Standard'),
        tile(tw + 12, 214, tw, 'WAITING', ''),
        clockTicks(tw + 12 + 18, 214 + 49, waited, math.ceil((Config.RefreshMs or 5000) / 1000) + 2),
        tile((tw + 12) * 2, 214, tw, 'ONLINE', ('%d / %d'):format(GetNumPlayerIndices(), Util.MaxSlots())),
        c,
    }
    local tipSvg, height = tip(y + 10, math.floor(tick / 2))
    parts[#parts + 1] = tipSvg
    return card(svg(height, table.concat(parts)))
end

function Card.Joining(entry)
    return card(svg(210, table.concat({
        header('JOINING', false),
        txt(0, 136, 'Entering the city', 27, 600, '#f6f7f9'),
        txt(0, 164, ('Good luck, %s. The game is loading.'):format(strong(esc(entry.name))), 14, 400, '#8b8f97'),
        bar(190, true),
    })))
end

local ICONS = {
    discord = {
        'M18.84 12.25l1.72-1.71a5 5 0 0 0-7.07-7.07l-1.72 1.71',
        'M5.17 11.75l-1.71 1.71a5 5 0 0 0 7.07 7.07l1.71-1.71',
        'M8 2v3', 'M2 8h3', 'M16 19v3', 'M19 16h3',
    },
    license = {
        'M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z',
        'M12 8v4', 'M12 16h.01',
    },
    guild = {
        'M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2', 'M9 7a4 4 0 1 0 0 .01',
        'M19 8v6', 'M22 11h-6',
    },
    error = {
        'M21 12a9 9 0 1 1-2.64-6.36', 'M21 3v6h-6',
    },
    dev = {
        'M16 18l6-6-6-6', 'M8 6l-6 6 6 6', 'M14.5 4l-5 16',
    },
    blacklist = {
        'M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20z', 'M4.93 4.93l14.14 14.14',
    },
    whitelist = {
        'M5 11h14a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2z', 'M7 11V7a5 5 0 0 1 10 0v4', 'M12 15.5v2',
    },
    full = {
        'M12 6v6l4 2', 'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0z',
    },
    steam = {
        'M6 11h4', 'M8 9v4', 'M15 12h.01', 'M18 10h.01',
        'M17.32 5H6.68a4 4 0 0 0-3.98 3.59C2.6 9.42 2 14.46 2 16a3 3 0 0 0 3 3c1 0 1.5-.5 2-1l1.41-1.41A2 2 0 0 1 9.83 16h4.34a2 2 0 0 1 1.41.59L17 18c.5.5 1 1 2 1a3 3 0 0 0 3-3c0-1.55-.6-6.58-.69-7.26A4 4 0 0 0 17.32 5z',
    },
}

local function badgeIcon(kind)
    local cx, cy = 40, 142
    local p = phase(2.6)
    local bc = kind == 'dev' and '#f5b14a' or '#e5484d'
    local paths = {}
    for _, d in ipairs(ICONS[kind] or ICONS.license) do
        paths[#paths + 1] = ('<path d="%s"/>'):format(d)
    end
    return table.concat({
        ('<circle cx="%d" cy="%d" r="40" fill="none" stroke="#ffffff" stroke-opacity=".05"/>'):format(cx, cy),
        ('<circle cx="%d" cy="%d" r="34" fill="url(#orb)" stroke="url(#orbRing)" stroke-width="1.2"/>'):format(cx, cy),
        ('<g transform="translate(%s %s) scale(1.5)" fill="none" stroke="#f1f2f4" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">%s</g>'):format(cx - 18, cy - 18, table.concat(paths)),
        ('<circle cx="%d" cy="%d" r="12" fill="%s" fill-opacity=".3"><animate attributeName="r" values="11;17;11" dur="2.6s" begin="-%.2fs" repeatCount="indefinite"/><animate attributeName="fill-opacity" values=".35;0;.35" dur="2.6s" begin="-%.2fs" repeatCount="indefinite"/></circle>'):format(cx + 25, cy + 25, bc, p, p),
        ('<circle cx="%d" cy="%d" r="11" fill="%s" stroke="#1b1c20" stroke-width="3"/>'):format(cx + 25, cy + 25, bc),
        kind == 'dev'
            and ('<path d="M%s %s v5 l3 2" fill="none" stroke="#1b1c20" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>'):format(cx + 25, cy + 20)
            or ('<path d="M%s %s l6 6 M%s %s l-6 6" stroke="#fff" stroke-width="2" stroke-linecap="round"/>'):format(cx + 22, cy + 22, cx + 28, cy + 22),
    })
end

local DENIED = {
    discord = {
        pill = 'NO DISCORD', title = 'Link your Discord',
        text = 'you need Discord linked with FiveM to join.',
        steps = { 'Open Discord and sign in', 'Restart FiveM, it links by itself', 'Connect again' },
    },
    license = {
        pill = 'ACCOUNT ERROR', title = 'Account could not be verified',
        text = 'we could not find your Rockstar license.',
        steps = { 'Restart FiveM', 'Check your Rockstar sign-in', 'Connect again' },
    },
    dev = {
        pill = 'DEV TIME', title = 'DEV TIME in progress',
        text = 'we are working on the server. Only the team can join now.',
        steps = { 'Watch announcements on our Discord', 'Connect again once the server opens' },
    },
    blacklist = {
        pill = 'BLOCKED', title = 'Access blocked',
        text = 'your access to this server is blocked.',
        steps = { 'If this is a mistake, open a ticket on our Discord' },
    },
    whitelist = {
        pill = 'WHITELIST ONLY', title = 'Whitelisted players only',
        text = 'only whitelisted players can join right now.',
        steps = { 'Join our Discord (button below)', 'Get whitelisted as described on Discord', 'Connect again' },
    },
    guild = {
        pill = 'NOT IN DISCORD', title = 'You are not on our Discord',
        text = 'only members of our Discord can join.',
        steps = { 'Join our Discord (button below)', 'Wait a few seconds for it to load', 'Connect again' },
    },
    error = {
        pill = 'ERROR', title = 'Verification failed',
        text = 'Discord is not responding. Please try again shortly.',
        steps = { 'Wait a few seconds', 'Connect again' },
    },
    full = {
        pill = 'QUEUE FULL', title = 'The queue is full',
        text = 'too many people are waiting. Try again shortly.',
        steps = { 'Wait a few minutes', 'Connect again' },
    },
    steam = {
        pill = 'NO STEAM', title = 'Start Steam',
        text = 'Steam must be running to join.',
        steps = { 'Start Steam and sign in', 'Restart FiveM', 'Connect again' },
    },
}

function Card.Denied(name, kind)
    local d = DENIED[kind] or DENIED.license
    local parts = {
        header(d.pill, false),
        badgeIcon(kind),
        txt(102, 136, esc(d.title), 26, 600, '#f6f7f9'),
        txt(102, 162, ('Hi %s, %s'):format(strong(esc(name)), esc(d.text)), 14, 400, '#8b8f97'),
    }
    local y = 206
    local note = kind == 'dev' and Mode and Mode.Note and Mode.Note()
    if note then
        parts[#parts + 1] = ('<rect x="0" y="%d" width="%d" height="48" rx="12" fill="#f5b14a" fill-opacity=".07" stroke="#f5b14a" stroke-opacity=".22"/>'):format(y - 6, W)
        parts[#parts + 1] = ('<rect x="0" y="%d" width="3" height="48" rx="1.5" fill="#f5b14a"/>'):format(y - 6)
        parts[#parts + 1] = txt(20, y + 23, esc(note), 14, 500, '#f3e2c4')
        y = y + 62
    end
    parts[#parts + 1] = ('<rect x="0" y="%d" width="%d" height="1" fill="url(#fade)"/>'):format(y, W)
    parts[#parts + 1] = txt(0, y + 32, 'WHAT NEXT', 10.5, 700, '#7d828b', { spacing = 1.6 })
    y = y + 56
    for i, step in ipairs(d.steps) do
        parts[#parts + 1] = ('<circle cx="11" cy="%d" r="11" fill="#ffffff" fill-opacity=".08" stroke="#ffffff" stroke-opacity=".14"/>'):format(y)
        parts[#parts + 1] = txt(11, y + 4.5, tostring(i), 12, 700, '#eceef1', { anchor = 'middle' })
        parts[#parts + 1] = txt(34, y + 5, esc(step), 14, 500, '#e4e6ea')
        y = y + 34
    end
    return card(svg(y - 8, table.concat(parts)), d.title)
end
