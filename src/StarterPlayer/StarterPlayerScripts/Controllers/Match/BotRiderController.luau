--!strict
--@title: BotRiderController
--[[@description:
	Draws bot/dummy riders locally. The server (Services/Training/DummyRider) stamps a bot kart
	with the BotRider tag + Rider* attributes and never parents a rig; this clones, seats and
	animates the body on each client, so a foreign match's riders simply never exist here.
	Each rig carries MatchId + the TrainingDummyRider tag: LayerVisibilityController scopes it,
	the root-motion pin poses it, exactly as when the server built it. ]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DriverSeat = require(ReplicatedStorage.Scripts.Kart.Util.DriverSeat)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Signal = require(ReplicatedStorage.Scripts.Signal)

local BotRiderController = {}

local TAG = "BotRider"
local RIG_TAG = "TrainingDummyRider"
local RIG_NAME = "_DummyRider"
local DEFAULT_PACK = "Kart4" -- the fallback DriverAnimator and GarageDriver both use
local AVATAR_FOLDER = "BotRigs"
-- DriverMount's lift; the sit pose here must match the server mount players go through.
local SEAT_OFFSET = Vector3.new(0, 1.5, 0)
-- A tagged kart with no seat or template yet is a timing state, not an error: under Legacy model
-- streaming a foreign kart can sit hollow for minutes. Slow-poll while the kart is one we can see.
local SETTLE_WAIT = 0.5
-- Registered server-side (KartService/Physics/Groups): non-collidable with everything, out of every
-- raycast. Same group KartVisualGraft gives grafted bodywork.
local KART_VISUAL_GROUP = "KartVisual"

type Session = {
	rig: Model?,
	conns: { RBXScriptConnection },
	alive: boolean,
	building: boolean,
}

local sessions: { [Model]: Session } = {}
local riderFolder: Folder? = nil
local localPlayer = Players.LocalPlayer
-- The rig for OUR kart. One, because you drive one.
local ownRig: Model? = nil

-- Fired (kart, rig?) when a kart's drawn rider appears or goes. A HUMAN driver's body is one of
-- these under Kart_LocalRiders, and DriverAnimator binds its Animator exactly as it used to bind the
-- character's -- so the driver clips need to know the moment it exists.
-- Annotated, not inferred: T... off the first Fire() would fix the second argument to Model and
-- reject the nil that teardown sends.
BotRiderController.rigChanged = (Signal.New() :: any) :: Signal.Signal<Model, Model?>

function BotRiderController.rigFor(kart: Model): Model?
	local session = sessions[kart]
	local rig = session and session.rig
	return if rig and rig.Parent then rig else nil
end

-- The rig drawn for the LOCAL player's own kart, for callers that hold no kart reference (first
-- person hides whichever body is in the seat). You drive one kart, so this is one reference kept in
-- step by buildRider/teardown, not a search.
function BotRiderController.ownRig(): Model?
	return if ownRig and ownRig.Parent then ownRig else nil
end

-- Same gate KartVisualGraft puts on bodywork, and for the same reason. Without it this built a full
-- avatar for every bot in every co-located match and let LayerVisibilityController hide it -- and a
-- foreign BOT kart ships as its probe ALONE, so DriverSeat.part() never finds a seat and the settle
-- poll below never terminated: one 2Hz thread per foreign bot, for the life of the session.
local function perceives(layer: string): boolean
	return MatchLayer.perceives(layer, MatchLayer.perceivedLayer(localPlayer))
end

--- Every locally drawn rider, or nil before the first one is built. For anyone who has to treat these
--- as the DRIVERS they are rather than as scenery -- a camera occlusion filter being the case that
--- bites: a Humanoid re-enables collision on its own limbs after makeInert, so the rig your own kart
--- is carrying will happily block your lens.
function BotRiderController.ridersFolder(): Folder?
	return if riderFolder and riderFolder.Parent then riderFolder else nil
end

local function holder(): Folder
	if riderFolder and riderFolder.Parent then
		return riderFolder
	end
	local f = Instance.new("Folder")
	f.Name = "_ClientRiders"
	f.Parent = workspace
	riderFolder = f
	return f
end

-- The rider body, resolved the way the server used to: a published real avatar by name, else an
-- Assets.Rigs template named for the persona/kart, else any jointed rig so a reorganised folder
-- can't silently leave every dummy empty.
local function rigTemplate(kart: Model, kartId: string): Model?
	local avatar = kart:GetAttribute("RiderAvatar")
	if typeof(avatar) == "string" and #avatar > 0 then
		local f = ReplicatedStorage:FindFirstChild(AVATAR_FOLDER)
		local rig = f and f:FindFirstChild(avatar)
		-- nil while the published template is still replicating; the settle loop retries.
		return if rig and rig:IsA("Model") then rig else nil
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local rigs = assets and assets:FindFirstChild("Rigs")
	if not rigs then
		return nil
	end
	local wantedAttr = kart:GetAttribute("RiderRig")
	local wanted = if typeof(wantedAttr) == "string" and #wantedAttr > 0 then wantedAttr else kartId
	local exact: Model? = nil
	local any: Model? = nil
	for _, d in rigs:GetDescendants() do
		if d:IsA("Model") and d:FindFirstChildOfClass("Humanoid") and d:FindFirstChild("HumanoidRootPart") then
			any = any or d
			if d.Name == wanted then
				exact = d
			end
		end
	end
	return exact or any
end

-- Scenery: no collisions, no weight, no state machine trying to stand up out of the seat. The
-- Humanoid itself stays -- Shirt/Pants only render with one present. Published avatars arrive
-- already neutered; Assets.Rigs clones get it here.
local function makeInert(rig: Model)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = false -- the weld poses it; an anchored limb can't be posed
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
			-- The flags above are not enough on their own: a Humanoid re-enables collision on its own
			-- limbs after we set them, which is how the rig ended up occluding its own kart's camera and
			-- standing in the ground probe's path. KartVisual is non-collidable with everything and out
			-- of every cast, the same group grafted bodywork and the flag marshal wear.
			pcall(function()
				d.CollisionGroup = KART_VISUAL_GROUP
			end)
		elseif d:IsA("LuaSourceContainer") then
			d:Destroy()
		elseif d:IsA("IKControl") then
			d:Destroy()
		end
	end
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		hum.AutoRotate = false
		pcall(function()
			hum.EvaluateStateMachine = false
		end)
	end
end

-- Head/limbs only -- the torsos wear the Shirt, and tinting those fights the texture.
local function applyLook(rig: Model, kart: Model)
	local tone = kart:GetAttribute("RiderSkinTone")
	if typeof(tone) == "Color3" then
		for _, d in rig:GetDescendants() do
			if d:IsA("BasePart") and d.Name ~= "HumanoidRootPart" and not d.Name:find("Torso") then
				d.Color = tone
			end
		end
	end
	local shirtTemplate = kart:GetAttribute("RiderShirt")
	if typeof(shirtTemplate) == "string" and #shirtTemplate > 0 then
		local shirt = rig:FindFirstChildOfClass("Shirt")
		if shirt then
			shirt.ShirtTemplate = shirtTemplate
		end
	end
	local pantsTemplate = kart:GetAttribute("RiderPants")
	if typeof(pantsTemplate) == "string" and #pantsTemplate > 0 then
		local pants = rig:FindFirstChildOfClass("Pants")
		if pants then
			pants.PantsTemplate = pantsTemplate
		end
	end
end

local function idleClip(kart: Model, kartId: string): Animation?
	local root = ReplicatedStorage:FindFirstChild("DriverAnimations")
	if not root then
		return nil
	end
	-- Same precedence DriverAnimator resolves a pack by, so a dummy sits the way that kart is driven.
	local attr = kart:GetAttribute("DriverAnims")
	local wanted = if typeof(attr) == "string" and #attr > 0 then attr else kartId
	local pack = root:FindFirstChild(wanted) or root:FindFirstChild(DEFAULT_PACK)
	local clip = pack and pack:FindFirstChild("Idle")
	if clip and clip:IsA("Animation") and clip.AnimationId ~= "" then
		return clip
	end
	warn(`[BotRider] no playable Idle for {kartId} (pack={if pack then pack.Name else "none"})`)
	return nil
end

local function playIdle(rig: Model, kart: Model, kartId: string)
	local clip = idleClip(kart, kartId)
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if not (clip and hum) then
		return
	end
	local animator = hum:FindFirstChildOfClass("Animator")
	if not animator then
		local built = Instance.new("Animator")
		built.Parent = hum
		animator = built
	end
	local ok, track = pcall(function()
		return (animator :: Animator):LoadAnimation(clip :: Animation)
	end)
	if not ok or not track then
		warn(`[BotRider] LoadAnimation failed for {kartId}: {tostring(track)}`)
		return
	end
	-- Idle priority is what beats the Humanoid's Core sit pose; DriverAnimator relies on the same.
	track.Priority = Enum.AnimationPriority.Idle
	track.Looped = true
	track:Play(0)
end

local function buildRider(kart: Model, session: Session): boolean
	local seat = DriverSeat.part(kart)
	local template = rigTemplate(kart, tostring(kart:GetAttribute("KartId")))
	if not (seat and template) then
		return false
	end

	local rig = template:Clone()
	rig.Name = RIG_NAME
	makeInert(rig)
	applyLook(rig, kart)
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	if not (hrp and hrp:IsA("BasePart")) then
		rig:Destroy()
		return false
	end

	-- The layer, on the RIG: LayerVisibilityController reads MatchId off the thing it is hiding.
	-- Set before the tag so its tag listener never sees an unscoped body.
	local layer = kart:GetAttribute("MatchId")
	rig:SetAttribute("MatchId", if typeof(layer) == "string" then layer else "")
	-- Carried over so LayerVisibilityController can exempt OUR driver the way it exempts our kart and
	-- our body: first person hides it, and a transition repainting it would pop it into the lens.
	rig:SetAttribute("OwnerUserId", kart:GetAttribute("OwnerUserId"))

	-- The same sit pose the server mount computes (DriverMount.mount folds the anchor into C0).
	local pose = DriverSeat.poseOf(DriverSeat.marker(kart)) or seat.CFrame
	local sit = pose * CFrame.new(SEAT_OFFSET) * DriverSeat.packOffset(kart)
	hrp.CFrame = sit
	local weld = Instance.new("Weld")
	weld.Name = "KartSeatWeld"
	weld.Part0 = seat
	weld.Part1 = hrp
	weld.C0 = seat.CFrame:Inverse() * sit
	weld.Parent = seat

	rig.Parent = holder()
	CollectionService:AddTag(rig, RIG_TAG)
	session.rig = rig
	-- The LOCAL player's own driver is DriverAnimator's to pose: it loads the full clip set into this
	-- same Animator off rigChanged below, and a second looping Idle here blends against every one of
	-- them. Everyone else's driver has no such owner and idles here.
	if kart:GetAttribute("OwnerUserId") == localPlayer.UserId then
		ownRig = rig
	else
		playIdle(rig, kart, tostring(kart:GetAttribute("KartId")))
	end
	BotRiderController.rigChanged:Fire(kart, rig)

	-- The victory showcase hides a losing kart by attribute and walks the KART's descendants,
	-- which a rider parked outside the kart is not.
	local stash: { [BasePart]: number } = {}
	table.insert(session.conns, kart:GetAttributeChangedSignal("ShowcaseHidden"):Connect(function()
		local hide = kart:GetAttribute("ShowcaseHidden") == true
		for _, d in rig:GetDescendants() do
			if d:IsA("BasePart") then
				if hide then
					stash[d] = stash[d] or d.Transparency
					d.Transparency = 1
				elseif stash[d] then
					d.Transparency = stash[d]
					stash[d] = nil
				end
			end
		end
	end))
	return true
end

local function teardown(kart: Model)
	local session = sessions[kart]
	if not session then
		return
	end
	sessions[kart] = nil
	session.alive = false
	for _, c in session.conns do
		c:Disconnect()
	end
	if session.rig then
		if ownRig == session.rig then
			ownRig = nil
		end
		session.rig:Destroy()
		session.rig = nil
		BotRiderController.rigChanged:Fire(kart, nil)
	end
end

-- Parks instead of spinning: a kart we can't see gets no thread at all, and rescan() below restarts
-- the ones that become visible when the perceived layer moves.
local function startBuild(kart: Model, session: Session)
	if session.building or session.rig or not session.alive then
		return
	end
	if not perceives(MatchLayer.kartLayer(kart)) then
		return
	end
	session.building = true
	task.spawn(function()
		while session.alive and not session.rig and perceives(MatchLayer.kartLayer(kart)) do
			debug.profilebegin("BotRider build")
			local built = buildRider(kart, session)
			debug.profileend()
			if built then
				break
			end
			task.wait(SETTLE_WAIT)
		end
		session.building = false
	end)
end

local function watch(inst: Instance)
	if not inst:IsA("Model") or sessions[inst] then
		return
	end
	local kart = inst
	local session: Session = { rig = nil, conns = {}, alive = true, building = false }
	sessions[kart] = session

	table.insert(session.conns, kart.Destroying:Connect(function()
		teardown(kart)
	end))
	-- Atomic stream-out removes the model without a local Destroying in every engine version;
	-- ancestry is the reliable exit either way.
	table.insert(session.conns, kart.AncestryChanged:Connect(function()
		if not kart:IsDescendantOf(workspace) then
			teardown(kart)
		end
	end))
	-- A stand-in rider is replaced in place once the driver's own avatar publishes.
	table.insert(session.conns, kart:GetAttributeChangedSignal("RiderAvatar"):Connect(function()
		local old = session.rig
		if old then
			session.rig = nil
			if ownRig == old then
				ownRig = nil
			end
			old:Destroy()
			BotRiderController.rigChanged:Fire(kart, nil)
		end
		startBuild(kart, session)
	end))

	startBuild(kart, session)
end

-- Entering a match or switching the spectated layer makes a parked kart's rider ours to draw. One
-- build started per frame: a rig is an R15 clone plus a LoadAnimation, and a whole field becoming
-- perceivable at once (spectate) started every one of them in the frame the transition landed on.
-- Snapshotted because the loop yields and `sessions` grows on a kart arriving.
local rescanning = false
local rescanAgain = false

local function rescan()
	if rescanning then
		-- The layer moved while a pass was still walking; the karts it already visited answered for
		-- the old one. Re-walk rather than drop it.
		rescanAgain = true
		return
	end
	rescanning = true
	task.spawn(function()
		repeat
			rescanAgain = false
			local queued: { Model } = {}
			for kart in sessions do
				if kart.Parent then
					table.insert(queued, kart)
				end
			end
			for _, kart in queued do
				local session = sessions[kart]
				-- Re-read per kart: startBuild asks perceives() again, so a layer that moved on while
				-- this loop was yielding simply parks the rest.
				if session and kart.Parent then
					startBuild(kart, session)
				end
				task.wait()
			end
		until not rescanAgain
		rescanning = false
	end)
end

function BotRiderController:Init() end

function BotRiderController:Start()
	CollectionService:GetInstanceAddedSignal(TAG):Connect(watch)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(function(inst)
		if inst:IsA("Model") then
			teardown(inst)
		end
	end)
	for _, inst in CollectionService:GetTagged(TAG) do
		watch(inst)
	end

	for _, attr in { MatchLayer.VIEW_ATTR, MatchLayer.KART_ATTR } do
		localPlayer:GetAttributeChangedSignal(attr):Connect(rescan)
	end
end

return BotRiderController
