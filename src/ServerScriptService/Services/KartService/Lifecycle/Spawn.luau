--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: Lifecycle
--[[
	Build, spawn, mount and destroy kart instances.

	Sync model: client-authoritative, anchored rigid-body assembly.
	  * Body is the ONLY anchored part in the kart. Massless = true,
	    CanCollide = false. Every other BasePart in the model is
	    unanchored and joined to Body with a WeldConstraint, so the whole
	    kart moves as one rigid assembly driven by Body.CFrame.
	  * Why single-anchor: anchored parts replicate as independent CFrame
	    property updates. Multiple anchored parts can arrive on a peer at
	    slightly different ages, and the receiver's PivotTo translates
	    uniformly so it can't restore lost relative offsets — the model
	    visibly fell apart on the driver's own machine, worst going
	    backwards. With only Body anchored, replication is one CFrame and
	    the constraint solver on every machine carries the welded parts.
	  * The driver's OwnKartView runs the Tick integrator and PivotTo's
	    the kart locally each render. It also fires KartPoseUpdate to the
	    server (vanilla UnreliableRemoteEvent at ReplicatedStorage.Events).
	    The server applies the pose to body.CFrame, and that single
	    anchored CFrame replicates to every peer; their RemoteKartView
	    reads it and lerps for smoothness.
	  * Driver character: HRP is unanchored and Weld'd to the seat (also
	    unanchored, welded to Body). Body anchored → seat follows → HRP
	    follows, on server and all clients, so the rider stays glued to
	    the kart everywhere without per-frame HRP.CFrame writes.
	  * Unstuck: server writes Body.CFrame directly, bumps an UnstuckTick
	    attribute, and the driver's OwnKartView rebootstraps its predicted
	    state from the live Body.

	Server keeps a minimal KartInstance per kart: model + parts + stats +
	last-known state (read from Body lazily for unstuck). No input buffer,
	no clock, no inactivity latch, no snapshot bookkeeping.
]]

local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local KartValidator = require(Kart:WaitForChild("KartValidator"))
local Types = require(Kart:WaitForChild("Types"))

local DEFAULT_KART_ID = "Default"
local PROFILE_WAIT_TIMEOUT = 10
local KART_BODY_TAG = "Kart"
local KART_PROBE_TAG = "KartProbe"

local Lifecycle = {}

export type KartInstanceLike = any

export type Context = {
	karts: { [Player]: KartInstanceLike },
	counters: { nextCollisionId: number },

	kartsFolder: Folder,
	templatesFolder: Folder,
	spawnsFolder: Folder?,

	collisionOctree: any,
	kartGroup: string,

	CollisionGroups: any,
	DriverMount: any,
	DataService: any,

	-- Round-based play gate. When false, onCharacterAdded skips the auto-spawn
	-- and RoundService owns spawning. Defaults to true (lobby free-roam) if nil.
	autoSpawnOnCharacter: boolean?,
}

local function contactQueryPosition(p: Vector3): Vector3
	return Vector3.new(p.X, 0, p.Z)
end

function Lifecycle.new(ctx: Context)
	local self = {}

	local function claimSpawn(): BasePart?
		if not ctx.spawnsFolder then return nil end
		for _, child in ctx.spawnsFolder:GetChildren() do
			if child:IsA("BasePart") and child:GetAttribute("Busy") ~= true then
				child:SetAttribute("Busy", true)
				return child
			end
		end
		return nil
	end

	local function releaseSpawn(spawnPart: BasePart?)
		if spawnPart and spawnPart.Parent then
			spawnPart:SetAttribute("Busy", false)
		end
	end

	-- Build a kart from a template. Body is left unanchored + Massless + non-
	-- colliding so the driver's CFrame writes don't fight the physics engine.
	-- Caller owns parenting + ownership setup.
	local function buildKartInstance(kartId: string, spawnCFrame: CFrame): KartInstanceLike?
		local template = ctx.templatesFolder:FindFirstChild(kartId)
		if not template or not template:IsA("Model") then
			if kartId ~= DEFAULT_KART_ID then
				warn(string.format("[Lifecycle] No template for kartId %q, falling back to %s", kartId, DEFAULT_KART_ID))
				kartId = DEFAULT_KART_ID
				template = ctx.templatesFolder:FindFirstChild(DEFAULT_KART_ID)
			end
			if not template or not template:IsA("Model") then
				warn(string.format("[Lifecycle] No %s template, cannot build kart", DEFAULT_KART_ID))
				return nil
			end
		end

		if not KartValidator.validateAndLog(template :: Model, kartId) then
			warn(string.format("[Lifecycle] kart template %q failed validation; refusing to spawn", kartId))
			return nil
		end

		local kartModel = template:Clone()
		kartModel:SetAttribute("KartId", kartId)
		kartModel:SetAttribute("Coins", 0)

		local body = kartModel:FindFirstChild("Body") :: BasePart?
		if not body then
			warn(string.format("[Lifecycle] %s template has no Body", kartId))
			kartModel:Destroy()
			return nil
		end
		if not kartModel.PrimaryPart then kartModel.PrimaryPart = body end
		ctx.CollisionGroups.prepareKartModelCollision(kartModel, body)
		CollectionService:AddTag(body, KART_BODY_TAG)

		kartModel:PivotTo(spawnCFrame)

		-- Body is the ONLY anchored part in the kart assembly. Every other
		-- BasePart in the model is unanchored and welded to Body via a
		-- WeldConstraint. Why: anchored parts replicate as independent
		-- property updates, so if we had multiple anchored parts and the
		-- server pushed pose updates, each part could arrive on a peer at
		-- a slightly different age — the model would visibly fall apart
		-- on the driver's own machine (their local PivotTo translates the
		-- whole assembly uniformly and can't restore lost relative
		-- offsets). With only Body anchored, the server writes one CFrame,
		-- it replicates atomically, and the constraint solver pulls the
		-- welded parts along on every machine — driver, peers, server.
		body.Anchored = true
		body.Massless = true
		body.CanCollide = false
		body.CanQuery = true

		local seatPart = kartModel:FindFirstChildOfClass("Seat")
		if seatPart then
			seatPart.Disabled = true   -- prevent collision-driven auto-Sit
		end

		-- Unanchor and weld loose parts to Body — but skip anything already
		-- joined to Body via the template's own Welds / WeldConstraints /
		-- Motor6Ds. Adding a rigid WeldConstraint on top of a Motor6D
		-- sub-tree (wheels and their decorations) locks the wheel and
		-- kills spin/steer animation; adding one on top of an existing
		-- Weld is at best redundant and at worst over-constrains the
		-- solver. We walk the template's joint graph once and only weld
		-- parts that aren't already reachable from Body.
		local jointEdges: { [BasePart]: { BasePart } } = {}
		local function addEdge(a: BasePart?, b: BasePart?)
			if not a or not b or a == b then return end
			jointEdges[a] = jointEdges[a] or {}
			table.insert(jointEdges[a], b)
			jointEdges[b] = jointEdges[b] or {}
			table.insert(jointEdges[b], a)
		end
		for _, descendant in kartModel:GetDescendants() do
			if descendant:IsA("JointInstance") or descendant:IsA("WeldConstraint") then
				addEdge((descendant :: any).Part0, (descendant :: any).Part1)
			end
		end
		local connectedToBody: { [BasePart]: true } = { [body] = true }
		local stack: { BasePart } = { body }
		while #stack > 0 do
			local p = table.remove(stack) :: BasePart
			local neighbors = jointEdges[p]
			if neighbors then
				for _, n in neighbors do
					if not connectedToBody[n] then
						connectedToBody[n] = true
						table.insert(stack, n)
					end
				end
			end
		end

		for _, descendant in kartModel:GetDescendants() do
			if not descendant:IsA("BasePart") then continue end
			if descendant == body then continue end
			if descendant.Name == "_overlapProbe" then continue end
			descendant.Anchored = false
			if connectedToBody[descendant] then continue end
			local w = Instance.new("WeldConstraint")
			w.Name = "_kartBodyWeld"
			w.Part0 = body
			w.Part1 = descendant
			w.Parent = descendant
		end
		local stats = KartConfigs.resolveForModel(kartId, kartModel)
		local state = Tick.initialState(body.CFrame, 0)

		-- Wall-detection probe: yaw-oriented box matching the kart's visual
		-- OBB footprint, so collision response depends on which face contacts
		-- the wall (rear-end vs side-swipe vs head-on) instead of being
		-- rotation-symmetric. Welded to the body, so the weld carries its
		-- spawn-time orientation and the probe rotates with kart yaw.
		--
		-- X/Z dimensions = full OBB footprint (kart visual envelope).
		-- Y band starts at body bottom and reaches the OBB top: this keeps the
		-- probe at kart-body level (walls register) while the bottom seam
		-- stays above the floor (ramps and floor seams slip under instead of
		-- triggering as wall overlaps).
		local bbCFrame, bbSize = kartModel:GetBoundingBox()
		local bodyBottomY = body.Position.Y - body.Size.Y / 2
		local obbTopY = bbCFrame.Position.Y + bbSize.Y / 2
		local probeSizeY = obbTopY - bodyBottomY
		local probeCenterWorld = Vector3.new(bbCFrame.Position.X, (bodyBottomY + obbTopY) / 2, bbCFrame.Position.Z)
		local overlapProbe = Instance.new("Part")
		overlapProbe.Name = "_overlapProbe"
		overlapProbe.CollisionGroup = ctx.kartGroup
		overlapProbe.Shape = Enum.PartType.Block
		overlapProbe.Size = Vector3.new(bbSize.X, probeSizeY, bbSize.Z)
		overlapProbe.Anchored = false
		overlapProbe.CanCollide = false
		overlapProbe.CanTouch = false
		overlapProbe.CanQuery = true
		overlapProbe.Massless = true
		overlapProbe.Transparency = 1
		overlapProbe.CFrame = (bbCFrame - bbCFrame.Position) + probeCenterWorld
		overlapProbe.Parent = kartModel
		CollectionService:AddTag(overlapProbe, KART_PROBE_TAG)

		local probeWeld = Instance.new("WeldConstraint")
		probeWeld.Name = "_overlapProbeWeld"
		probeWeld.Part0 = body
		probeWeld.Part1 = overlapProbe
		probeWeld.Parent = overlapProbe

		-- Hitbox visualization. Always present, default invisible
		-- (Transparency = 1). Clients flip Transparency to ~0.4 when
		-- the workspace.Kart_HitboxViz attribute is true, giving a
		-- live-toggleable view of the actual kart-vs-kart contact
		-- footprint (= body OBB × KartHitboxScale). CanCollide / CanTouch
		-- / CanQuery all false so it never affects gameplay.
		local hbs = stats.KartHitboxScale or 1.0
		local hitboxViz = Instance.new("Part")
		hitboxViz.Name = "_hitboxViz"
		hitboxViz.Shape = Enum.PartType.Block
		hitboxViz.Size = Vector3.new(bbSize.X * hbs, bbSize.Y, bbSize.Z * hbs)
		hitboxViz.Anchored = false
		hitboxViz.CanCollide = false
		hitboxViz.CanTouch = false
		hitboxViz.CanQuery = false
		hitboxViz.Massless = true
		hitboxViz.Material = Enum.Material.ForceField
		hitboxViz.Color = Color3.fromRGB(80, 220, 100)
		hitboxViz.Transparency = 1
		hitboxViz.CFrame = bbCFrame
		hitboxViz.Parent = kartModel
		local hitboxWeld = Instance.new("WeldConstraint")
		hitboxWeld.Name = "_hitboxVizWeld"
		hitboxWeld.Part0 = body
		hitboxWeld.Part1 = hitboxViz
		hitboxWeld.Parent = hitboxViz

		-- Server-side world for unstuck raycasts. Filters are stale relative
		-- to the driver client's view but that's fine — unstuck only needs to
		-- find a safe ground slab, and we update FilterDescendantsInstances
		-- at unstuck-time anyway.
		local world: Types.World = {
			rcParams = RaycastParams.new(),
			overlapParams = OverlapParams.new(),
			isClient = false,
		}

		local inst = {
			player = nil,
			kartId = kartId,
			kartModel = kartModel,
			rootPart = body,
			seatPart = seatPart,
			overlapProbe = overlapProbe,
			octreeNode = nil,
			collisionId = ctx.counters.nextCollisionId,
			stats = stats,
			state = state,
			world = world,
			spawnPart = nil,
			lastInput = nil,
			unstuckCandidateSince = nil,
			lastUnstuckAt = nil,
		}
		ctx.counters.nextCollisionId += 1
		inst.octreeNode = ctx.collisionOctree:CreateNode(contactQueryPosition(state.position), overlapProbe)
		return inst
	end

	-- Refresh server-side raycast filters so unstuck queries skip own + other
	-- kart geometry. Cheap; only run on lifecycle transitions.
	local function rebuildServerCastFilters(inst: KartInstanceLike)
		local ignore: { Instance } = { inst.kartModel }
		if inst.player and inst.player.Character then
			table.insert(ignore, inst.player.Character)
		end
		for _, other in ctx.karts do
			if other ~= inst then table.insert(ignore, other.kartModel) end
		end
		local rcp = RaycastParams.new()
		rcp.FilterType = Enum.RaycastFilterType.Exclude
		rcp.FilterDescendantsInstances = ignore
		inst.world.rcParams = rcp

		local olp = OverlapParams.new()
		olp.FilterType = Enum.RaycastFilterType.Exclude
		olp.FilterDescendantsInstances = ignore
		olp.CollisionGroup = "Probes"
		inst.world.overlapParams = olp
	end
	self.rebuildServerCastFilters = rebuildServerCastFilters

	local function refreshAllServerCastFilters(except: KartInstanceLike?)
		for _, other in ctx.karts do
			if other ~= except then rebuildServerCastFilters(other) end
		end
	end

	local function destroyKart(player: Player)
		local inst = ctx.karts[player]
		if not inst then return end
		ctx.karts[player] = nil
		-- Restore the driver's humanoid (WalkSpeed/JumpPower/Sit) that mount zeroed,
		-- so they can walk on foot once the kart is gone — e.g. the round-based
		-- lobby between races. Harmless in the auto-spawn flow: the immediate
		-- re-spawn re-mounts. No-op if the character is gone (death/leave).
		local character = player.Character
		if character then
			ctx.DriverMount.unmount(character)
		end
		releaseSpawn(inst.spawnPart)
		if inst.octreeNode then
			inst.octreeNode:Destroy()
			inst.octreeNode = nil
		end
		if inst.kartModel and inst.kartModel.Parent then
			inst.kartModel:Destroy()
		end
		refreshAllServerCastFilters(nil)
	end
	self.destroyKart = destroyKart

	local function ensureProfile(player: Player): boolean
		if ctx.DataService:GetProfile(player) then return true end
		local resolved = false
		local sig = ctx.DataService.ProfileLoaded:Connect(function(p)
			if p == player then resolved = true end
		end)
		local elapsed = 0
		while not resolved and elapsed < PROFILE_WAIT_TIMEOUT do
			task.wait(0.1)
			elapsed = elapsed + 0.1
			if ctx.DataService:GetProfile(player) then resolved = true end
			if player.Parent ~= Players then break end
		end
		sig:Disconnect()
		return resolved
	end

	local function resolveKartIdForPlayer(player: Player): string
		local equipped = ctx.DataService:Get(player, "EquippedKart")
		local owned = ctx.DataService:Get(player, "OwnedKarts")
		if typeof(equipped) == "string" and KartConfigs.exists(equipped) and type(owned) == "table" and table.find(owned, equipped) then
			return equipped
		end
		if typeof(equipped) == "string" then
			warn(string.format("[Lifecycle] Unavailable EquippedKart %q for %s, falling back to %s",
				equipped, player.Name, DEFAULT_KART_ID))
		end
		ctx.DataService:Set(player, "EquippedKart", DEFAULT_KART_ID)
		return DEFAULT_KART_ID
	end

	-- floorCFrameOverride: when provided (RoundService at race start), the kart is
	-- placed sitting on that floor CFrame at the given location instead of claiming
	-- a lobby KartSpawn pad. The kart is lifted by half its height so its Body
	-- center clears the floor (the override is the top face of a map spawn part).
	local function spawnKart(player: Player, floorCFrameOverride: CFrame?)
		local character = player.Character
		if not character then return end
		local hrp = character:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not hrp then
			warn(string.format("[Lifecycle] %s has no HumanoidRootPart at spawn", player.Name))
			return
		end

		local kartId = resolveKartIdForPlayer(player)
		local spawnPart: BasePart? = nil
		local spawnCFrame: CFrame
		if floorCFrameOverride then
			local template = ctx.templatesFolder:FindFirstChild(kartId)
			local halfHeight = if template and template:IsA("Model") then template:GetExtentsSize().Y / 2 else 0
			spawnCFrame = floorCFrameOverride + Vector3.new(0, halfHeight, 0)
		else
			spawnPart = claimSpawn()
			if spawnPart then
				spawnCFrame = spawnPart.CFrame
			elseif not ctx.spawnsFolder then
				spawnCFrame = CFrame.new(0, 5, 0)
			else
				warn(string.format("[Lifecycle] No free spawn for %s", player.Name))
				return
			end
		end

		local inst = buildKartInstance(kartId, spawnCFrame)
		if not inst then
			releaseSpawn(spawnPart)
			return
		end

		inst.player = player
		inst.kartModel:SetAttribute("OwnerUserId", player.UserId)
		-- Why: ability VFX read `Skin_<abilityId>` off the kart Model
		-- to pick which skin overlay to use. Stamped at spawn from the
		-- player's profile; equip changes update them in-place.
		do
			local skins = ctx.DataService:Get(player, "EquippedAbilitySkins")
			if typeof(skins) == "table" then
				for abilityId, skinId in skins :: { [string]: string } do
					if typeof(abilityId) == "string" and typeof(skinId) == "string" and #skinId > 0 then
						inst.kartModel:SetAttribute("Skin_" .. abilityId, skinId)
					end
				end
			end
		end
		-- Team membership — client team-aware systems (TeammateMarker,
		-- Magnetizer cone rule) read this from the kart Model.
		do
			local teamId = ctx.DataService:Get(player, "TeamId")
			if typeof(teamId) ~= "string" or #teamId == 0 then teamId = "FFA" end
			inst.kartModel:SetAttribute("TeamId", teamId)
		end
		inst.kartModel.Parent = ctx.kartsFolder
		inst.spawnPart = spawnPart

		ctx.karts[player] = inst
		rebuildServerCastFilters(inst)
		refreshAllServerCastFilters(inst)

		if inst.seatPart and inst.player.Character then
			ctx.DriverMount.mount(inst.seatPart, inst.player.Character)
		end

		-- Body stays anchored everywhere. Each client (driver + spectators)
		-- writes Body.CFrame locally from authoritative source: the driver
		-- runs Tick, spectators read SnapPosition/SnapYaw attributes the
		-- driver publishes. No network-ownership; no engine physics on the
		-- body. Anchored writes don't replicate, so each view is independent.
	end
	self.spawnKart = spawnKart

	-- Despawn and re-spawn the player's kart without touching the character.
	-- Picks up whatever kartId is currently resolved for the player
	-- (EquippedKart from the profile, validated against OwnedKarts and the
	-- template catalog). Used for mid-game kart switching: the caller updates
	-- the profile first (typically via setEquippedKart below) and then calls
	-- this to materialize the change. No-op if the player has no character
	-- (will respawn when the character does).
	local function respawnKart(player: Player): boolean
		if not player.Character then return false end
		destroyKart(player)
		spawnKart(player)
		return ctx.karts[player] ~= nil
	end
	self.respawnKart = respawnKart

	-- Set the player's equipped kart and respawn it. Single entry point for
	-- mid-game kart switching: validates the kartId exists in the catalog
	-- and the player owns it, persists the choice through DataService (so
	-- it survives respawn/rejoin), and triggers a respawn so the active
	-- kart immediately reflects the new selection.
	--
	-- Returns true on success, false with a reason string on failure
	-- ("unknown-kart" / "not-owned" / "no-profile" / "no-character" /
	-- "spawn-failed"). Callers (network handler, monetization callback,
	-- debug commands) should treat false as "do not surface success UI".
	local function setEquippedKart(player: Player, kartId: string): (boolean, string?)
		if not ctx.DataService:GetProfile(player) then
			return false, "no-profile"
		end
		if not KartConfigs.exists(kartId) then
			return false, "unknown-kart"
		end
		local owned = ctx.DataService:Get(player, "OwnedKarts")
		if type(owned) ~= "table" or not table.find(owned, kartId) then
			return false, "not-owned"
		end
		ctx.DataService:Set(player, "EquippedKart", kartId)
		-- Only respawn to apply the change live when a kart is actually active
		-- (e.g. mid-race). In the on-foot round-based lobby there is no kart to
		-- swap and we must NOT spawn one — the choice is materialized when the next
		-- race spawns the kart. Equipping in the lobby therefore just persists.
		if not player.Character or not ctx.karts[player] then
			return true, nil
		end
		if not respawnKart(player) then
			return false, "spawn-failed"
		end
		return true, nil
	end
	self.setEquippedKart = setEquippedKart

	local function onCharacterAdded(player: Player, character: Model)
		destroyKart(player)
		ctx.CollisionGroups.bindCharacterCollision(player, character)
		if not character:WaitForChild("HumanoidRootPart", 5) then
			warn(string.format("[Lifecycle] HumanoidRootPart timed out for %s", player.Name))
			return
		end

		local hum = character:FindFirstChildOfClass("Humanoid")
		if hum then
			local conn: RBXScriptConnection?
			conn = hum.HealthChanged:Connect(function(health)
				if health > 0 then return end
				if conn then conn:Disconnect(); conn = nil end
				if player.Parent == Players then player:LoadCharacter() end
			end)
		end

		local ready = ensureProfile(player)
		if not ready then
			warn(string.format("[Lifecycle] Profile timed out for %s", player.Name))
			return
		end
		if player.Parent ~= Players or player.Character ~= character then return end
		-- Round-based play: RoundService owns spawning, so don't auto-spawn a kart
		-- here. The character stays on-foot in the lobby; collision groups are
		-- already bound above and any stale kart was destroyed at the top.
		if ctx.autoSpawnOnCharacter == false then return end
		spawnKart(player)
	end
	self.onCharacterAdded = onCharacterAdded

	return self
end

return Lifecycle
