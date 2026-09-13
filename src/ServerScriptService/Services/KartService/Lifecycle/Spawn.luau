--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Lifecycle
--[[
	Build, spawn, mount and destroy kart instances.

	Sync model: Body is the ONLY anchored part; every other BasePart is
	unanchored and WeldConstraint'd to it, so the kart moves as one rigid
	assembly driven by Body.CFrame. Single-anchor is deliberate: multiple
	anchored parts replicate as independent CFrame updates that can arrive at
	different ages, and a receiver's uniform PivotTo can't restore lost
	relative offsets, so the model visibly falls apart. The driver runs Tick
	locally and streams pose to the server, which writes Body.CFrame; that one
	anchored CFrame replicates to peers (RemoteKartView lerps it).
]]

local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Sim"):WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local KartShopConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartShopConfig"))
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))
local TutorialConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("TutorialConfig"))
local BoostPadConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("BoostPadConfig"))
local KartValidator = require(Kart:WaitForChild("Util"):WaitForChild("KartValidator"))
local Types = require(Kart:WaitForChild("Types"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local KartRegistry = require(script.Parent.Parent:WaitForChild("Registry"))
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerReset = Import("PlayerReset")
local PlayerRider = require(script.Parent:WaitForChild("PlayerRider"))
local KartPlacement = require(game:GetService("ReplicatedStorage").Scripts.Kart.Util.KartPlacement)

-- The kart every fallback lands on. MUST be a real model in KartTemplates.Base, not a stat preset:
-- this was "Default", which has a KartConfigs row but no template, so every fallback path ended in
-- "No Default template, cannot build kart" — i.e. the backup could only ever fail. Kart5 is the free
-- starter every profile owns (DataTemplate.OwnedKarts), so falling back to it is always grantable.
local DEFAULT_KART_ID = "Kart5"
local PROFILE_WAIT_TIMEOUT = 10
local KART_BODY_TAG = "Kart"
local KART_PROBE_TAG = "KartProbe"
-- Opt-in (workspace attribute, default off). Build the kart from its CONTRACT parts instead of
-- cloning the whole template, welding the bodywork, measuring it and then deleting all of it a few
-- lines later. Falls back to the full clone per template whenever it cannot reproduce one faithfully.
local LEAN_SPAWN_ATTR = "Kart_LeanSpawn"
local THIN_KARTS_ATTR = "Kart_ThinKarts"

type Measure = { stats: any, bbRel: CFrame, bbSize: Vector3 }

-- Keyed by kart AND template: the same model serves as a skin for more than one kart, and the stats
-- resolve per kart.
local measured: { [string]: Measure } = {}
local leanWarned = false

-- Everything the probe and the stats are built from is a property of the TEMPLATE -- identical for
-- every kart ever built from it -- so it is measured once, in place, with nothing cloned and nothing
-- thrown away. The box is stored relative to Body because that is the only frame that survives the
-- kart being moved to its spawn.
local function measureTemplate(template: Model, kartId: string): Measure
	local key = `{kartId}/{template.Name}`
	local hit = measured[key]
	if hit then
		return hit
	end
	local body = template:FindFirstChild("Body") :: BasePart?
	local bbCFrame, bbSize = template:GetBoundingBox()
	local m: Measure = {
		stats = KartConfigs.resolveForModel(kartId, template),
		bbRel = if body then body.CFrame:Inverse() * bbCFrame else CFrame.identity,
		bbSize = bbSize,
	}
	measured[key] = m
	return m
end

local function leanEnabled(): boolean
	if workspace:GetAttribute(LEAN_SPAWN_ATTR) ~= true then
		return false
	end
	-- The strip pass is what stamps ThinKart, and ThinKart is what tells a client to graft the
	-- bodywork back. Lean without it ships a kart no client is ever told to draw.
	if workspace:GetAttribute(THIN_KARTS_ATTR) == false then
		if not leanWarned then
			leanWarned = true
			warn(`[Lifecycle] {LEAN_SPAWN_ATTR} ignored — it needs {THIN_KARTS_ATTR} on, or the kart ships with no bodywork and nothing tells a client to build it`)
		end
		return false
	end
	return true
end

-- The contract, cloned straight off the template: Body, the driver Seat, and nothing else. nil when
-- the template cannot be reproduced this way -- the caller then takes the full clone, so a kart is
-- never mis-built, only built the slower way.
local function leanClone(template: Model): Model?
	local tBody = template:FindFirstChild("Body") :: BasePart?
	if not tBody then
		return nil
	end
	-- The full path pivots on the template's own PrimaryPart, assigning Body only when there is none.
	-- A template pivoting on anything else cannot be placed from Body alone.
	if template.PrimaryPart and template.PrimaryPart ~= tBody then
		return nil
	end
	local model = Instance.new("Model")
	model.Name = template.Name
	-- Clone() carries these and things downstream read them (DriverAnims picks the driver's rig).
	for name, value in template:GetAttributes() do
		model:SetAttribute(name, value)
	end
	for _, tag in template:GetTags() do
		CollectionService:AddTag(model, tag)
	end
	local body = tBody:Clone()
	body.Parent = model
	model.PrimaryPart = body
	local tSeat = template:FindFirstChildOfClass("Seat")
	if tSeat then
		local seat = tSeat:Clone()
		seat.Parent = model
		-- The full path's weld pass gives the Seat this; it is what survives the strip and what
		-- DriverMount rides on.
		local weld = Instance.new("WeldConstraint")
		weld.Name = "_kartBodyWeld"
		weld.Part0 = body
		weld.Part1 = seat
		weld.Parent = seat
	end
	return model
end

local Lifecycle = {}

export type KartInstanceLike = any

export type Context = {
	karts: { [Player]: KartInstanceLike },
	counters: { nextCollisionId: number },

	kartsFolder: Folder,
	templatesFolder: Folder?,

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

	-- Build a kart from a template. Caller owns parenting + ownership setup.
	-- `modelName` (optional) swaps only the DISPLAYED model — a cosmetic MODEL skin (e.g. Kart5's
	-- premium skin is the Kart8 model). kartId still drives stats/anims/attributes; a missing skin
	-- model falls back to the kart's own template.
	local function buildKartInstance(kartId: string, spawnCFrame: CFrame, modelName: string?, isBot: boolean?): KartInstanceLike?
		if not ctx.templatesFolder then
			warn("[Lifecycle] no KartTemplates — cannot spawn a kart")
			return nil
		end
		local template = KartSkinConfig.findTemplate(ctx.templatesFolder, modelName or kartId)
		if modelName and not template then
			template = KartSkinConfig.findTemplate(ctx.templatesFolder, kartId) -- skin model missing → kart's own model
		end
		if not template then
			if kartId ~= DEFAULT_KART_ID then
				warn(string.format("[Lifecycle] No template for kartId %q, falling back to %s", kartId, DEFAULT_KART_ID))
				kartId = DEFAULT_KART_ID
				template = KartSkinConfig.findTemplate(ctx.templatesFolder, DEFAULT_KART_ID)
			end
			if not template then
				warn(string.format("[Lifecycle] No %s template, cannot build kart", DEFAULT_KART_ID))
				return nil
			end
		end

		if not KartValidator.validateAndLog(template :: Model, kartId) then
			warn(string.format("[Lifecycle] kart template %q failed validation; refusing to spawn", kartId))
			return nil
		end

		local leanModel = if leanEnabled() then leanClone(template :: Model) else nil
		local lean = leanModel ~= nil
		local kartModel = leanModel or template:Clone()
		kartModel:SetAttribute("KartId", kartId)
		kartModel:SetAttribute("Coins", 0)
		-- Per-player streaming (no global bandwidth cost): a match's karts replicate only to players
		-- pinned to that match. MatchStreaming owns the pinning — it pins each match's karts to its
		-- racers + spectators (by perceived layer) so they always stream in, lobby karts stay on plain
		-- distance streaming. Without this mode every kart would replicate to everyone.
		kartModel.ModelStreamingMode = Enum.ModelStreamingMode.PersistentPerPlayer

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

		body.Anchored = true
		body.Massless = true
		body.CanCollide = false
		body.CanQuery = true

		local seatPart = kartModel:FindFirstChildOfClass("Seat")
		if seatPart then
			seatPart.Disabled = true   -- prevent collision-driven auto-Sit
		end

		-- Skip parts already joined to Body by the template's own joints: a rigid
		-- WeldConstraint over a Motor6D sub-tree (wheels) locks the wheel and kills
		-- spin/steer animation. Walk the joints; only weld parts not reachable from Body.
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
		-- A lean kart has no bodywork left to measure, so both the stats and the box come off the
		-- TEMPLATE instead, measured once and cached. Copied because the instance keeps `stats` and the
		-- cache must not become shared mutable state.
		local measure = if lean then measureTemplate(template :: Model, kartId) else nil
		local stats = if measure then table.clone(measure.stats) else KartConfigs.resolveForModel(kartId, kartModel)
		-- Measured with the bodywork still standing -- on the template when lean, on the clone before
		-- the strip otherwise. Either way it is the only honest Body-centre-to-wheel drop anything
		-- downstream can still read (PodiumShowcase).
		kartModel:SetAttribute("RestingYOffset", stats.RestingYOffset)
		local state = Tick.initialState(body.CFrame, 0)

		-- Wall-detection probe: yaw-oriented box matching the kart's OBB footprint,
		-- so collision response depends on which face hits the wall. Y band runs
		-- from body bottom to OBB top: walls register while the bottom seam stays
		-- above the floor so ramps/floor seams slip under.
		local bbCFrame, bbSize
		if measure then
			bbCFrame, bbSize = body.CFrame * measure.bbRel, measure.bbSize
		else
			bbCFrame, bbSize = kartModel:GetBoundingBox()
		end
		local bodyBottomY = body.Position.Y - body.Size.Y / 2
		local obbTopY = bbCFrame.Position.Y + bbSize.Y / 2
		-- Wallcast caps the step-climb band at the probe's own height, so a model as flat as
		-- Skate (≈0.9 studs) clears barely half a stud and a curb lip reads as a wall.
		-- A skin's HitboxHeight raises the band to a normal kart's, growing UPWARD from the body
		-- bottom — which for a rider-height model is also the honest silhouette.
		local probeSizeY = obbTopY - bodyBottomY
		if stats.ProbeHeight and stats.ProbeHeight > probeSizeY then
			probeSizeY = stats.ProbeHeight
		end
		local probeCenterWorld = Vector3.new(bbCFrame.Position.X, bodyBottomY + probeSizeY / 2, bbCFrame.Position.Z)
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

		-- Hitbox viz: invisible by default; clients flip Transparency to ~0.4 when
		-- workspace.Kart_HitboxViz is true. Non-colliding/non-query, never affects
		-- gameplay. Footprint = body OBB × KartHitboxScale.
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

		-- Server-side world for unstuck raycasts; filters refreshed at unstuck-time
		-- via rebuildServerCastFilters.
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
			lastInput = nil,
			unstuckCandidateSince = nil,
		}
		ctx.counters.nextCollisionId += 1
		inst.octreeNode = ctx.collisionOctree:CreateNode(contactQueryPosition(state.position), overlapProbe)
		-- Pose-broadcast routing id: the kart's unique collisionId as u16 (see kart.blink KartPose.Slot).
		-- The spectator maps this back to the kart via the replicated PoseSlot attribute. Set here (in
		-- buildKartInstance, before either caller parents) so it arrives atomically with the kart.
		inst.poseSlot = inst.collisionId % 65536
		inst.kartModel:SetAttribute("PoseSlot", inst.poseSlot)

		-- THIN REPLICATION: ship the contract, draw the rest locally. Streaming regions replicate by
		-- SPACE and PersistentPerPlayer cannot deny delivery inside an open one, so the only kart that
		-- costs a foreign client nothing is one whose parts never exist on the server. A PLAYER kart
		-- keeps Body (pose anchor, Snap*/tag channels' part-level reads) and Seat (DriverMount welds
		-- the character to it); a BOT kart keeps only the overlapProbe -- the sim is Lua state, the
		-- pose is the layer-culled broadcast, and Body never moves server-side (Kart_ServerWriteBody
		-- is a debug gate). KartController/KartVisualGraft rebuilds whatever is missing locally,
		-- keyed off ThinKart. Must run AFTER the bounding-box measurements above -- a stripped model
		-- measures as its probe.
		if workspace:GetAttribute("Kart_ThinKarts") ~= false then
			local keep: { [Instance]: true } = {}
			local function keepSubtree(root: Instance?)
				if root then
					keep[root] = true
					for _, d in root:GetDescendants() do
						keep[d] = true
					end
				end
			end
			keepSubtree(overlapProbe)
			if isBot then
				-- The probe becomes the model's one part: its own assembly root, the pivot, and the
				-- instance server systems reach through inst.rootPart.
				overlapProbe.Anchored = true
				kartModel.PrimaryPart = overlapProbe
				inst.rootPart = overlapProbe
				inst.seatPart = nil
			else
				keepSubtree(body)
				keepSubtree(seatPart)
			end
			-- Debug-armed only; it is pure viz and for a bot it would dangle without Body.
			if workspace:GetAttribute("Kart_HitboxViz") == true and not isBot then
				keepSubtree(hitboxViz)
			end
			for _, child in kartModel:GetChildren() do
				-- KEEP-LIST, not a class list: anything not kept is bodywork the graft rebuilds
				-- client-side, whatever instance the template wraps it in. The old
				-- BasePart/Model check let the colour-role Folders (and the Highlight) through,
				-- which shipped a full second shell under the graft.
				if not keep[child] then
					child:Destroy()
				end
			end
			-- Joints living in kept subtrees that pointed at stripped parts (wheel Motor6Ds under
			-- Body) now dangle; the graft brings its own, so a leftover here is only wire noise.
			for _, d in kartModel:GetDescendants() do
				if d:IsA("JointInstance") or d:IsA("WeldConstraint") then
					local j = d :: any
					if (j.Part0 and not j.Part0:IsDescendantOf(kartModel))
						or (j.Part1 and not j.Part1:IsDescendantOf(kartModel))
						or not j.Part0 or not j.Part1 then
						d:Destroy()
					end
				end
			end
			kartModel:SetAttribute("ThinKart", true)
		end
		return inst
	end

	-- Bot kart instances (not in the Player-keyed ctx.karts) so server cast
	-- filters exclude them too — without this, bots raycast into each other's
	-- probes and read them as walls.
	local botInsts: { [KartInstanceLike]: true } = {}

	-- Refresh unstuck raycast filters to skip own + other kart geometry.
	local function rebuildServerCastFilters(inst: KartInstanceLike)
		local ignore: { Instance } = { inst.kartModel }
		if inst.player and inst.player.Character then
			table.insert(ignore, inst.player.Character)
		end
		for _, other in ctx.karts do
			if other ~= inst then table.insert(ignore, other.kartModel) end
		end
		for other in botInsts do
			if other ~= inst then table.insert(ignore, other.kartModel) end
		end
		local rcp = RaycastParams.new()
		rcp.FilterType = Enum.RaycastFilterType.Exclude
		rcp.FilterDescendantsInstances = ignore
		-- Same group as the overlap params below, so wall-sweep Blockcasts / ground raycasts
		-- skip anything non-collidable with the kart group (e.g. BounceBall) just like the
		-- overlap test does — raycasts otherwise ignore collision groups entirely.
		rcp.CollisionGroup = "Probes"
		inst.world.rcParams = rcp

		local olp = OverlapParams.new()
		olp.FilterType = Enum.RaycastFilterType.Exclude
		olp.FilterDescendantsInstances = ignore
		olp.CollisionGroup = "Probes"
		inst.world.overlapParams = olp
	end
	self.rebuildServerCastFilters = rebuildServerCastFilters

	-- Coalesced to end-of-cycle: a 12-kart grid would otherwise rebuild every kart's params once per
	-- spawn. Safe to defer because every spawn/despawn path here resumes off a wait or a signal, so the
	-- flush lands before Heartbeat -- where BotDriver's sim is the only reader of these on the server
	-- (player karts rebuild their own eagerly at unstuck/respawn time).
	local refreshQueued = false
	local function refreshAllServerCastFilters()
		if refreshQueued then return end
		refreshQueued = true
		task.defer(function()
			refreshQueued = false
			for _, other in ctx.karts do
				rebuildServerCastFilters(other)
			end
			for other in botInsts do
				rebuildServerCastFilters(other)
			end
		end)
	end

	-- `keepStowed` is the REBUILD caller saying the body is about to be taken away again anyway. Without
	-- it, tearing a drawn rider's kart down to build the next one hands the character back through
	-- LoadCharacter — which yields here, fires CharacterAdded, and onCharacterAdded then destroys the
	-- kart we are in the middle of spawning and spawns its own on a lobby pad. That is what a garage
	-- equip in training looked like: the new kart built at the training slot, then torn down and replaced
	-- by one at the lobby, and the character stowed out from under the 5s HumanoidRootPart wait.
	local function destroyKart(player: Player, keepStowed: boolean?)
		local inst = ctx.karts[player]
		if not inst then
			-- No kart to destroy, but the reset still has work: Giant/Mini scale and cloak fade live on
			-- the RIDER, and the character outlives every kart. DespawnFor used to reset unconditionally
			-- before this moved in here, and match teardown despawns players who may already be kartless.
			PlayerReset.apply(player, nil)
			-- A leave that races another teardown (fall watchdog, death, admin delete) gets here with
			-- the instance already gone; without this the rider keeps the mount's seat weld and its
			-- zeroed WalkSpeed/JumpPower. Idempotent when there was never a mount.
			local kartless = player.Character
			if kartless then
				ctx.DriverMount.unmount(kartless)
			end
			-- ALSO here, not just below: this branch is the teardown RACE (fall watchdog, death, admin
			-- delete got there first). A stowed player who only ever reaches this return would be left
			-- with no character at all, for the rest of the session.
			if not keepStowed then
				PlayerRider.restore(player)
			end
			return
		end
		-- Clear ability state while the kart still exists: nothing else runs the Effects onClear
		-- hooks, and the rider's Giant/Mini scale + cloak fade outlive the model entirely (the
		-- character is never respawned in normal play). Every spawn path funnels through here and
		-- spawnKart, so this is the one place that covers lobby returns, training, grid spawns,
		-- mid-race respawns and live kart swaps alike.
		PlayerReset.apply(player, inst.kartModel)
		ctx.karts[player] = nil
		KartRegistry.unregister(inst)
		-- Restore the humanoid mount zeroed so the player can walk once the kart is
		-- gone. No-op if the character is gone (death/leave).
		local character = player.Character
		if character then
			ctx.DriverMount.unmount(character)
		end
		-- Hands back a character we stowed for a drawn rider. No-op for everyone else.
		if not keepStowed then
			PlayerRider.restore(player)
		end
		if inst.octreeNode then
			inst.octreeNode:Destroy()
			inst.octreeNode = nil
		end
		if inst.kartModel and inst.kartModel.Parent then
			inst.kartModel:Destroy()
		end
		refreshAllServerCastFilters()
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
		-- A tutorial racer drives the starter kart whatever their garage says, so a first race is
		-- never in something a first player has never seen. Ahead of the ownership check on purpose:
		-- it is a mode rule, not a possession, and it must not rewrite their equipped kart.
		local forced = TutorialConfig.forcedKartFor(player)
		if forced and KartConfigs.exists(forced) then
			return forced
		end
		local equipped = ctx.DataService:Get(player, "EquippedKart")
		local owned = ctx.DataService:Get(player, "OwnedKarts")
		if typeof(equipped) == "string" and KartConfigs.exists(equipped) and type(owned) == "table" and table.find(owned, equipped) then
			return equipped
		end
		if typeof(equipped) == "string" then
			warn(string.format("[Lifecycle] Unavailable EquippedKart %q for %s, falling back to %s",
				equipped, player.Name, DEFAULT_KART_ID))
		end
		-- Re-grant as well as re-equip: the fallback is only a fallback if they own it, or the next
		-- ownership check (shop equip, showcase) hands them back to this same branch forever.
		if type(owned) == "table" and not table.find(owned, DEFAULT_KART_ID) then
			local grown = table.clone(owned)
			table.insert(grown, DEFAULT_KART_ID)
			ctx.DataService:Set(player, "OwnedKarts", grown)
		end
		ctx.DataService:Set(player, "EquippedKart", DEFAULT_KART_ID)
		return DEFAULT_KART_ID
	end

	-- floorCFrameOverride (race grid, training, /cruise): place the kart on that
	-- floor CFrame instead of a lobby pad, lifted half its height so the Body
	-- center clears the floor.
	local function spawnKart(player: Player, floorCFrameOverride: CFrame?)
		if not ctx.templatesFolder then
			warn("[Lifecycle] no KartTemplates — cannot spawn a kart")
			return
		end
		local character = player.Character
		-- A DRAWN rider needs no body at all (PlayerRider): Match stows it at Selection, so by the time
		-- the grid spawns there is deliberately no character to find, and the kart is placed on its grid
		-- CFrame rather than anywhere the player was standing. The guards below are for everyone else,
		-- whose driver is the real character welded into the seat.
		local drawn = PlayerRider.canDraw(player)
		if not character and not drawn then
			-- A player who already quit still gets spawn attempts (the match roster isn't re-filtered
			-- per call): nothing to build and nothing worth saying. Connected with no character is the
			-- odd case — a reset racing the spawn, or a join that never loaded — and for a grid spawn
			-- the GO-beat retry gets one more attempt at them.
			if player.Parent ~= nil then
				warn(string.format("[Lifecycle] %s has no character at spawn — no kart, stays where they are", player.Name))
			end
			return
		end
		if character and not character:FindFirstChild("HumanoidRootPart") then
			warn(string.format("[Lifecycle] %s has no HumanoidRootPart at spawn", player.Name))
			return
		end

		local kartId = resolveKartIdForPlayer(player)

		-- Cosmetic MODEL skin: swap the displayed model to the player's equipped skin for this kart.
		-- Resolved before the spawn CFrame because the skin decides how tall the thing being placed is.
		local modelName: string? = nil
		local wornModelSkin = "Default"
		-- A tutorial racer is on the DEFAULT everything: forced kart, no model skin, no paint, no
		-- ability skins. A first race should look like a first player's, and a returning account
		-- running /tutorial shouldn't turn up in a Legendary wrap a beginner has never seen.
		local plainLook = TutorialConfig.forcedKartFor(player) ~= nil
		do
			local modelSkins = if plainLook then nil else ctx.DataService:Get(player, "EquippedKartModelSkins")
			local skinId = if typeof(modelSkins) == "table" then modelSkins[kartId] else nil
			-- Last gate: an equip row left over from a skin the player no longer owns would
			-- otherwise still spawn the model. Read against OWNERSHIP, not KartSkinConfig's Owners
			-- list — a duel winner legitimately drives a personal kart they aren't innate to.
			-- Inlined rather than calling KartShopService.ownsModelSkin: that service requires
			-- KartService back, and this runs on the spawn path.
			if typeof(skinId) == "string" and #skinId > 0 then
				local owned = ctx.DataService:Get(player, "OwnedKartModelSkins")
				if typeof(owned) == "table" and table.find(owned, skinId) then
					modelName = KartSkinConfig.modelFor(kartId, skinId)
					-- Recorded even when the skin has no model of its own: this says which equip row the
					-- build accounted for, not which model won.
					wornModelSkin = skinId
				end
			end
		end

		local spawnCFrame: CFrame
		if floorCFrameOverride then
			-- Measured on the model that will ACTUALLY be built, skin and all: a MODEL SKIN swaps in a
			-- different model (Skate stands ~0.9 studs against a normal kart's ~6), so lifting by the base
			-- kart's half-height dropped the skinned kart in from the air or buried it in the floor —
			-- everywhere a floor override is used, which is the grid, training and /cruise.
			local template = KartSkinConfig.findTemplate(ctx.templatesFolder, modelName or kartId)
				or KartSkinConfig.findTemplate(ctx.templatesFolder, kartId)
			local halfHeight = if template then template:GetExtentsSize().Y / 2 else 0
			spawnCFrame = floorCFrameOverride + Vector3.new(0, halfHeight, 0)
		else
			-- World origin. Every real spawn — the grid, training, /cruise — passes a floor override, so
			-- getting here is a caller that forgot one, and a mid-match respawn landing here is ~100k
			-- studs from the arena, which reads to the player as falling into the void. Loud, because
			-- nothing downstream can tell this from a real spawn.
			-- ...unless their match has a grid, which is the honest answer to "where do they belong" and
			-- is now reachable in ordinary play: a drawn rider has no character to spawn beside and a
			-- parked kart no position to reuse, so a caller that would have passed one passes nothing.
			local gridPos = KartPlacement.matchStart(player)
			if gridPos then
				warn(string.format("[Lifecycle] %s spawning at their MATCH GRID (no floor override)", player.Name))
				spawnCFrame = CFrame.new(gridPos)
			else
				warn(string.format("[Lifecycle] %s spawning at WORLD ORIGIN (no floor override) — if this is mid-match, that is the void", player.Name))
				spawnCFrame = CFrame.new(0, 5, 0)
			end
		end

		-- A player can only ever own one kart: overwriting ctx.karts[player] below without this ORPHANS
		-- the old model — an anchored Body and a live _overlapProbe left in the scene forever, which
		-- reads in-game as an invisible wall where the player respawned. Past every bail-out, so a
		-- failed spawn doesn't destroy the kart they still have.
		if ctx.karts[player] then
			destroyKart(player, drawn)
		end

		-- A fresh kart starts clean; the rider's carried-over scale/cloak is what this actually clears.
		PlayerReset.apply(player, nil)

		local inst = buildKartInstance(kartId, spawnCFrame, modelName)
		if not inst then
			-- Nothing to draw a rider into: whatever body we held back above has to come home, or the
			-- player is left with no kart AND no character.
			PlayerRider.restore(player)
			return
		end

		inst.player = player
		inst.ownerUserId = player.UserId
		inst.kartModel:SetAttribute("OwnerUserId", player.UserId)
		-- Ability VFX read Skin_<abilityId> off the kart Model to pick a skin.
		do
			local skins = if plainLook then nil else ctx.DataService:Get(player, "EquippedAbilitySkins")
			if typeof(skins) == "table" then
				for abilityId, skinId in skins :: { [string]: string } do
					if typeof(abilityId) == "string" and typeof(skinId) == "string" and #skinId > 0 then
						inst.kartModel:SetAttribute("Skin_" .. abilityId, skinId)
					end
				end
			end
		end
		-- Cosmetic kart skin: recolour the chassis to the player's equipped skin for this kart.
		local wornPaintSkin = "Default"
		do
			local kartSkins = if plainLook then nil else ctx.DataService:Get(player, "EquippedKartSkins")
			local skinId = if typeof(kartSkins) == "table" then kartSkins[kartId] else nil
			if typeof(skinId) == "string" then
				-- A ThinKart has no roled panels to recolour here; KartVisualGraft replays the wrap
				-- client-side off the PaintSkin attribute below.
				if inst.kartModel:GetAttribute("ThinKart") ~= true then
					KartShopConfig.applySkin(inst.kartModel, skinId)
				end
				if #skinId > 0 then
					wornPaintSkin = skinId
				end
			end
		end
		-- What this kart is actually WEARING, next to the KartId it was built from. An equip persists to
		-- the profile and rebuilds separately, so these are the only way a later reader can tell a kart
		-- that missed its rebuild from one that is up to date -- see TrainingService.reconcileKart.
		inst.kartModel:SetAttribute("ModelSkin", wornModelSkin)
		inst.kartModel:SetAttribute("PaintSkin", wornPaintSkin)
		-- Replicated so the victim-authoritative effect path can read it without resolving configs:
		-- Runtime.applyEffect only ever holds the victim's Model. Left unset when the kart has no
		-- resistance, so the read costs nothing on the whole rest of the fleet.
		do
			local toughness = KartConfigs.resolveForModel(inst.kartId, inst.kartModel).Toughness
			inst.kartModel:SetAttribute("Toughness", if (toughness or 0) > 0 then toughness else nil)
		end
		-- Team membership: client team-aware systems read this off the Model.
		do
			local teamId = ctx.DataService:Get(player, "TeamId")
			if typeof(teamId) ~= "string" or #teamId == 0 then teamId = "FFA" end
			inst.kartModel:SetAttribute("TeamId", teamId)
		end
		-- Match layer (instancing): the kart inherits the player's MatchId so clients only
		-- render/collide their own layer. "" = lobby/training free-roam (visible to all). The kart
		-- also physically lives in that match's scene (MatchScene), not a flat folder.
		local resolvedMatchId = ""
		do
			local matchId = player:GetAttribute("MatchId")
			resolvedMatchId = if typeof(matchId) == "string" then matchId else ""
			inst.kartModel:SetAttribute("MatchId", resolvedMatchId)
			-- Boost pads are ranked-only, and the arena this kart is about to race in is shared with
			-- whatever else voted for the map. The pads themselves cannot be the gate, so the kart is.
			inst.kartModel:SetAttribute(
				BoostPadConfig.KART_ATTR,
				BoostPadConfig.activeForLayer(resolvedMatchId) or nil
			)
			-- Cache on the inst so the pose broadcast (Net/Inbound) never re-reads the attribute on
			-- the hot path. MatchId is set once here and never mutated in place, so it can't go stale
			-- (a match change respawns the kart -> a fresh inst).
			inst.matchId = resolvedMatchId
		end
		-- PoseOrigin: the anchor the broadcast quantizes position against (spawn point, inside the
		-- map). Server encodes offsets from inst.poseOrigin; the spectator decodes with this same
		-- replicated value. Set before parenting so it arrives atomically with the kart.
		inst.poseOrigin = inst.state.position
		inst.kartModel:SetAttribute("PoseOrigin", inst.state.position)
		-- The spawn pose on the SAME channel a warp uses, because a DRAWN rider's kart is parked
		-- immediately below and its Body then replicates from the parking lot: the owner's client seeds
		-- its integrator off these, not off the Body it can see. Identical to the Body for every kart
		-- that is not parked.
		inst.kartModel:SetAttribute("SnapPosition", inst.state.position)
		inst.kartModel:SetAttribute("SnapYaw", inst.state.yaw)

		-- THE RIDER STAMP GOES ON BEFORE THE PARENT, same rule as ModelStreamingMode and for the same
		-- reason: parenting is what makes the rest of the server look at this kart, and the stamp is what
		-- tells it the Body is no longer where the kart is (KartPlacement.isParked -- park() sends it
		-- 150k studs out two lines below). Stamped after the parent, MatchStreaming picked the Body as the
		-- owner's streaming focus in that window and nothing ever re-asked, so the track streamed out from
		-- under a racer who then fell through the floor for the rest of the race.
		local drawnRider = inst.seatPart ~= nil
			and PlayerRider.seat(inst.kartModel, inst.kartId, inst.player)

		inst.kartModel.Parent = MatchScene.kartsFolder(resolvedMatchId) or ctx.kartsFolder

		ctx.karts[player] = inst
		KartRegistry.register(inst)
		rebuildServerCastFilters(inst)
		refreshAllServerCastFilters()

		-- The rider is either DRAWN by every client (stamped above, no body welded in) or welded here as
		-- before. Never both: a stamped kart already has a rider on screen, and a welded character would
		-- sit inside it. The stow and the park stay AFTER the parent -- the character has to be off the
		-- kart before it is parked, or the weld drags a replicated body out to the park spot with it.
		if inst.seatPart then
			if drawnRider then
				PlayerRider.stow(inst.player)
				PlayerRider.park(inst.kartModel)
			elseif inst.player.Character then
				ctx.DriverMount.mount(inst.seatPart, inst.player.Character)
			end
		end
	end
	self.spawnKart = spawnKart

	-- Despawn + re-spawn the player's kart (same resolved kartId) without touching the character.
	local function respawnKart(player: Player): boolean
		if not player.Character and not PlayerRider.canDraw(player) then return false end
		-- Rebuild where the old kart stands (live sim position — the server never moves the Body
		-- itself). Passing no floor is the WORLD ORIGIN branch, which from a live swap (garage equip
		-- while cruising, /respawnkart, admin vehicle swap) read as the kart vanishing into the void.
		local inst = ctx.karts[player]
		local floor: CFrame? = nil
		if inst and inst.kartModel then
			local pos = (if inst.state then inst.state.position else nil)
				or inst.kartModel:GetPivot().Position
			local yaw = if inst.state then inst.state.yaw else nil
			local ground = pos - Vector3.new(0, inst.kartModel:GetExtentsSize().Y / 2, 0)
			floor = CFrame.new(ground) * CFrame.Angles(0, yaw or 0, 0)
		end
		-- No destroyKart first: spawnKart replaces the kart itself and keeps a drawn rider stowed, where a
		-- bare destroyKart hands their body back mid-race.
		spawnKart(player, floor)
		local fresh = ctx.karts[player]
		return fresh ~= nil and fresh ~= inst
	end
	self.respawnKart = respawnKart

	-- Set the player's equipped kart (validates ownership, persists, respawns if
	-- a kart is active). Returns (false, reason) on failure: "unknown-kart" /
	-- "not-owned" / "no-profile" / "spawn-failed".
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
		-- Held on the kart an admin event handed out, for as long as it runs. This is the one gate
		-- every player-facing equip goes through -- the garage, the pedestals, the training rack -- so
		-- refusing here covers all of them rather than each surface remembering to ask.
		if Import("AdminForceLoadout").kartLocked(player) then
			return false, "forced"
		end
		ctx.DataService:Set(player, "EquippedKart", kartId)
		-- Only respawn live if a kart is active; in the on-foot lobby we must NOT
		-- spawn one — equipping there just persists for the next race.
		if not ctx.karts[player] then
			return true, nil
		end
		if not respawnKart(player) then
			return false, "spawn-failed"
		end
		return true, nil
	end
	self.setEquippedKart = setEquippedKart

	-- Server-driven "bot" kart: the full real rig (clone/weld/collision/probe + Tick state/world/
	-- stats) but with NO Player or DriverMount. The caller (BotDriver) runs Tick.run for it each
	-- fixed step and writes the pose, exactly as a driver client would. NOT registered in
	-- ctx.karts (Player-keyed); the caller owns its lifetime via destroyBotKart.
	local function spawnBotKart(kartId: string, spawnCFrame: CFrame, attrs: { [string]: any }?, modelName: string?): KartInstanceLike?
		local inst = buildKartInstance(kartId, spawnCFrame, modelName, true)
		if not inst then return nil end
		if attrs then
			for k, v in attrs do
				inst.kartModel:SetAttribute(k, v)
			end
			if typeof(attrs.OwnerUserId) == "number" then
				inst.ownerUserId = attrs.OwnerUserId
			end
		end
		local botMatchId = inst.kartModel:GetAttribute("MatchId")
		-- A bot is simmed HERE, on the server, so it reads the gate off its own state rather than
		-- mirroring the attribute back the way a driver client does.
		inst.state.boostPads = BoostPadConfig.activeForLayer(
			if typeof(botMatchId) == "string" then botMatchId else nil
		)
		inst.kartModel:SetAttribute(BoostPadConfig.KART_ATTR, inst.state.boostPads or nil)
		-- PARK THE SKELETON. A thin match bot is Lua state + a pose broadcast; its one server part
		-- exists for cast filters and the octree, not for placement. Left on the arena it sits inside
		-- every co-located match's streamed region, and streaming ships SPACE -- so the only foreign
		-- kart that costs a spectator nothing is one that is nowhere near the arena. Members and
		-- spectators of THIS match still receive it through the MatchStreaming pin, which does not
		-- care about distance. Free-roam/training bots stay put: they are seen by distance.
		-- Y stays above FallenPartsDestroyHeight; the spot is outside every arena slot band.
		if inst.kartModel:GetAttribute("ThinKart") == true
			and typeof(botMatchId) == "string" and MatchLayer.isMatch(botMatchId) then
			inst.kartModel:PivotTo(CFrame.new(-150000, 500, -150000))
		end
		inst.kartModel.Parent = MatchScene.kartsFolder(if typeof(botMatchId) == "string" then botMatchId else "")
			or ctx.kartsFolder
		botInsts[inst] = true
		KartRegistry.register(inst)
		rebuildServerCastFilters(inst)
		refreshAllServerCastFilters()
		return inst
	end
	self.spawnBotKart = spawnBotKart

	local function destroyBotKart(inst: KartInstanceLike)
		if not inst then return end
		botInsts[inst] = nil
		KartRegistry.unregister(inst)
		if inst.octreeNode then
			inst.octreeNode:Destroy()
			inst.octreeNode = nil
		end
		if inst.kartModel and inst.kartModel.Parent then
			inst.kartModel:Destroy()
		end
	end
	self.destroyBotKart = destroyBotKart

	local function onCharacterAdded(player: Player, character: Model)
		-- Group FIRST: everything below can throw (a teardown racing a respawn), and a body that
		-- misses the group stays in Default -- solid to every kart probe and to everyone standing
		-- beside it.
		ctx.CollisionGroups.bindCharacterCollision(player, character)
		destroyKart(player)
		-- Abortable, because a stow destroys the character outright (PlayerRider): a plain WaitForChild
		-- left this holding a body that was already gone for the full 5s, then called it a timeout.
		local hrp = character:FindFirstChild("HumanoidRootPart")
		local deadline = os.clock() + 5
		while not hrp and character.Parent and player.Character == character and os.clock() < deadline do
			task.wait(0.05)
			hrp = character:FindFirstChild("HumanoidRootPart")
		end
		if not hrp then
			if character.Parent and player.Character == character then
				warn(string.format("[Lifecycle] HumanoidRootPart timed out for %s", player.Name))
			end
			return
		end

		local hum = character:FindFirstChildOfClass("Humanoid")
		if hum then
			local conn: RBXScriptConnection?
			conn = hum.HealthChanged:Connect(function(health)
				if health > 0 then return end
				if conn then conn:Disconnect(); conn = nil end
				-- Tear the kart down the INSTANT the driver dies, not when the next
				-- character spawns. Otherwise the anchored Body hangs frozen at the death
				-- pose for spectators (a "ghost kart") for the whole LoadCharacter round-
				-- trip while the player themself respawns at spawn. destroyKart destroys
				-- the model (every client's onKartRemoved fires) and unmounts the corpse.
				destroyKart(player)
				if player.Parent == Players then player:LoadCharacter() end
			end)
		end

		local ready = ensureProfile(player)
		if not ready then
			warn(string.format("[Lifecycle] Profile timed out for %s", player.Name))
			return
		end
		if player.Parent ~= Players or player.Character ~= character then return end
		-- When RoundService owns spawning, stay on-foot (no auto-spawn).
		if ctx.autoSpawnOnCharacter == false then return end
		spawnKart(player)
	end
	self.onCharacterAdded = onCharacterAdded

	return self
end

return Lifecycle
