--!strict
--@title: DummyRider
--[[@description:
	Puts a rider in a training dummy's kart: a jointed R15 seated through the SAME server mount the
	players go through (Lifecycle/DriverMount), playing that kart's own Idle clip.

	Server-side on purpose. A player's rider is animated by their OWN client (DriverAnimator), and a
	dummy has no client — so the track is loaded on the rig's Animator here, where it replicates and
	every player sees the same pose. The one thing that CANNOT be done from here is killing the clip's
	baked root motion: a Motor6D Transform written on the server never reaches a client, which
	evaluates the animation itself. Controllers/Lobby/World/TrainingDummyRider does that half.

	Pure helper: no Init/Start, required by TrainingDummyService. ]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DriverMount = require(script.Parent.Parent.KartService.Lifecycle.DriverMount)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local DummyRider = {}

DummyRider.TAG = "TrainingDummyRider"

local RIG_NAME = "_DummyRider"
local DEFAULT_PACK = "Kart4" -- the fallback DriverAnimator and GarageDriver both use

-- The rider body. Deliberately NOT Players:CreateHumanoidModelFromUserId: that hands back the 16 body
-- parts and their RigAttachments with no joints at all, so the Idle would load, advance and pose
-- nothing — the failure GarageDriver.buildRig documents. Assets.Rigs is where this game keeps its
-- jointed R15s; prefer one named for this kart, else take any, so reorganising that folder can't
-- silently leave every dummy empty again.
-- `wanted` overrides the kart-name match: race bots roll a rig per persona, so a grid isn't eight
-- copies of one avatar.
local function rigTemplate(kartId: string, wanted: string?): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local rigs = assets and assets:FindFirstChild("Rigs")
	if not rigs then
		return nil
	end
	local exact: Model? = nil
	local any: Model? = nil
	for _, d in rigs:GetDescendants() do
		if d:IsA("Model") and d:FindFirstChildOfClass("Humanoid") and d:FindFirstChild("HumanoidRootPart") then
			any = any or d
			if d.Name == (wanted or kartId) then
				exact = d
			end
		end
	end
	return exact or any
end

-- A dummy's rider is scenery: it must not collide with the kart it sits in, weigh anything, block an
-- ability's raycast or answer a touch. The state machine goes with it — a dummy gets rammed and
-- tipped, and a live Humanoid would try to stand up out of the seat or ragdoll while it happens.
local function makeInert(rig: Model)
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = false -- DriverMount welds the HRP; an anchored limb can't be posed
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
		elseif d:IsA("LuaSourceContainer") then
			d:Destroy() -- Animate would put the default idle up against the kart's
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
	if hrp then
		(hrp :: BasePart).Anchored = false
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
	warn(`[DummyRider] no playable Idle for {kartId} (pack={if pack then pack.Name else "none"})`)
	return nil
end

local function playIdle(rig: Model, kart: Model, kartId: string)
	local clip = idleClip(kart, kartId)
	local hum = rig:FindFirstChildOfClass("Humanoid")
	local animator = hum and hum:FindFirstChildOfClass("Animator")
	if not (clip and animator) then
		return
	end
	local ok, track = pcall(function()
		return (animator :: Animator):LoadAnimation(clip :: Animation)
	end)
	if not ok or not track then
		warn(`[DummyRider] LoadAnimation failed for {kartId}: {tostring(track)}`)
		return
	end
	-- Idle priority is what beats the Humanoid's Core sit pose; DriverAnimator relies on the same.
	track.Priority = Enum.AnimationPriority.Idle
	track.Looped = true
	track:Play(0)
end

export type Look = { skinTone: Color3?, shirt: string?, pants: string? }

-- Repaint a rider over whatever its rig shipped with. Only three rigs exist, so a race bot's rolled
-- skin tone is most of what keeps a grid from being the same person eight times. Head/limbs only --
-- the torsos wear the Shirt, and tinting those fights the texture.
local function applyLook(rig: Model, look: Look)
	if look.skinTone then
		for _, d in rig:GetDescendants() do
			if d:IsA("BasePart") and d.Name ~= "HumanoidRootPart" and not d.Name:find("Torso") then
				d.Color = look.skinTone
			end
		end
	end
	if look.shirt then
		local shirt = rig:FindFirstChildOfClass("Shirt")
		if shirt then
			shirt.ShirtTemplate = look.shirt
		end
	end
	if look.pants then
		local pants = rig:FindFirstChildOfClass("Pants")
		if pants then
			pants.PantsTemplate = look.pants
		end
	end
end

-- Parented ALONGSIDE the kart rather than inside it, which matters more here than it looks: Spawn's
-- build pass unanchors every BasePart under a kart and WeldConstraints it to Body, and a rider caught
-- by that would have its limbs welded rigid — the clip would play and pose nothing.
--
-- ...but in the scene's Riders folder, not next to the kart in Karts: everything watching a scene reads
-- every Model in Karts AS a kart, and a rider has no OwnerUserId, so four dummies meant four
-- "[KartController] never got OwnerUserId" warnings on every client. Riders is torn down with the scene
-- like any other subfolder.
--
-- NOT Props, which is where this used to sit: AbilitySweep.purge ClearAllChildren()s the ability
-- folders (VFX/SFX/Props) at PostRace, so every bot's driver was destroyed one beat before the podium
-- posed its kart — and destroyed again locally by each client's own sweep. The victory shot was a
-- formation of empty karts. A driver is not an ability prop; it needs a folder the sweep doesn't own.
-- `prebuilt` is a ready rig to clone INSTEAD of an Assets.Rigs template — a race bot's real avatar,
-- assembled off-thread by BotIdentity. Cloned, never taken: mounting welds and repaints it, and the
-- template stays clean for whatever else the caller does with it.
function DummyRider.seat(kart: Model, kartId: string, rigName: string?, look: Look?, prebuilt: Model?): Model?
	local seat = kart:FindFirstChildOfClass("Seat")
	local template = prebuilt or rigTemplate(kartId, rigName)
	local layer = kart:GetAttribute("MatchId")
	local holder = MatchScene.subFolder(if typeof(layer) == "string" then layer else "", "Riders") or kart.Parent
	if not (seat and template and holder) then
		warn(`[DummyRider] cannot seat in {kart.Name}: seat={seat ~= nil} rig={template ~= nil}`)
		return nil
	end

	local rig = template:Clone()
	rig.Name = RIG_NAME
	makeInert(rig)
	-- A real avatar already IS the person; repainting it would strip the face and skin it arrived
	-- with. The look is for the authored rigs, which are three shared bodies.
	if look and not prebuilt then
		applyLook(rig, look)
	end
	-- The layer, on the RIG. Client layer scoping (LayerVisibilityController) reads MatchId off the
	-- thing it is hiding, and a rider parked in Riders/ rather than inside the kart carried none — so
	-- every other match's drivers sat visible in mid-air on karts we had already hidden.
	rig:SetAttribute("MatchId", if typeof(layer) == "string" then layer else "")
	rig.Parent = holder

	if not DriverMount.mount(seat, rig) then
		-- Said out loud. A failed mount destroys the rig, so the symptom is a kart with a name plate and
		-- nobody in it — and until now the server had nothing to say about why. Both inputs are named:
		-- a prebuilt avatar arrives from BotIdentity and can be shaped differently to an authored rig.
		warn(`[DummyRider] mount refused for {kart.Name} (kartId={kartId}, rig={template.Name}, `
			.. `prebuilt={prebuilt ~= nil}); that kart races empty`)
		rig:Destroy()
		return nil
	end
	playIdle(rig, kart, kartId)
	-- The client pins this rig's root joint each frame; tagged rather than found by name so it can be
	-- picked up as it streams in without walking the world.
	CollectionService:AddTag(rig, DummyRider.TAG)

	-- The rider is not a child of the kart, so nothing follows the kart for free. Both of these are
	-- that: the victory showcase hides a losing kart by attribute and the client walks the KART's
	-- descendants, which a rider parked outside the kart is not -- so a cut racer's driver would sit in the
	-- winner's shot on an invisible kart.
	local stash: { [BasePart]: number } = {}
	kart:GetAttributeChangedSignal("ShowcaseHidden"):Connect(function()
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
	end)
	kart.Destroying:Connect(function()
		rig:Destroy()
	end)
	return rig
end

return DummyRider
