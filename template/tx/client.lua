local open, typing = false, nil
local sel = 1
local noclip, god = false, false
local speed = 1.0

local items = {
    { id = 'mode',   icon = 'move',  label = 'Player Mode', opts = { 'NoClip', 'God Mode', 'Normal' }, i = 1 },
    { id = 'coords', icon = 'pin',   label = 'TP na coords' },
    { id = 'way',    icon = 'flag',  label = 'TP na waypoint' },
    { id = 'copy',   icon = 'copy',  label = 'Zkopírovat souřadnice' },
    { id = 'veh',    icon = 'car',   label = 'Vozidlo', opts = { 'Spawn', 'Opravit', 'Smazat' }, i = 1 },
    { id = 'heal',   icon = 'heart', label = 'Heal' },
    { id = 'revive', icon = 'plus',  label = 'Revive' },
    { id = 'area',   icon = 'area',  label = 'Obnovit okolí' },
}

local function ui(msg) SendNUIMessage(msg) end
local function toast(text) ui({ type = 'toast', text = text }) end

local function render()
    local list = {}
    for n, it in ipairs(items) do
        list[n] = { icon = it.icon, label = it.label, value = it.opts and it.opts[it.i] or nil }
    end
    ui({ type = 'menu', open = open, items = list, sel = sel, noclip = noclip, god = god })
end

-- NoClip jako v txAdminu: volna kamera na mysi, postava leti s ni
-- WASD pohyb, Q nahoru, E dolu, Shift rychle, Alt pomalu, kolecko rychlost
local cam, camPos, camRot, target

local function stopNoclip()
    local ent = target
    RenderScriptCams(false, false, 0, true, true)
    DestroyCam(cam, false)
    cam = nil
    if not DoesEntityExist(ent) then return end
    FreezeEntityPosition(ent, false)
    SetEntityCollision(ent, true, true)
    SetEntityVisible(ent, true, false)
    SetEntityVisible(PlayerPedId(), true, false)
    SetEntityVelocity(ent, 0.0, 0.0, 0.0)
    -- po vypnuti ve vzduchu nezemrit padem
    CreateThread(function()
        SetEntityInvincible(ent, true)
        local t = GetGameTimer() + 8000
        Wait(500)
        while not noclip and GetGameTimer() < t and (IsEntityInAir(ent) or IsPedRagdoll(PlayerPedId())) do Wait(100) end
        Wait(500)
        if not noclip then SetEntityInvincible(ent, god) end
    end)
end

local function setNoclip(on)
    if on == noclip then return end
    noclip = on
    if not on then return stopNoclip() end
    local ped = PlayerPedId()
    target = IsPedInAnyVehicle(ped, false) and GetVehiclePedIsIn(ped, false) or ped
    local rot = GetGameplayCamRot(2)
    camPos = GetEntityCoords(target) + vector3(0.0, 0.0, 0.6)
    camRot = vector3(rot.x, 0.0, rot.z)
    cam = CreateCam('DEFAULT_SCRIPTED_CAMERA', true)
    SetCamFov(cam, GetGameplayCamFov())
    SetCamCoord(cam, camPos.x, camPos.y, camPos.z)
    SetCamRot(cam, camRot.x, 0.0, camRot.z, 2)
    RenderScriptCams(true, false, 0, true, true)
    FreezeEntityPosition(target, true)
    SetEntityCollision(target, false, false)
    SetEntityVisible(target, false, false)
    SetEntityVisible(ped, false, false)
    SetEntityInvincible(target, true)
end

local function noclipFrame()
    DisableAllControlActions(0)
    -- ESC (pauza), chat a mluveni zustavaji
    for _, k in ipairs({ 199, 200, 245, 249 }) do EnableControlAction(0, k, true) end
    if IsPauseMenuActive() then return end

    if IsDisabledControlJustPressed(0, 15) then speed = math.min(speed * 1.35, 12.0) end
    if IsDisabledControlJustPressed(0, 14) then speed = math.max(speed / 1.35, 0.1) end

    if not typing then
        local lookX, lookY = GetDisabledControlNormal(0, 1), GetDisabledControlNormal(0, 2)
        local rx = math.max(-89.0, math.min(89.0, camRot.x - lookY * 8.0))
        camRot = vector3(rx, 0.0, (camRot.z - lookX * 8.0) % 360.0)
    end

    local rz, rx = math.rad(camRot.z), math.rad(camRot.x)
    local fwd = vector3(-math.sin(rz) * math.cos(rx), math.cos(rz) * math.cos(rx), math.sin(rx))
    local right = vector3(math.cos(rz), math.sin(rz), 0.0)
    local up = 0.0
    if IsDisabledControlPressed(0, 44) then up = up + 1.0 end   -- Q
    if IsDisabledControlPressed(0, 38) then up = up - 1.0 end   -- E
    local move = fwd * -GetDisabledControlNormal(0, 31) + right * GetDisabledControlNormal(0, 30) + vector3(0.0, 0.0, up)
    local mult = IsDisabledControlPressed(0, 21) and 5.0 or (IsDisabledControlPressed(0, 19) and 0.2 or 1.0)
    camPos = camPos + move * (speed * mult * GetFrameTime() * 25.0)

    SetCamCoord(cam, camPos.x, camPos.y, camPos.z)
    SetCamRot(cam, camRot.x, 0.0, camRot.z, 2)
    SetEntityCoordsNoOffset(target, camPos.x, camPos.y, camPos.z - 0.6, false, false, false)
    SetEntityHeading(target, camRot.z)
end

local function setGod(on)
    god = on
    SetPlayerInvincible(PlayerId(), on)
    SetEntityInvincible(PlayerPedId(), on)
end

local function teleport(x, y, z)
    local ped = PlayerPedId()
    local ent = IsPedInAnyVehicle(ped, false) and GetVehiclePedIsIn(ped, false) or ped
    DoScreenFadeOut(200)
    Wait(220)
    FreezeEntityPosition(ent, true)
    if z then
        SetEntityCoordsNoOffset(ent, x, y, z, false, false, false)
    else
        -- hledani zeme pod waypointem
        for h = 0.0, 1000.0, 50.0 do
            SetEntityCoordsNoOffset(ent, x, y, h, false, false, false)
            RequestCollisionAtCoord(x, y, h)
            Wait(60)
            local found, gz = GetGroundZFor_3dCoord(x, y, h, false)
            if found then
                SetEntityCoordsNoOffset(ent, x, y, gz + 1.0, false, false, false)
                break
            end
        end
    end
    local t = GetGameTimer() + 2000
    while not HasCollisionLoadedAroundEntity(ent) and GetGameTimer() < t do Wait(0) end
    FreezeEntityPosition(ent, noclip)
    if noclip then camPos = GetEntityCoords(ent) + vector3(0.0, 0.0, 0.6) end
    DoScreenFadeIn(250)
end

local function ask(kind, title, placeholder)
    typing = kind
    SetNuiFocus(true, false)
    ui({ type = 'input', title = title, placeholder = placeholder })
end

local function spawnVehicle(name)
    local model = joaat(name)
    if not IsModelInCdimage(model) or not IsModelAVehicle(model) then return toast('Takové auto neexistuje: ' .. name) end
    RequestModel(model)
    local t = GetGameTimer() + 8000
    while not HasModelLoaded(model) and GetGameTimer() < t do Wait(0) end
    if not HasModelLoaded(model) then return toast('Model se nenačetl') end
    local ped = PlayerPedId()
    local old = GetVehiclePedIsIn(ped, false)
    local c, h = GetEntityCoords(ped), GetEntityHeading(ped)
    if old ~= 0 then SetEntityAsMissionEntity(old, true, true) DeleteVehicle(old) end
    local veh = CreateVehicle(model, c.x, c.y, c.z, h, true, false)
    SetPedIntoVehicle(ped, veh, -1)
    SetVehicleEngineOn(veh, true, true, false)
    SetModelAsNoLongerNeeded(model)
    toast('Spawnuto: ' .. name)
end

local actions = {
    mode = function(it)
        local m = it.opts[it.i]
        if m == 'NoClip' then setNoclip(not noclip) toast(noclip and 'NoClip: WASD, Q nahoru, E dolů, Shift, kolečko = rychlost' or 'NoClip vypnutý')
        elseif m == 'God Mode' then setGod(not god) toast(god and 'God Mode zapnutý' or 'God Mode vypnutý')
        else setNoclip(false) setGod(false) toast('Normální režim') end
    end,
    coords = function() ask('coords', 'Souřadnice', 'x, y, z  nebo  vector3(...)') end,
    way = function()
        local blip = GetFirstBlipInfoId(8)
        if not DoesBlipExist(blip) then return toast('Nejdřív si dej waypoint na mapě') end
        local c = GetBlipInfoIdCoord(blip)
        teleport(c.x, c.y)
        toast('Teleportováno na waypoint')
    end,
    copy = function()
        local ped = PlayerPedId()
        local c = GetEntityCoords(ped)
        local text = ('vector4(%.2f, %.2f, %.2f, %.2f)'):format(c.x, c.y, c.z, GetEntityHeading(ped))
        ui({ type = 'copy', text = text })
        toast('Zkopírováno: ' .. text)
    end,
    veh = function(it)
        local m = it.opts[it.i]
        if m == 'Spawn' then return ask('veh', 'Spawn vozidla', 'např. sultan') end
        local ped = PlayerPedId()
        local veh = GetVehiclePedIsIn(ped, false)
        if veh == 0 then veh = GetClosestVehicle(GetEntityCoords(ped), 6.0, 0, 71) end
        if veh == 0 then return toast('Žádné auto poblíž') end
        if m == 'Opravit' then
            SetVehicleFixed(veh) SetVehicleDirtLevel(veh, 0.0) toast('Auto opraveno')
        else
            SetEntityAsMissionEntity(veh, true, true) DeleteVehicle(veh) toast('Auto smazáno')
        end
    end,
    heal = function()
        local ped = PlayerPedId()
        SetEntityHealth(ped, GetEntityMaxHealth(ped))
        SetPedArmour(ped, 100)
        ClearPedBloodDamage(ped)
        TriggerEvent('esx_status:set', 'hunger', 1000000)
        TriggerEvent('esx_status:set', 'thirst', 1000000)
        toast('Vyléčeno')
    end,
    revive = function()
        local ped = PlayerPedId()
        local c = GetEntityCoords(ped)
        NetworkResurrectLocalPlayer(c.x, c.y, c.z, GetEntityHeading(ped), true, false)
        ped = PlayerPedId()
        ClearPedTasksImmediately(ped)
        ClearPedBloodDamage(ped)
        SetEntityHealth(ped, GetEntityMaxHealth(ped))
        AnimpostfxStopAll()
        TriggerEvent('esx_ambulancejob:revive')
        toast('Oživeno')
    end,
    area = function()
        local c = GetEntityCoords(PlayerPedId())
        ClearArea(c.x, c.y, c.z, 100.0, true, false, false, false)
        ClearAreaOfProjectiles(c.x, c.y, c.z, 100.0, false)
        StopFireInRange(c.x, c.y, c.z, 100.0)
        toast('Okolí obnoveno (100 m)')
    end,
}

RegisterNUICallback('input', function(data, cb)
    cb('ok')
    local kind = typing
    typing = nil
    SetNuiFocus(false, false)
    local value = data.value
    if not value or value == '' then return end
    CreateThread(function()
        if kind == 'veh' then
            spawnVehicle((value:gsub('%s', '')))
        elseif kind == 'coords' then
            local clean = value:gsub('vector%d', '')
            local n = {}
            for v in clean:gmatch('-?%d+%.?%d*') do n[#n + 1] = tonumber(v) end
            if #n < 3 then return toast('Zadej x, y, z') end
            teleport(n[1] + 0.0, n[2] + 0.0, n[3] + 0.0)
            toast('Teleportováno')
        end
    end)
end)

local function toggle()
    open = not open
    render()
    if not open then return end
    CreateThread(function()
        local held = 0
        while open do
            Wait(0)
            for _, k in ipairs({ 27, 172, 173, 174, 175, 176, 177, 191, 200, 201 }) do DisableControlAction(0, k, true) end
            if not typing and not IsPauseMenuActive() then
                local function pressed(k)
                    if IsDisabledControlJustPressed(0, k) then held = GetGameTimer() + 350 return true end
                    if IsDisabledControlPressed(0, k) and GetGameTimer() > held then held = GetGameTimer() + 110 return true end
                    return false
                end
                local it = items[sel]
                if pressed(172) then sel = sel > 1 and sel - 1 or #items render()
                elseif pressed(173) then sel = sel < #items and sel + 1 or 1 render()
                elseif it.opts and pressed(174) then it.i = it.i > 1 and it.i - 1 or #it.opts render()
                elseif it.opts and pressed(175) then it.i = it.i < #it.opts and it.i + 1 or 1 render()
                elseif IsDisabledControlJustPressed(0, 191) then actions[it.id](it) render()
                elseif IsDisabledControlJustPressed(0, 177) then open = false render()
                end
            end
        end
    end)
end

RegisterNetEvent('axis_tx:open', toggle)
RegisterCommand('tx', function() TriggerServerEvent('axis_tx:ask') end, false)

CreateThread(function()
    while true do
        if not noclip and not god then
            Wait(300)
        else
            Wait(0)
            if god then
                SetPlayerInvincible(PlayerId(), true)
                SetEntityInvincible(PlayerPedId(), true)
            end
            if noclip then noclipFrame() end
        end
    end
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    if noclip then setNoclip(false) end
    if god then setGod(false) end
    SetNuiFocus(false, false)
end)
