-- menu only for admins (panel -> Access)
RegisterNetEvent('axis_tx:ask', function()
    local src = source
    if IsPlayerAceAllowed(src, 'axis.tx') then TriggerClientEvent('axis_tx:open', src) end
end)
