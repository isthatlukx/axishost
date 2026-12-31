Config = {}

Config.ServerName = GetConvar('axis_name', 'FiveM Server')   -- set in the panel
Config.Tagline    = ''
Config.Logo       = 'media/logo.png'
Config.Accent     = '#e8e9ec'
Config.Links      = { Discord = nil, Rules = nil }   -- optional buttons

Config.MaxSlots       = nil     -- nil = sv_maxclients
Config.MinCheckTime   = 5000
Config.RefreshMs      = 5000
Config.LoadingTimeout = 240
Config.MaxQueue       = 50
Config.StartDelay     = 2
Config.DisableHardcap = true

Config.Require = { Discord = false, Steam = false }   -- allow list bere i CFX ID

-- optional Discord bot (read only). Leave empty, or set convar axis_queue_token. Never commit a token.
Config.Bot = { Token = '', Guild = '' }
Config.RequireGuild = false
Config.DiscordName  = false

Config.Blacklist = { Roles = {} }
Config.Dev = { Message = 'We are working on new things, see you soon.', Roles = {}, Players = {} }
Config.Whitelist = { Roles = {} }
Config.Webhooks = { Join = '', Leave = '' }
Config.Roles = {}

Config.Admin = { Points = 10000, Label = 'Admin', Ace = { 'command', 'queue.admin' }, EsxGroups = {}, Roles = {} }
Config.Reconnect = { Enabled = true, Minutes = 5, Points = 5000, Label = 'Reconnect' }
Config.Default = { points = 0, label = 'Standard' }

Config.Tips = {
    'Read the server rules before you head into the city.',
    'Respect the roleplay of others.',
}
