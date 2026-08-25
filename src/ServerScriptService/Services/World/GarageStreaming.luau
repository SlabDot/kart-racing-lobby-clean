--!strict
--@title: GarageStreaming
--[[@description:
	Keeps the garage showroom replicated while a player is in the Garage zone. Server-side because
	both streaming APIs are: a LocalScript's Player.ReplicationFocus write is local-only and
	RequestStreamAroundAsync errors outright, so the client's attempt at this was a silent no-op.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Zones = require(game:GetService("ReplicatedStorage").Scripts.Zones)
local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local GarageStreaming = {}

local focusPart: BasePart? = nil
local held: { [Player]: BasePart } = {}

-- Same resolution the client's GarageShowroom.garageAnchor uses.
local function resolveAnchor(): BasePart?
	if focusPart and focusPart.Parent then
		return focusPart
	end
	local garage = Workspace:FindFirstChild("Garage", true)
	local podium = garage and garage:FindFirstChild("Podium")
	if not podium then
		return nil
	end
	local center = podium:FindFirstChild("Podium Legendary") or podium:FindFirstChildWhichIsA("Model")
	focusPart = center and center:FindFirstChildWhichIsA("BasePart", true) or nil
	return focusPart
end

-- AddReplicationFocus, not the ReplicationFocus property: the property is a single slot, so pointing
-- it at the garage would move the streaming centre off the character -- who is still standing in the
-- lobby 2000 studs away, and would have the ground stream out from under them.
local function release(player: Player)
	local part = held[player]
	if not part then
		return
	end
	held[player] = nil
	pcall(function()
		player:RemoveReplicationFocus(part)
	end)
end

local function acquire(player: Player)
	if held[player] then
		return
	end
	local anchor = resolveAnchor()
	if not anchor then
		warn("[GarageStreaming] no Garage.Podium anchor in Workspace; showroom will stream on distance only")
		return
	end
	held[player] = anchor
	-- Prefetch first so the room is there when the client's fade lifts; the focus then holds it,
	-- since a one-shot request expires and lets the podium stream back out from under the karts.
	-- Timed because this is the one server-side wait the player actually feels, and when the garage
	-- opens slow this number is the difference between "the server was slow" and "the client stalled".
	task.spawn(function()
		local t0 = os.clock()
		local ok, err = pcall(function()
			player:RequestStreamAroundAsync(anchor.Position, 6)
		end)
		local ms = (os.clock() - t0) * 1000
		if ok then
			Log.print(`[GarageStreaming] prefetch for {player.Name} took {math.floor(ms)}ms`)
		else
			warn(`[GarageStreaming] prefetch for {player.Name} failed after {math.floor(ms)}ms: {err}`)
		end
	end)
	local ok, err = pcall(function()
		player:AddReplicationFocus(anchor)
	end)
	if not ok then
		held[player] = nil
		warn(`[GarageStreaming] AddReplicationFocus unavailable ({err}); prefetch only`)
	end
end

-- The podiums must be authored Persistent (set in Studio, saved with the place): they then arrive as
-- one complete unit before PersistentLoaded and never stream out, so the garage can't open onto a
-- half-replicated ring. NOT set here at runtime on purpose — a scripted ModelStreamingMode write is
-- known to stick on the server while clients keep seeing Default, which would look fixed and not be.
-- Audit only, loudly, since the failure it guards against is invisible until a player hits it.
--
-- The ring's LIGHTS carry the same rule as the podiums they light. They were Default, so they streamed
-- out under memory pressure while the Persistent stands beside them stayed — the garage then opened on
-- lit-from-nowhere podiums and KartShowcase warned "the stand lights stay unlit". Half a ring that
-- cannot leave is worse than none of it.
local PERSISTENT_GROUPS = { "Podium", "Led Lights" }

local function auditGroup(garage: Instance, name: string)
	local folder = garage:FindFirstChild(name)
	if not folder then
		return
	end
	local total, persistent = 0, 0
	for _, m in folder:GetChildren() do
		if m:IsA("Model") then
			total += 1
			if m.ModelStreamingMode == Enum.ModelStreamingMode.Persistent then
				persistent += 1
			else
				warn(`[GarageStreaming] {name}.{m.Name} is {m.ModelStreamingMode.Name}, not Persistent — set it in Studio and save the place`)
			end
		end
	end
	if total > 0 then
		Log.print(`[GarageStreaming] {persistent}/{total} {name} Persistent`)
	end
end

local function auditPodiums()
	local garage = Workspace:FindFirstChild("Garage", true)
	if not (garage and garage:FindFirstChild("Podium")) then
		warn("[GarageStreaming] no Workspace.Garage.Podium — the garage cannot open")
		return
	end
	for _, name in PERSISTENT_GROUPS do
		auditGroup(garage, name)
	end
end

-- Keyed off the InGarage flag rather than the Garage zone: opening the garage from training keeps the
-- player in the Training zone (it outranks Garage), and the showroom is ~1800 studs away, so a
-- zone-driven pin would never fire there and the room would stream in only as far as its Persistent
-- podiums. AddReplicationFocus is additive, so the player's own surroundings stay loaded either way.
function GarageStreaming:Start()
	auditPodiums()
	local function watch(player: Player)
		PlayerConns.track(player, player:GetAttributeChangedSignal(Zones.GARAGE_ATTR):Connect(function()
			if player:GetAttribute(Zones.GARAGE_ATTR) == true then
				acquire(player)
			else
				release(player)
			end
		end))
	end
	Players.PlayerAdded:Connect(watch)
	for _, p in Players:GetPlayers() do
		watch(p)
	end
	Players.PlayerRemoving:Connect(function(player)
		held[player] = nil
	end)
end

return GarageStreaming
