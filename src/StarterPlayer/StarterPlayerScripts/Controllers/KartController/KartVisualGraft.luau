--!strict
--@title: KartVisualGraft
--[[@description:
	Rebuilds a ThinKart locally. The server ships a PLAYER kart as Body/Seat/probe and a BOT kart as
	the probe alone -- see Lifecycle/Spawn -- and this grafts everything missing back into the
	replicated model from the client-resident KartTemplates, so every name-based consumer
	(WheelAnimator, nameplates, chassisBounds, RemoteContactProvider, LayerVisibility) sees the kart
	it always did.

	Required by KartController/KartController; not a lifecycle module. ]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchLayer = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("MatchLayer"))
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))
local KartShopConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartShopConfig"))

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Conns = Import("Conns")

local KartVisualGraft = {}

-- Registered server-side (KartService/Physics/Groups): non-collidable with everything, out of every
-- raycast. Grafted parts must wear it or the local sim's casts hit our own bodywork.
local KART_VISUAL_GROUP = "KartVisual"
-- Parts the server may have kept; graft one only when the live kart lacks it. Every other template
-- child is bodywork and always grafts (visual names repeat, so only the contract is skippable).
local CONTRACT = { Body = true, Seat = true, VFXContainer = true }
local KART_BODY_TAG = "Kart" -- RemoteContactProvider finds kart bodies by this tag
local WHEEL_TAG = "Wheel"
local SABOTAGE_ATTR = "Sabotage_NoWheels"

local localPlayer = Players.LocalPlayer

-- Weak keys: a destroyed or streamed-out kart drops its bookkeeping with it.
local grafted: { [Model]: true } = setmetatable({}, { __mode = "k" }) :: any
local watching: { [Model]: RBXScriptConnection } = setmetatable({}, { __mode = "k" }) :: any
-- Karts whose layer we don't perceive: bodywork is never built for them (a foreign match on a
-- shared arena costs this client nothing), re-checked when the perceived layer changes.
local deferred: { [Model]: true } = setmetatable({}, { __mode = "k" }) :: any

local function perceives(layer: string): boolean
	return MatchLayer.perceives(layer, MatchLayer.perceivedLayer(localPlayer))
end

local function templateFor(kart: Model): Model?
	local folder = ReplicatedStorage:FindFirstChild("KartTemplates")
	if not folder then
		return nil
	end
	local kartId = kart:GetAttribute("KartId")
	if typeof(kartId) ~= "string" then
		return nil
	end
	local modelSkin = kart:GetAttribute("ModelSkin")
	local t: Model? = nil
	if typeof(modelSkin) == "string" and #modelSkin > 0 then
		t = KartSkinConfig.findTemplate(folder, modelSkin)
	end
	return t or KartSkinConfig.findTemplate(folder, kartId)
end

-- Same as the server's prepareKartVisualPart: scenery, invisible to physics and raycasts.
local function prepareVisualPart(part: BasePart)
	part.CollisionGroup = KART_VISUAL_GROUP
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = false
	part.Massless = true
	part.Anchored = false
end

-- The admin wheel-sabotage channel: wheels only exist client-side now, so the server says it with
-- an attribute and each client hides its own grafted wheels.
local function isWheelPart(part: BasePart): boolean
	return CollectionService:HasTag(part, WHEEL_TAG) or part.Name:sub(1, 5) == "Wheel"
end

local function bindSabotage(kart: Model, movedParts: { BasePart })
	local stash: { [BasePart]: number } = {}
	local function apply()
		local hide = kart:GetAttribute(SABOTAGE_ATTR) == true
		for _, p in movedParts do
			if p.Parent and isWheelPart(p) then
				if hide then
					stash[p] = stash[p] or p.Transparency
					p.Transparency = 1
				elseif stash[p] then
					p.Transparency = stash[p]
					stash[p] = nil
				end
			end
		end
	end
	Conns.instance(kart, kart:GetAttributeChangedSignal(SABOTAGE_ATTR):Connect(apply))
	if kart:GetAttribute(SABOTAGE_ATTR) == true then
		apply()
	end
end

local function graft(kart: Model): boolean
	local template = templateFor(kart)
	if not template then
		return false
	end
	local liveBody: BasePart? = nil
	local foundBody = kart:FindFirstChild("Body")
	if foundBody and foundBody:IsA("BasePart") then
		liveBody = foundBody
	end
	local probe = kart:FindFirstChild("_overlapProbe")
	if not liveBody and not (probe and probe:IsA("BasePart")) then
		return false -- hollow-streamed; caller retries
	end

	local clone = template:Clone()
	local cloneBody = clone:FindFirstChild("Body")
	if not (cloneBody and cloneBody:IsA("BasePart")) then
		clone:Destroy()
		return false
	end
	grafted[kart] = true
	-- Stamped on the instance too: `grafted` is weak-keyed and an Instance key is collectable while
	-- the kart is alive (same trap as UIAnim's fade base), and unfreeze/reconcile re-run ensure() on
	-- every kart already standing -- a collected entry re-grafted a SECOND full set of bodywork.
	kart:SetAttribute("_visualGrafted", true)

	-- Stand the whole clone on the live kart, THEN migrate: every joint C0/C1 stays valid because
	-- relative poses never change. A player kart aligns Body-to-Body; a bot kart has only the probe,
	-- which is the template's yaw-oriented bounding box, so the clone's own box maps onto it. The
	-- first pose packet re-poses Body anyway; this only places the pre-pose frame.
	local offset: CFrame
	if liveBody then
		offset = (liveBody :: BasePart).CFrame * cloneBody.CFrame:Inverse()
	else
		local bbCFrame = clone:GetBoundingBox()
		offset = (probe :: BasePart).CFrame * bbCFrame:Inverse()
	end
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			d.CFrame = offset * d.CFrame
		end
	end

	-- Anything the server kept maps clone-side → live-side, so joints crossing the boundary
	-- (wheel Motor6Ds under Body) are re-pointed and re-homed instead of dying with the clone.
	local remap: { [Instance]: Instance } = { [clone] = kart }
	local skip: { [Instance]: true } = {}
	-- A contract NAME can also be worn by bodywork: Kart2_Voltquad carries a MeshPart "Seat" (the
	-- cushion) beside the real Seat. Matching on the name alone claimed both for the live Seat, so the
	-- cushion never migrated and died with the clone. The class has to agree, and one live part may
	-- stand in for one clone child only.
	local claimed: { [Instance]: true } = {}
	for _, child in clone:GetChildren() do
		if CONTRACT[child.Name] then
			for _, live in kart:GetChildren() do
				if not claimed[live] and live.Name == child.Name and live.ClassName == child.ClassName then
					claimed[live] = true
					remap[child] = live
					skip[child] = true
					break
				end
			end
		end
	end
	local function liveHome(inst: Instance): Instance?
		local node: Instance? = inst
		while node and node ~= clone do
			if remap[node] then
				return remap[node]
			end
			node = node.Parent
		end
		return nil
	end
	for _, d in clone:GetDescendants() do
		if d:IsA("JointInstance") or d:IsA("WeldConstraint") then
			local j = d :: any
			if j.Part0 and remap[j.Part0] then
				j.Part0 = remap[j.Part0]
			end
			if j.Part1 and remap[j.Part1] then
				j.Part1 = remap[j.Part1]
			end
			local parent = d.Parent
			if parent then
				local home = liveHome(parent)
				-- Only joints whose OTHER end survives into the graft; a joint between two kept
				-- parts already exists live (the server kept it).
				if home and (j.Part0 == nil or j.Part0:IsDescendantOf(clone) or j.Part1 == nil
					or (j.Part1 :: Instance):IsDescendantOf(clone)) then
					d.Parent = home
				end
			end
		end
	end

	-- Migrate everything the server didn't keep.
	local moved: { BasePart } = {}
	for _, child in clone:GetChildren() do
		if not skip[child] then
			child.Parent = kart
			if child:IsA("BasePart") then
				table.insert(moved, child)
			end
			for _, d in child:GetDescendants() do
				if d:IsA("BasePart") then
					table.insert(moved, d)
				end
			end
		end
	end
	clone:Destroy()

	-- Joint-reachability decides welding, exactly like the server build pass: a part already jointed
	-- toward Body (wheel Motor6D subtrees) must NOT get a rigid weld over it.
	local body = kart:FindFirstChild("Body") :: BasePart?
	if not body then
		return false -- template had a Body; losing it here means the kart died mid-graft
	end
	local edges: { [BasePart]: { BasePart } } = {}
	local function addEdge(a: BasePart?, b: BasePart?)
		if not a or not b or a == b then
			return
		end
		edges[a] = edges[a] or {}
		table.insert(edges[a], b)
		edges[b] = edges[b] or {}
		table.insert(edges[b], a)
	end
	for _, d in kart:GetDescendants() do
		if d:IsA("JointInstance") or d:IsA("WeldConstraint") then
			addEdge((d :: any).Part0, (d :: any).Part1)
		end
	end
	local reachable: { [BasePart]: true } = { [body] = true }
	local stack: { BasePart } = { body }
	while #stack > 0 do
		local p = table.remove(stack) :: BasePart
		local neighbors = edges[p]
		if neighbors then
			for _, n in neighbors do
				if not reachable[n] then
					reachable[n] = true
					table.insert(stack, n)
				end
			end
		end
	end
	for _, p in moved do
		if p == body then
			continue
		end
		prepareVisualPart(p)
		if not reachable[p] then
			local w = Instance.new("WeldConstraint")
			w.Name = "_kartBodyWeld"
			w.Part0 = body
			w.Part1 = p
			w.Parent = p
		end
	end

	-- A grafted Body/Seat stands in for the server's: same flags the spawn pass gave the real ones.
	if not liveBody then
		body.CollisionGroup = KART_VISUAL_GROUP
		body.Anchored = true
		body.CanCollide = false
		body.CanTouch = false
		body.CanQuery = true
		body.Massless = true
		CollectionService:AddTag(body, KART_BODY_TAG)
		-- Local override: the replicated PrimaryPart is the probe, PARKED far off the arena --
		-- every GetPivot on this client must answer with the drawn kart, not the parking lot.
		kart.PrimaryPart = body
	end
	local seat = kart:FindFirstChildOfClass("Seat")
	if seat and table.find(moved, seat :: BasePart) then
		seat.Disabled = true
	end

	bindSabotage(kart, moved)

	-- The server used to applySkin at spawn; the roled panels it recolours are grafted now, so the
	-- wrap is replayed here off the PaintSkin attribute (and again if a restyle rewrites it).
	local function paint()
		local paintSkin = kart:GetAttribute("PaintSkin")
		if typeof(paintSkin) == "string" and #paintSkin > 0 then
			KartShopConfig.applySkin(kart, paintSkin)
		end
	end
	Conns.instance(kart, kart:GetAttributeChangedSignal("PaintSkin"):Connect(paint))
	paint()
	return true
end

-- Idempotent; safe to call again for a kart that streamed in hollow. Grafts now if the kart is
-- ready, else re-arms off ChildAdded until it is.
function KartVisualGraft.ensure(kart: Model)
	if kart:GetAttribute("ThinKart") ~= true or grafted[kart] or kart:GetAttribute("_visualGrafted") == true then
		return
	end
	if not perceives(MatchLayer.kartLayer(kart)) then
		deferred[kart] = true
		return
	end
	deferred[kart] = nil
	debug.profilebegin("KartGraft")
	local built = graft(kart)
	debug.profileend()
	if built then
		local w = watching[kart]
		if w then
			w:Disconnect()
			watching[kart] = nil
		end
		return
	end
	if not watching[kart] then
		watching[kart] = Conns.instance(kart, kart.ChildAdded:Connect(function()
			task.defer(KartVisualGraft.ensure, kart)
		end))
	end
end

-- Entering a match or switching the spectated layer makes new karts perceivable; build their
-- bodywork then, and never sooner.
--
-- One kart per frame, not all of them: a graft reparents ~70 parts and rewrites a CFrame on each, and
-- a whole grid becoming perceivable at once put a full field's worth of that in the frame the
-- transition landed on -- the spectate hitch. Nothing here is needed before the next pose packet, so
-- spreading it costs a few frames of a kart standing bare and buys back the spike.
local pending: { Model } = {}
local pumping = false

local function pump()
	if pumping then
		return
	end
	pumping = true
	task.spawn(function()
		while true do
			local kart = table.remove(pending)
			if not kart then
				break
			end
			if kart.Parent then
				KartVisualGraft.ensure(kart)
			end
			task.wait()
		end
		pumping = false
	end)
end

local function rescanDeferred()
	-- Snapshot: ensure() writes `deferred` (both ways), and the pump yields between karts.
	for kart in deferred do
		if kart.Parent and not table.find(pending, kart) then
			table.insert(pending, kart)
		end
	end
	pump()
end
for _, attrName in { MatchLayer.VIEW_ATTR, MatchLayer.KART_ATTR } do
	localPlayer:GetAttributeChangedSignal(attrName):Connect(rescanDeferred)
end

return KartVisualGraft
