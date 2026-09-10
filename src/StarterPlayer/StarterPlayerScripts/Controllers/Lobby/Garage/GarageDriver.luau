--!nonstrict
--@title: GarageDriver
--[[@description:
	Sits the local player's avatar in the focused showroom kart, playing that kart's Idle clip.
	Mirrors DriverAnimator's pack resolution (`DriverAnims` attribute, else kart id, else default)
	AND its seating chain (DriverMount's mount offset + the root-motion lock), so the podium shows the
	pose you actually race in. ONE rig is built and reused across switches, from the SAME published
	avatar every other client draws for this player — there is often no live character to clone.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local DriverSeat = require(ReplicatedStorage.Scripts.Kart.Util.DriverSeat)
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Log = require(ReplicatedStorage.Scripts.Log)
local AnimKit = require(ReplicatedStorage.Scripts.AnimKit)

local GarageDriver = {}

-- Where PlayerRider publishes this account's avatar (Training/DummyRider owns the folder).
local AVATAR_FOLDER = "BotRigs"

-- A locked kart wears BOTH halves of GarageShowroom's silhouette: the tint baked into its parts
-- (applyShadow) and an occluded Highlight over the top. The driver has to wear both too, or the two
-- disagree — the bake is what keeps the body black while an ability preview switches every Highlight
-- off, which is when a Highlight-only driver used to pop back to full colour on a still-black kart.
local LOCKED_TINT = Color3.fromRGB(0, 0, 0)

local rig: Model? = nil -- the one reused mannequin; declared here because the locked look mutates it

local lockedNow = false
-- The showroom's Highlight switch, mirrored so a re-seat mid-preview doesn't hand the driver an
-- outline the karts don't have.
local highlightsOn = true

-- Reversible twin of GarageShowroom.applyShadow: the kart can bake its silhouette in and forget it
-- (every skin swap clones a fresh model), but ONE rig is reused across karts, so each mutation is
-- paired with the undo that puts the shirt / PBR / accessory art back on the next owned kart.
local shadowUndo: { () -> () } = {}
local shadowed = false

local function shade(model: Model)
	if shadowed then
		return
	end
	shadowed = true
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local color, material, reflectance = d.Color, d.Material, d.Reflectance
			d.Color = Cfg.SHADOW_TINT
			d.Material = Enum.Material.SmoothPlastic
			d.Reflectance = 0
			table.insert(shadowUndo, function()
				d.Color, d.Material, d.Reflectance = color, material, reflectance
			end)
			-- An accessory mesh carries its art here, and the texture beats Color.
			if d:IsA("MeshPart") and d.TextureID ~= "" then
				local id = d.TextureID
				if pcall(function()
					(d :: MeshPart).TextureID = ""
				end) then
					table.insert(shadowUndo, function()
						(d :: MeshPart).TextureID = id
					end)
				end
			end
		elseif d:IsA("Decal") or d:IsA("Texture") then
			local t = d.Transparency
			d.Transparency = 1
			table.insert(shadowUndo, function()
				d.Transparency = t
			end)
		elseif d:IsA("SurfaceAppearance") or d:IsA("Clothing") or d:IsA("ShirtGraphic") then
			local parent = d.Parent
			d.Parent = nil -- parked, not destroyed (the kart's applyShadow can destroy: fresh clone)
			table.insert(shadowUndo, function()
				d.Parent = parent
			end)
		end
	end
end

local function unshade()
	for i = #shadowUndo, 1, -1 do
		shadowUndo[i]()
	end
	table.clear(shadowUndo)
	shadowed = false
end

-- Drop the undo list without running it: its closures hold the parts of a rig that is going away, and
-- a stale `shadowed` would make the NEXT rig skip its own bake and sit in colour on a black kart.
local function forgetShadow()
	table.clear(shadowUndo)
	shadowed = false
end

local function applyLockedLook()
	local model = rig
	if not model then
		return
	end
	if lockedNow then
		shade(model)
	else
		unshade()
	end
	local hl = model:FindFirstChild("GarageLockedTint") :: Highlight?
	if lockedNow and not hl then
		hl = Instance.new("Highlight")
		hl.Name = "GarageLockedTint"
		hl.DepthMode = Enum.HighlightDepthMode.Occluded
		hl.FillColor = LOCKED_TINT
		hl.FillTransparency = 0
		hl.OutlineColor = LOCKED_TINT
		hl.OutlineTransparency = 1
		hl.Adornee = model
		hl.Parent = model
	end
	if hl then
		hl.Enabled = lockedNow and highlightsOn
	end
end

local DEFAULT_PACK = "Kart4" -- same fallback DriverAnimator uses

-- The podium must reproduce the RACE sit pose exactly, so it runs the same two-step chain rather than
-- a lookalike of its own (it used to seat at a single Garage_DriverSeatFix of (0,1.6,0), which is
-- neither of these numbers — the podium showed a pose nobody ever drove in):
--   1. HRP onto the seat at DriverMount's KartSeatWeld C0.
--   2. Root joint (HRP->LowerTorso) pinned to Kart_DriverSeatFix, which both kills the clip's baked
--      root motion and seats the body. Without this the garage let the root motion play, so the
--      driver drifted around the chair.
-- Both are read live from the same workspace attributes DriverMount/DriverAnimator use, so dialing
-- one dials the podium too.
local MOUNT_OFFSET_ATTR = "Kart_DriverMountOffset"
local MOUNT_OFFSET_DEFAULT = Vector3.new(0, 1.5, 0) -- DriverMount.SEAT_OFFSET
local SEAT_FIX_ATTR = "Kart_DriverSeatFix"
local SEAT_FIX_DEFAULT = Vector3.zero -- DriverAnimator.SEAT_FIX_DEFAULT; see the note there on why

local function vec(attr: string, fallback: Vector3): Vector3
	local v = Workspace:GetAttribute(attr)
	return if typeof(v) == "Vector3" then v else fallback
end

local function mountOffset(): Vector3
	return vec(MOUNT_OFFSET_ATTR, MOUNT_OFFSET_DEFAULT)
end

-- A pack whose driver isn't in the usual sit pose (Skate stands) carries its own SeatFix and
-- wins over the global dial, same precedence DriverAnimator uses.
local PACK_SEAT_FIX_ATTR = "SeatFix"
local PACK_SEAT_ROT_ATTR = "SeatRot"
local activePack: Folder? = nil

-- A pack with a parked pose (DriverSeat's PushFix/PushRot -- the Shopping Cart's driver stands behind
-- it while stopped) shows THAT on the podium: the showroom kart never moves, and the riding pose
-- parked the driver in the middle of the trolley.
local function packVec(attr: string): Vector3?
	local v = activePack and activePack:GetAttribute(attr)
	return if typeof(v) == "Vector3" then v else nil
end

local function poseAttrs(): (string, string)
	if packVec(DriverSeat.PushFixAttr) then
		return DriverSeat.PushFixAttr, DriverSeat.PushRotAttr
	end
	return PACK_SEAT_FIX_ATTR, PACK_SEAT_ROT_ATTR
end

local function seatFix(): Vector3
	local fixAttr = poseAttrs()
	return packVec(fixAttr) or vec(SEAT_FIX_ATTR, SEAT_FIX_DEFAULT)
end

-- Euler degrees (YXZ) for a driver who doesn't face the way the seat does; see DriverAnimator.
local function seatRot(): CFrame
	local _, rotAttr = poseAttrs()
	local r = packVec(rotAttr)
	if not r then
		return CFrame.identity
	end
	return CFrame.fromEulerAnglesYXZ(math.rad(r.X), math.rad(r.Y), math.rad(r.Z))
end

-- The Root joint carries the seat fix; grabbing it once per rig keeps step() cheap. Matches
-- DriverAnimator.findRootJoint: a Motor6D on legacy rigs, an AnimationConstraint on constraint-driven
-- avatars (what Roblox ships now — 0 Motor6Ds, 15 AnimationConstraints). Both expose `.Transform`.
-- A Motor6D-only lookup returns nil on a modern avatar and the podium's root lock never runs.
local function rootMotor(model: Model): any
	local hrp = model:FindFirstChild("HumanoidRootPart")
	if not hrp then
		return nil
	end
	for _, d in model:GetDescendants() do
		if d:IsA("Motor6D") and d.Part0 == hrp then
			return d
		elseif d:IsA("AnimationConstraint") then
			local a0, a1 = d.Attachment0, d.Attachment1
			if (a0 and a0.Parent == hrp) or (a1 and a1.Parent == hrp) then
				return d
			end
		end
	end
	return nil
end

-- The SeatAnchor / Seat part itself, not a cached CFrame: the podium kart spins, so the pose has to
-- be re-read every frame.
local seatRef: Instance? = nil
local root: any = nil -- Motor6D or AnimationConstraint; see rootMotor
local track: AnimationTrack? = nil
local book: AnimKit.Book? = nil
local building = false
local detached = false
-- Where the driver should currently be sitting. show() writes it; the async avatar build reads it on
-- completion, so a build that started for one kart still lands on whatever is focused by the time it
-- finishes instead of being thrown away.
local pendingKart: Model? = nil
local pendingId: string? = nil

local function packFor(kart: Model, kartId: string): Folder?
	local root = ReplicatedStorage:FindFirstChild("DriverAnimations")
	if not root then
		return nil
	end
	local attr = kart:GetAttribute("DriverAnims")
	local wanted = if typeof(attr) == "string" and #attr > 0 then attr else kartId
	return (root:FindFirstChild(wanted) or root:FindFirstChild(DEFAULT_PACK)) :: Folder?
end

-- Sit pose: the kart's SeatAnchor, else its Seat part — the same resolution DriverMount uses, so the
-- podium and the race agree. DriverSeat rejects an anchor that isn't on the kart (Kart1 shipped one
-- ~800 studs away), which is why this can trust it now.
local function seatMarker(kart: Model): Instance?
	return DriverSeat.marker(kart) or kart:FindFirstChild("Body", true)
end

-- Where the idle loop had got to when it was last torn down. Module-level on purpose: detach() stops
-- the track long BEFORE the new kart exists, so a playhead read at play time would always be nil and
-- the driver would snap back to frame 0 on every model-skin swap.
local lastIdleTime = 0

local function stopTrack()
	if track then
		if track.IsPlaying and track.Length > 0 then
			lastIdleTime = track.TimePosition
		end
		-- Released, not stopped: the mannequin outlives every kart swap in the ring, so a merely
		-- stopped idle stayed a live child of its Animator once per kart the player browsed past.
		if book then
			book.release(0)
			book = nil
		end
		track = nil
	end
end

-- Free-standing mannequin: nothing collides or blocks a raycast, and the state machine is off so the
-- Humanoid can't try to stand, fall or ragdoll while it's parked on a podium.
--
-- ONLY the root is anchored, and step() re-syncs it to the seat each frame. The limbs must stay
-- unanchored or their Motor6Ds can't pose them and the Idle clip does nothing. (A weld to the seat
-- would also carry the rig, but only via the physics solver — a frame behind the turntable's PivotTo,
-- which reads as the driver sliding around in the seat while the kart spins.)
-- AnimationConstraint counts: since AvatarJointUpgrade a real avatar has ZERO Motor6D and animates
-- perfectly off constraints, so a Motor6D-only count called every working mannequin jointless.
local function jointCount(model: Model): number
	local n = 0
	for _, d in model:GetDescendants() do
		if d:IsA("Motor6D") or d:IsA("AnimationConstraint") then
			n += 1
		end
	end
	return n
end

-- BotRigs FIRST. PlayerRider publishes this account's avatar there at join and stows the real body
-- whenever it is drawn, so player.Character is nil for most of a session — and the published rig is
-- also the exact body the rest of the world sees in the seat. It ships neutered (no Animate script, no
-- IK aimed at another kart), so the clone needs no cleanup of its own.
--
-- The live character is the fallback, kept because it is the one rig proven jointed. Last is
-- CreateHumanoidModelFromUserId, which hands back the 16 body parts and their 30 RigAttachments but no
-- Motor6Ds at all, and BuildRigFromAttachments does not fill them in — so the idle track loaded,
-- played and advanced while posing nothing, which is exactly what the podium showed. makeInert rebuilds
-- the skeleton in that case; the joint count is logged either way, because a jointless rig is silent by
-- nature.
local function buildRig(): Model?
	local player = Players.LocalPlayer
	local published = ReplicatedStorage:FindFirstChild(AVATAR_FOLDER)
	local avatar = published and published:FindFirstChild(`Avatar{player.UserId}`)
	if avatar and avatar:IsA("Model") then
		local ok, clone = pcall(function()
			return (avatar :: Model):Clone()
		end)
		if ok and clone then
			Log.print(`[GarageDriver] rig from the published avatar ({jointCount(avatar :: Model)} joints on the source)`)
			return clone
		end
		warn(`[GarageDriver] published avatar clone failed ({tostring(clone)}); falling back to the live character`)
	end
	local char = player.Character
	if char and char:FindFirstChildOfClass("Humanoid") then
		char.Archivable = true
		local ok, clone = pcall(function()
			return char:Clone()
		end)
		if ok and clone then
			Log.print(`[GarageDriver] rig from live character clone ({jointCount(char)} joints on the source)`)
			for _, d in clone:GetDescendants() do
				if d:IsA("LuaSourceContainer") then
					d:Destroy() -- Animate would put the default idle up against the kart one
				elseif d:IsA("IKControl") then
					-- Cloned off a player who is ON a kart, these are DriverGripIK's. Clone keeps their
					-- Target/Pole pointing at the ORIGINAL kart's attachments, so the mannequin's arms
					-- solve toward a kart on the other side of the map.
					d:Destroy()
				end
			end
			return clone
		end
		warn(`[GarageDriver] character clone failed ({tostring(clone)}); falling back to the avatar API`)
	else
		warn(`[GarageDriver] no published avatar and no live character (char={char ~= nil}); falling back to the avatar API, which ships no skeleton`)
	end
	local ok, model = pcall(function()
		return Players:CreateHumanoidModelFromUserId(player.UserId)
	end)
	if not ok or not model then
		warn(`[GarageDriver] CreateHumanoidModelFromUserId failed: {tostring(model)}`)
		return nil
	end
	return model
end

-- The standard R15 skeleton: {joint, parent part, child part}. The joint's name is also the name of the
-- RigAttachment that both parts carry, which is what makes the pose recoverable.
local R15_JOINTS = {
	{ "Root", "HumanoidRootPart", "LowerTorso" },
	{ "Waist", "LowerTorso", "UpperTorso" },
	{ "Neck", "UpperTorso", "Head" },
	{ "LeftShoulder", "UpperTorso", "LeftUpperArm" },
	{ "LeftElbow", "LeftUpperArm", "LeftLowerArm" },
	{ "LeftWrist", "LeftLowerArm", "LeftHand" },
	{ "RightShoulder", "UpperTorso", "RightUpperArm" },
	{ "RightElbow", "RightUpperArm", "RightLowerArm" },
	{ "RightWrist", "RightLowerArm", "RightHand" },
	{ "LeftHip", "LowerTorso", "LeftUpperLeg" },
	{ "LeftKnee", "LeftUpperLeg", "LeftLowerLeg" },
	{ "LeftAnkle", "LeftLowerLeg", "LeftFoot" },
	{ "RightHip", "LowerTorso", "RightUpperLeg" },
	{ "RightKnee", "RightUpperLeg", "RightLowerLeg" },
	{ "RightAnkle", "RightLowerLeg", "RightFoot" },
}

-- Last resort when the avatar API hands back a body with no skeleton: the parts DO ship their 30
-- RigAttachments, which is every number a Motor6D needs, so the joints can be rebuilt from them.
-- Humanoid:BuildRigFromAttachments() is meant to do exactly this and returns without doing it here.
local function buildJoints(model: Model): number
	local made = 0
	for _, j in R15_JOINTS do
		local name, parentName, childName = j[1], j[2], j[3]
		local parent = model:FindFirstChild(parentName)
		local child = model:FindFirstChild(childName)
		if parent and child and parent:IsA("BasePart") and child:IsA("BasePart") and not child:FindFirstChild(name) then
			local a0 = parent:FindFirstChild(name .. "RigAttachment")
			local a1 = child:FindFirstChild(name .. "RigAttachment")
			if a0 and a1 and a0:IsA("Attachment") and a1:IsA("Attachment") then
				local m = Instance.new("Motor6D")
				m.Name = name
				m.Part0 = parent
				m.Part1 = child
				m.C0 = (a0 :: Attachment).CFrame
				m.C1 = (a1 :: Attachment).CFrame
				m.Parent = child
				made += 1
			end
		end
	end
	return made
end

local function makeInert(model: Model)
	local hrp = model:FindFirstChild("HumanoidRootPart")
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = d == hrp
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
			d.CastShadow = false
		end
	end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		pcall(function()
			hum.EvaluateStateMachine = false
		end)
		hum.PlatformStand = true
	end

	local joints = jointCount(model)
	if joints == 0 and hum then
		pcall(function()
			hum:BuildRigFromAttachments()
		end)
		joints = jointCount(model)
		if joints == 0 then
			joints = buildJoints(model)
			Log.print(`[GarageDriver] rig had no skeleton; rebuilt {joints} joints from its RigAttachments`)
		end
	end
	if joints == 0 then
		warn("[GarageDriver] rig has no animatable joints — the idle will play and advance but pose nothing")
	else
		Log.print(`[GarageDriver] rig ready: {joints} joints`)
	end
end

-- Every reason the podium driver can end up posed but motionless, said out loud — these all used to be
-- silent returns, which is indistinguishable in a published game from an animation that is pending
-- moderation (that one loads and plays fine, it just never gets a Length). Reported once per asset id.
local clipReported: { [string]: boolean } = {}
local function verifyClip(t: AnimationTrack, id: string, label: string)
	if id == "" or clipReported[id] then
		return
	end
	task.spawn(function()
		local deadline = os.clock() + 5 -- generous: a cold asset fetch on a slow client is not a failure
		while os.clock() < deadline do
			if t.Length > 0 then
				if not clipReported[id] then
					clipReported[id] = true
					Log.print(`[GarageDriver] OK {label} {id} ({string.format("%.2f", t.Length)}s)`)
				end
				return
			end
			task.wait(0.25)
		end
		if not clipReported[id] then
			clipReported[id] = true
			warn(`[GarageDriver] UNPLAYABLE {label} {id} — loaded but still has no length after 5s; the asset is pending moderation or is not owned by this place's creator`)
		end
	end)
end

-- Second-stage probe, for when verifyClip says the asset is fine but nothing visibly moves. Splits the
-- remaining causes apart in a published server: whether the playhead ADVANCES (a stalled track reads as
-- a dead asset but isn't), whether the Animator is actually posing joints, and the rig facts that stop
-- it from doing so. `posedJoints` counts 1 for step()'s own root pin, so >1 means the clip is driving
-- the body and the fault is downstream (visibility/scale/camera). Once per session: a diagnostic, not a
-- monitor.
local motionChecked = false
local function motionCheck(model: Model, t: AnimationTrack, label: string)
	if motionChecked then
		return
	end
	motionChecked = true
	task.spawn(function()
		task.wait(1)
		local hum = model:FindFirstChildOfClass("Humanoid")
		local animator = hum and hum:FindFirstChildOfClass("Animator")
		local before = t.TimePosition
		task.wait(0.5)
		local posed = 0
		for _, d in model:GetDescendants() do
			if d:IsA("Motor6D") and d.Transform ~= CFrame.identity then
				posed += 1
			end
		end
		local _, evalSM = pcall(function()
			return hum and hum.EvaluateStateMachine
		end)
		Log.printf(
			"[GarageDriver] motion %s | playing=%s advancing=%s (%.2f->%.2f len=%.2f) weight=%.2f speed=%.2f | tracks=%d posedJoints=%d | inWorkspace=%s scale=%.2f evalSM=%s platformStand=%s parent=%s",
			label, tostring(t.IsPlaying), tostring(t.TimePosition > before), before, t.TimePosition, t.Length,
			t.WeightCurrent, t.Speed,
			animator and #animator:GetPlayingAnimationTracks() or -1, posed,
			tostring(model:IsDescendantOf(workspace)), model:GetScale(), tostring(evalSM),
			tostring(hum and hum.PlatformStand), tostring(model.Parent and model.Parent:GetFullName()))
	end)
end

local function playIdle(kart: Model, kartId: string)
	-- stopTrack banks the playhead first (including the one detach() stopped a moment ago), so a
	-- model-skin swap reloads the idle and picks it up where it left off rather than restarting.
	stopTrack()
	local resumeAt = lastIdleTime
	local model = rig
	if not model then
		return
	end
	local pack = packFor(kart, kartId)
	activePack = pack
	if not pack then
		warn(`[GarageDriver] no anim pack for {kartId}: ReplicatedStorage.DriverAnimations is missing, or has neither {kartId} nor {DEFAULT_PACK}`)
		return
	end
	local clip = pack:FindFirstChild("Idle")
	if not (clip and clip:IsA("Animation")) then
		warn(`[GarageDriver] pack '{pack.Name}' has no Idle Animation`)
		return
	end
	if (clip :: Animation).AnimationId == "" then
		warn(`[GarageDriver] pack '{pack.Name}' Idle has an empty AnimationId`)
		return
	end
	local animator = AnimKit.animatorOf(model)
	if not animator then
		warn("[GarageDriver] driver rig has no Animator; idle skipped")
		return
	end
	local b = AnimKit.book(animator)
	local t = b.load(clip :: Animation)
	if not t then
		warn(`[GarageDriver] LoadAnimation failed for {pack.Name}.Idle`)
		return
	end
	book = b
	verifyClip(t, (clip :: Animation).AnimationId, `{pack.Name}.Idle`)
	-- Idle priority beats the Humanoid's Core sit pose, same as DriverAnimator relies on.
	t.Priority = Enum.AnimationPriority.Idle
	t.Looped = true
	t:Play(0.1)
	motionCheck(model, t, `{pack.Name}.Idle`)
	if resumeAt > 0 then
		-- Only lands once the clip's length is known; TimePosition on a track that hasn't loaded yet is
		-- discarded, which is why this waits for Length rather than writing it straight after Play.
		task.spawn(function()
			if t.Length <= 0 then
				t:GetPropertyChangedSignal("Length"):Wait()
			end
			if track == t and t.Length > 0 then
				t.TimePosition = resumeAt % t.Length
			end
		end)
	end
	track = t
end

local function seat(kart: Model, kartId: string)
	local model = rig
	local hrp = model and model:FindFirstChild("HumanoidRootPart") :: BasePart?
	local sp = seatMarker(kart)
	local pose = DriverSeat.poseOf(sp)
	if not (model and hrp and sp and pose) then
		warn(`[GarageDriver] cannot seat in {kart.Name} ({kartId}): rig={model ~= nil} hrp={hrp ~= nil} seatMarker={sp ~= nil} pose={pose ~= nil}`)
		return
	end
	-- Parent ALONGSIDE the kart, not inside it: a skin swap does pad.kart:Destroy(), which would take
	-- a rig parented under the kart down with it and force a full ~1.1s avatar rebuild on every swap.
	local holder = kart.Parent
	if not holder then
		return
	end
	model.Parent = holder
	detached = false

	-- Face the same way as the seat; the Idle clip carries the rest of the pose.
	seatRef = sp
	hrp.CFrame = pose * CFrame.new(mountOffset() * model:GetScale())
	-- Read off the MODEL, not re-derived from ownership: placeKart bakes the answer into GarageLocked
	-- and it accounts for the model skin being shown too (GarageShowroom.lockedFor). Asking `do I own
	-- this kart` here is what put a full-colour driver on the black silhouette of a locked SKIN
	-- previewed on a kart the player already owns — the ordinary case for browsing the skin rail.
	lockedNow = kart:GetAttribute("GarageLocked") == true
	applyLockedLook()
	playIdle(kart, kartId)
end

-- Follow the karts' Highlight switch. The baked tint is deliberately NOT touched: the karts keep
-- theirs through a preview, so the body keeps its own.
function GarageDriver.setLockedEnabled(on: boolean)
	highlightsOn = on
	applyLockedLook()
end

-- Park the driver without destroying it: the kart it sits in is about to be destroyed (skin swap,
-- roster rebuild) and a rig pinned to a dead Seat would hang frozen in mid-air over the empty podium
-- until something re-seats it. Keeping the rig avoids the ~1.1s avatar rebuild.
function GarageDriver.detach()
	seatRef = nil
	pendingKart, pendingId = nil, nil
	stopTrack()
	if rig then
		detached = true
		rig.Parent = nil -- we still hold the reference, so seat() can drop it straight back in
	end
end

-- Re-pin the driver to its seat. Called from GarageShowroom.step AFTER positionKart, so the rig lands
-- on the kart's final pose for the frame and the spin shows no lag.
function GarageDriver.step()
	local model, sp = rig, seatRef
	if not (model and sp and sp.Parent) then
		return
	end
	local pose = DriverSeat.poseOf(sp)
	local scale = model:GetScale()
	local hrp = model:FindFirstChild("HumanoidRootPart") :: BasePart?
	if hrp and pose then
		-- Scale the offset too: ability previews (GiantMode/MiniMode) scale kart and driver together.
		-- The seat fix rides HERE rather than on the root joint, for the same reason DriverAnimator
		-- moved it onto the weld: an AnimationConstraint rig (what avatars are now) discards a
		-- Transform written to its root, so the podium showed the pose unmoved at any SeatFix.
		hrp.CFrame = pose
			* CFrame.new((mountOffset() + seatFix()) * scale)
			* seatRot()
	end
	-- Same root-motion lock the race runs. Written every frame AFTER the animator's own write, which
	-- is what makes it win — see DriverAnimator's RenderStepped for the ordering rationale.
	if not root or root.Parent ~= model then
		root = rootMotor(model)
	end
	if root then
		-- Identity, not the seat fix: that moved onto the HRP above. What's left here is killing the
		-- idle clip's baked root motion, and it only lands on a legacy Motor6D rig anyway.
		root.Transform = CFrame.identity
	end
end

-- Safe to call on every focus/skin change.
function GarageDriver.show(kart: Model?, kartId: string?)
	if not (kart and kartId) then
		return
	end
	pendingKart, pendingId = kart, kartId

	-- A parentless rig is a corpse from a previous garage session (clear() destroyed it) — build fresh.
	-- A detached one is ours, parked between karts, and gets re-seated instead.
	if rig and not rig.Parent and not detached then
		rig = nil
	end
	if rig then
		seat(kart, kartId)
		return
	end
	if building then
		return -- a build is already in flight; it'll seat into pendingKart when it lands
	end
	building = true
	task.spawn(function()
		local model = buildRig()
		building = false
		if not model then
			return
		end
		-- Seat into whatever is CURRENT, not the kart this build started for — the focus may have moved
		-- or the model been swapped while the avatar loaded. Only a cleared/closed garage drops it.
		local target, targetId = pendingKart, pendingId
		if not (target and targetId and target.Parent) then
			model:Destroy()
			return
		end
		model.Name = "_GarageDriver"
		makeInert(model)
		forgetShadow()
		rig = model
		seat(target, targetId)
	end)
end

function GarageDriver.clear()
	pendingKart, pendingId = nil, nil
	seatRef = nil
	detached = false
	stopTrack()
	forgetShadow()
	lockedNow = false
	if rig then
		rig:Destroy()
		rig = nil
	end
end

return GarageDriver
