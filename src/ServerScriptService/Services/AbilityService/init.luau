--!strict
--@title: AbilityService
--[[@description:
	Server-side ability validation and cooldown gate.

	Pipeline:
	  client fires AbilityActivateRequest(abilityId) (vanilla RemoteEvent)
	    -> AbilityService validates ownership + equip + cooldown
	    -> on success: AbilityActivateResult(success=true) to driver,
	                   AbilityActivated multicast to all clients
	    -> on failure: AbilityActivateResult(success=false, reason)

	The driver client applies the ability effect to its own kart state
	(driver-authoritative simulation). Spectator clients listen on
	AbilityActivated to play one-shot VFX for the activator.

	Uses vanilla RemoteEvents under ReplicatedStorage.Events rather
	than Zap. The earlier Zap-routed implementation depended on
	regenerated codegen which is fragile — same lesson the kart-pose
	sync hit. Vanilla remotes need no codegen step.
]]

local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DataService = require(ServerScriptService.Services.DataService)
local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local KartAnim = require(ReplicatedStorage.Shared.Kart.KartAnim)

local AbilityService = {}

local cooldowns: { [Player]: { [string]: number } } = {}

-- Per-player throttle on the cosmetic animation relay (anti-spam). Abilities are
-- cooldown-gated server-side anyway, so legitimate traffic is ~1 per several
-- seconds; this only caps a client spamming the relay directly.
local ANIM_RELAY_MIN_INTERVAL = 0.15
local animRelayLast: { [Player]: number } = {}

local function ensureEventsFolder(): Folder
	local folder = ReplicatedStorage:FindFirstChild("Events")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "Events"
		folder.Parent = ReplicatedStorage
	end
	return folder :: Folder
end

local function ensureRemote(name: string): RemoteEvent
	local folder = ensureEventsFolder()
	local r = folder:FindFirstChild(name)
	if r and r:IsA("RemoteEvent") then return r end
	local fresh = Instance.new("RemoteEvent")
	fresh.Name = name
	fresh.Parent = folder
	return fresh
end

local function getCooldown(player: Player, id: string): number
	local pc = cooldowns[player]
	if not pc then return 0 end
	return pc[id] or 0
end

local function setCooldown(player: Player, id: string, untilTime: number)
	local pc = cooldowns[player]
	if not pc then
		pc = {}
		cooldowns[player] = pc
	end
	pc[id] = untilTime
end

-- Public: server-side dispatcher. Used by the AbilityActivateRequest
-- handler and by admin debug commands.
function AbilityService.tryActivate(player: Player, abilityId: string): (boolean, string?, number)
	if not DataService:GetProfile(player) then
		return false, "no-profile", 0
	end
	local cfg = AbilityConfigs.get(abilityId)
	if not cfg then
		return false, "unknown-ability", 0
	end
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" or not table.find(owned, abilityId) then
		return false, "not-owned", 0
	end
	local equipped = DataService:Get(player, "EquippedAbility")
	if equipped ~= abilityId then
		return false, "not-equipped", 0
	end
	local now = os.clock()
	local cdUntil = getCooldown(player, abilityId)
	if cdUntil > now then
		return false, "cooldown", cdUntil - now
	end
	-- Per-ability activation gate (e.g. Magnetizer needs a target in
	-- front). Runs BEFORE we set cooldown so a no-op cast isn't
	-- punished by an unnecessary lockout.
	if cfg.CanActivate then
		local ok, reason = cfg.CanActivate(player.UserId)
		if not ok then
			return false, reason or "no-target", 0
		end
	end
	setCooldown(player, abilityId, now + cfg.Cooldown)
	local activatedRemote = ensureRemote("AbilityActivated")
	activatedRemote:FireAllClients(player.UserId, abilityId)
	if cfg.OnServerActivated then
		local ok, err = pcall(cfg.OnServerActivated, player.UserId)
		if not ok then
			warn(string.format("[AbilityService] OnServerActivated for %s errored: %s", abilityId, tostring(err)))
		end
	end
	return true, nil, cfg.Cooldown
end

function AbilityService:Init()
end

function AbilityService:Start()
	local requestRemote = ensureRemote("AbilityActivateRequest")
	local resultRemote = ensureRemote("AbilityActivateResult")
	ensureRemote("AbilityActivated")
	local devEquip = ensureRemote("AbilityDevSetEquipped")

	requestRemote.OnServerEvent:Connect(function(player, abilityId)
		if type(abilityId) ~= "string" or #abilityId == 0 then
			resultRemote:FireClient(player, false, "", "BadId", 0)
			return
		end
		local ok, reason, cdRemain = AbilityService.tryActivate(player, abilityId)
		resultRemote:FireClient(player,
			ok,
			if ok then abilityId else "",
			if ok then "Ok" else (reason or "Failed"),
			cdRemain or 0)
	end)

	-- Dev-mode equip endpoint. The HUD's dev panel uses this to swap
	-- the player's EquippedAbility without going through the chat-based
	-- admin commands. Auto-grants the ability if the player doesn't own
	-- it yet so a fresh profile can try every ability immediately.
	-- Gated by workspace.AbilityDevMode (defaults to true while we're
	-- prototyping the roster); flip the attribute off to disable.
	if workspace:GetAttribute("AbilityDevMode") == nil then
		workspace:SetAttribute("AbilityDevMode", true)
	end
	devEquip.OnServerEvent:Connect(function(player, abilityId)
		if workspace:GetAttribute("AbilityDevMode") ~= true then return end
		if type(abilityId) ~= "string" or not AbilityConfigs.exists(abilityId) then return end
		if not DataService:GetProfile(player) then return end
		local owned = DataService:Get(player, "OwnedAbilities")
		if type(owned) ~= "table" then owned = {} end
		if not table.find(owned, abilityId) then
			local copy = table.clone(owned)
			table.insert(copy, abilityId)
			DataService:Set(player, "OwnedAbilities", copy)
		end
		DataService:Set(player, "EquippedAbility", abilityId)
	end)

	-- KartAnimRelay: the driver relays a one-shot cosmetic ability animation
	-- (drift-nitro spin, jump trick-flip, balloon tilt) it staged via
	-- KartAnim.stage. We clamp it and rebroadcast to everyone ELSE, whose
	-- RemoteKartView stamps it onto their synthetic kart state so the
	-- already-attached ChassisTilt plays the identical animation. Cosmetic only:
	-- owner-trusted (clamped) + lightly throttled, never touches gameplay state.
	local animRelay = ensureRemote("KartAnimRelay")
	animRelay.OnServerEvent:Connect(function(player, anim)
		local now = os.clock()
		local last = animRelayLast[player]
		if last and now - last < ANIM_RELAY_MIN_INTERVAL then return end
		local clean = KartAnim.sanitize(anim)
		if not clean then return end
		animRelayLast[player] = now
		local ownerId = player.UserId
		for _, other in Players:GetPlayers() do
			if other ~= player then
				animRelay:FireClient(other, ownerId, clean)
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		cooldowns[player] = nil
		animRelayLast[player] = nil
	end)
end

return AbilityService
