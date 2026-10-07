--!strict
--@title: KartHealthCommands
--[[@description:
	/kh: drive kart HP by hand for testing -- the switch, HP, hits, wrecks, rolls. Handlers, not a service;
	AdminCommands forwards here because its main chunk is at Luau's local ceiling.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Reply = require(script.Parent.AdminReply)
local Import = require(script:FindFirstAncestor("Services").Import)
local print, warn = Reply.print, Reply.warn
local tag, resolveTarget = Reply.tag, Reply.resolveTarget

local KartHealthCommands = {}

local USAGE = string.format(
	"/kh [on|off] · /kh anywhere [on|off] · /kh <hp n|hit dmg|heal|wreck|roll [1-%d]> [player|all]",
	#Config.RollVariants)

local function rollNames(): string
	local names: { string } = {}
	for i, variant in Config.RollVariants do
		table.insert(names, string.format("%d %s", i, variant.name))
	end
	return table.concat(names, " · ")
end

-- `all` is every kart on the caller's layer, bots and dummies included.
local function targets(player: Player, who: string?): { Model }
	local out: { Model } = {}
	if who and string.lower(who) == "all" then
		local own = MatchScene.findByOwner(player.UserId)
		local layer = if own then MatchLayer.kartLayer(own) else MatchLayer.viewLayer(player)
		for _, kart in MatchScene.eachKart() do
			if MatchLayer.kartLayer(kart) == layer then
				table.insert(out, kart)
			end
		end
		return out
	end
	local target = resolveTarget(player, who)
	local kart = target and MatchScene.findByOwner(target.UserId)
	if kart then
		table.insert(out, kart)
	end
	return out
end

function KartHealthCommands.kh(_deps: any, player: Player, args: { string })
	local Service = Import("KartHealthService")
	local sub = string.lower(args[1] or "status")

	if sub == "status" then
		local own = MatchScene.findByOwner(player.UserId)
		local hp = if own then Service.hpOf(own) else nil
		print(string.format("%s /kh system %s, counts %s · your kart: %s\nrolls: %s\n%s", tag(player),
			if Config.enabled() then "ON" else "OFF",
			if workspace:GetAttribute(Config.AnywhereAttr) == true then "everywhere" else "in races only",
			if not own then "none" elseif own:GetAttribute(Config.ActiveAttr) == true
				then string.format("%d HP", math.ceil(hp or Config.MaxHP)) else "HP not active here",
			rollNames(), USAGE))
		return
	end

	if sub == "on" or sub == "off" then
		workspace:SetAttribute(Config.Attr, sub == "on")
		print(string.format("%s /kh system %s", tag(player), string.upper(sub)))
		return
	end

	if sub == "anywhere" then
		local on = string.lower(args[2] or "on") ~= "off"
		workspace:SetAttribute(Config.AnywhereAttr, on)
		print(string.format("%s /kh anywhere %s: HP counts %s", tag(player), if on then "on" else "off",
			if on then "in the lobby and training too" else "in races only"))
		return
	end

	local number = tonumber(args[2])
	local needsAmount = sub == "hp" or sub == "hit"
	if needsAmount and not number then
		warn(string.format("%s %s", tag(player), USAGE))
		return
	end
	local variant: number? = nil
	if sub == "roll" and number then
		variant = math.floor(number)
		if variant < 1 or variant > #Config.RollVariants then
			warn(string.format("%s /kh roll pick 1-%d: %s", tag(player), #Config.RollVariants, rollNames()))
			return
		end
	end
	if not Config.enabled() then
		warn(string.format("%s /kh the system is OFF, /kh on first", tag(player)))
		return
	end
	local who = if needsAmount or variant then args[3] else args[2]
	local karts = targets(player, who)
	if #karts == 0 then
		warn(string.format("%s /kh no kart for %s", tag(player), tostring(who or player.Name)))
		return
	end

	local inactive = 0
	for _, kart in karts do
		if kart:GetAttribute(Config.ActiveAttr) ~= true then
			inactive += 1
		end
		if sub == "hp" then
			Service.setHP(kart, number :: number)
		elseif sub == "heal" then
			Service.setHP(kart, Config.MaxHP)
		elseif sub == "hit" then
			Service.hit(kart, number :: number, nil)
		elseif sub == "wreck" then
			Service.wreck(kart)
		elseif sub == "roll" then
			Service.roll(kart, variant)
		else
			warn(string.format("%s %s", tag(player), USAGE))
			return
		end
	end
	local what = if sub == "roll"
		then string.format("roll %s", if variant then Config.RollVariants[variant].name else "(random)")
		else table.concat(args, " ")
	print(string.format("%s /kh %s -> %d kart(s)%s", tag(player), what, #karts,
		if inactive > 0 then string.format(" · %d not in a race: no HP bar or regen there, try /kh anywhere", inactive) else ""))
end

return KartHealthCommands
