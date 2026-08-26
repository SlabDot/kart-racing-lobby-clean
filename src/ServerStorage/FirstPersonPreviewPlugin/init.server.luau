--!nonstrict
-- nonstrict: Studio plugin; `plugin` + plugin APIs aren't in Luau's strict defs.
--[[
	First Person Preview — Roblox Studio plugin.

	Sits the Studio camera exactly where KartCamera puts the cockpit lens, so a kart's
	`FirstPersonEye` attachment can be placed by looking through it instead of by guessing at
	numbers. Seats a posed driver rig showing the hands the player actually sees, and blanks the
	parts tagged `FPHide`.

	Buttons:
	  * Preview  — toggle. Pins the camera to the selected kart's FirstPersonEye for a second at
	               that kart's real FOV, then hands the viewport back, with an arms-only driver
	               seated and animating and the FPHide parts blanked. Toggle again to recentre.
	  * Set Eye  — commit the kart's eye: from its dragged EyeMarker if it has one, else from
	               where the Studio camera is. Works on a Workspace copy -- it writes the
	               ReplicatedStorage template of the same name.

	Everything it builds lives under Workspace._FirstPersonPreview and is deleted on exit.

	Install: right-click this script in ServerStorage -> Save as Local Plugin, then restart
	Studio. A "First Person" toolbar appears. Studio-only; nothing requires it at runtime.

	See docs/first-person.md.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Selection = game:GetService("Selection")
local Workspace = game:GetService("Workspace")

local EYE_NAME = "FirstPersonEye"
-- The audit lineup's draggable ball. Where one exists it OUTRANKS the attachment: in the lineup the
-- marker is the thing you position, and the attachment is only the committed result.
local MARKER_NAME = "EyeMarker"
local HIDE_TAG = "FPHide"
local SCRATCH = "_FirstPersonPreview"
local RIG_SOURCE = { "Assets", "Rigs", "RocketGunners", "Kart1" } -- clean full-size R15; see docs
local IDLE_CLIP = "Idle"
local DEFAULT_PACK = "Kart4" -- DriverAnimator's fallback

-- KartCamera's own numbers, for a preview that matches what ships. FALLBACK_FOV is IDLE_FOV +
-- FIRST_FOV_BONUS: the lens at a standstill, which is the pose an eye is authored against.
local FALLBACK_FOV = 74
local MOUNT_OFFSET = Vector3.new(0, 1.5, 0) -- DriverMount.SEAT_OFFSET: HRP above the seat
-- Seconds the camera is pinned to the eye before the viewport is handed back. Studio's Edit camera
-- controller rewrites the camera every render frame, so a one-shot write is undone before it is ever
-- drawn -- it has to be held to land at all. Held forever it fights every attempt to look around, so
-- it is held just long enough to arrive, then released completely.
local HOLD_SECONDS = 1

-- The R15 arms whole, matching FirstPersonBody.KEEP: the hands only read as attached to you with
-- the shoulder-to-fingertip chain kept.
local KEEP = {
	LeftUpperArm = true, LeftLowerArm = true, LeftHand = true,
	RightUpperArm = true, RightLowerArm = true, RightHand = true,
}

-- Parent before child, so one pass down this list solves the whole skeleton.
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

local toolbar = plugin:CreateToolbar("First Person")
local ICON = "rbxasset://textures/ui/GuiImagePlaceholder.png"
local previewButton = toolbar:CreateButton("Preview", "Look through the selected kart's FirstPersonEye", ICON)
local setEyeButton = toolbar:CreateButton("Set Eye", "Write FirstPersonEye from the Studio camera", ICON)

-- Lookup -------------------------------------------------------------

local function descend(root, path)
	local at = root
	for _, name in path do
		if not at then return nil end
		at = at:FindFirstChild(name)
	end
	return at
end

-- The nearest ancestor Model that looks like a kart: it has the eye, or a seat to derive one from.
local function selectedKart()
	for _, inst in Selection:Get() do
		local at = inst
		while at and at ~= game do
			if at:IsA("Model") and at.PrimaryPart
				and (at:FindFirstChild(EYE_NAME, true) or at:FindFirstChildWhichIsA("Seat", true))
			then
				return at
			end
			at = at.Parent
		end
	end
	return nil
end

-- The template a Workspace copy stands for, so Set Eye on the audit lineup writes the real thing.
local function templateFor(model)
	local folder = ReplicatedStorage:FindFirstChild("KartTemplates")
	if not folder then return nil end
	if model:IsDescendantOf(folder) then return model end
	for _, d in folder:GetDescendants() do
		if d:IsA("Model") and d.Name == model.Name then return d end
	end
	return nil
end

-- Stats, for the FOV and look-down the kart actually uses. A skin model is "<kartId>_<suffix>".
local function statsFor(model)
	local configs = descend(ReplicatedStorage, { "Scripts", "Kart", "Config", "KartConfigs" })
	if not (configs and configs:IsA("ModuleScript")) then return nil end
	local ok, mod = pcall(require, configs)
	if not ok then return nil end
	local kartId = string.match(model.Name, "^([^_]+)") or model.Name
	local fine, stats = pcall(mod.resolveForModel, kartId, model)
	return if fine then stats else nil
end

-- Camera -------------------------------------------------------------

-- Kart forward is body-local -X, i.e. -Body.RightVector.
local function forwardOf(model)
	return -model.PrimaryPart.CFrame.RightVector
end

local function eyeWorld(model)
	local marker = model:FindFirstChild(MARKER_NAME, true)
	if marker and marker:IsA("BasePart") then
		return marker.Position
	end
	local att = model:FindFirstChild(EYE_NAME, true)
	if att and att:IsA("Attachment") then
		return att.WorldCFrame.Position
	end
	local seat = model:FindFirstChildWhichIsA("Seat", true)
	if seat then
		return seat.CFrame.Position + Vector3.new(0, seat.Size.Y / 2 + 3.2, 0) + forwardOf(model) * 0.8
	end
	return model:GetPivot().Position
end

-- Preview state ------------------------------------------------------

local previewing = false
local scratch = nil
local stepConn = nil
local camConn = nil -- separate from stepConn: the camera lets go after a second, the rig keeps posing
local restoreFov = nil
local hiddenStash = {} -- part -> its authored Transparency

local function setHidden(model, hide)
	for _, inst in CollectionService:GetTagged(HIDE_TAG) do
		if not inst:IsDescendantOf(model) then continue end
		local parts = if inst:IsA("BasePart") then { inst } else inst:GetDescendants()
		for _, d in parts do
			if not d:IsA("BasePart") then continue end
			if hide then
				if hiddenStash[d] == nil then hiddenStash[d] = d.Transparency end
				d.Transparency = 1
			end
		end
	end
end

local function restoreHidden()
	for part, transparency in hiddenStash do
		if part.Parent then part.Transparency = transparency end
	end
	hiddenStash = {}
end

-- Driver rig ---------------------------------------------------------

local function animationPack(model)
	local packs = ReplicatedStorage:FindFirstChild("DriverAnimations")
	if not packs then return nil end
	local named = model:GetAttribute("DriverAnims")
	local kartId = string.match(model.Name, "^([^_]+)") or model.Name
	return (named and packs:FindFirstChild(named))
		or packs:FindFirstChild(model.Name)
		or packs:FindFirstChild(kartId)
		or packs:FindFirstChild(DEFAULT_PACK)
end

local function packVector(pack, name)
	local v = pack and pack:GetAttribute(name)
	return if typeof(v) == "Vector3" then v else nil
end

-- Everything but the arms, so the preview shows the pair of hands the player sees and not the
-- inside of a torso. Decals carry their own Transparency and would leave a face floating.
local function armsOnly(rig)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Transparency = if KEEP[d.Name] then 0 else 1
		elseif d:IsA("Decal") then
			local host = d.Parent
			if not (host and KEEP[host.Name]) then d.Transparency = 1 end
		end
	end
end

-- Edit runs no joint solver, so every part is placed by hand from the joint chain. StepAnimations
-- DOES fill each joint's Transform; what it will not do is move anything.
local function solve(rig, seatCF, rootFix)
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	if not hrp then return end
	hrp.CFrame = seatCF
	for _, j in R15_JOINTS do
		local name, parentName, childName = j[1], j[2], j[3]
		local parent = rig:FindFirstChild(parentName)
		local child = rig:FindFirstChild(childName)
		local joint = child and child:FindFirstChild(name)
		if not (parent and child and joint and joint:IsA("Motor6D")) then continue end
		-- The Root joint carries the seat fix INSTEAD of the clip's root motion, which is what
		-- keeps the driver in the chair rather than drifting around it (see GarageDriver).
		local transform = if name == "Root" then rootFix else joint.Transform
		child.CFrame = parent.CFrame * joint.C0 * transform * joint.C1:Inverse()
	end
end

local function buildRig(model, into)
	local source = descend(ReplicatedStorage, RIG_SOURCE)
	local seat = model:FindFirstChildWhichIsA("Seat", true)
	if not (source and seat) then
		warn("[FirstPersonPreview] no driver rig or no seat; showing the camera only")
		return nil
	end

	local rig = source:Clone()
	rig.Name = "PreviewDriver"
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			-- All anchored: a CFrame write inside an unanchored jointed rig drags the assembly and
			-- pulls the seated HRP off the seat.
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
		end
	end
	armsOnly(rig)
	rig.Parent = into

	local pack = animationPack(model)
	local fix = packVector(pack, "SeatFix") or Vector3.zero
	local rotV = packVector(pack, "SeatRot")
	local rot = if rotV
		then CFrame.fromEulerAnglesYXZ(math.rad(rotV.X), math.rad(rotV.Y), math.rad(rotV.Z))
		else CFrame.identity
	local rootFix = CFrame.new(fix) * rot

	local humanoid = rig:FindFirstChildWhichIsA("Humanoid")
	local animator = humanoid and humanoid:FindFirstChildWhichIsA("Animator")
	local clip = pack and pack:FindFirstChild(IDLE_CLIP)
	if animator and clip and clip:IsA("Animation") then
		local ok, track = pcall(animator.LoadAnimation, animator, clip)
		if ok and track then
			track.Looped = true
			track:Play(0)
		end
	end

	local seatCF = seat.CFrame * CFrame.new(MOUNT_OFFSET)
	solve(rig, seatCF, rootFix)
	return rig, animator, seatCF, rootFix
end

-- Enter / exit -------------------------------------------------------

local function exitPreview()
	previewing = false
	previewButton:SetActive(false)
	if stepConn then
		stepConn:Disconnect()
		stepConn = nil
	end
	if camConn then
		camConn:Disconnect()
		camConn = nil
	end
	if scratch then
		scratch:Destroy()
		scratch = nil
	end
	restoreHidden()
	local cam = Workspace.CurrentCamera
	if cam and restoreFov then
		cam.FieldOfView = restoreFov
	end
	restoreFov = nil
end

local function enterPreview()
	local model = selectedKart()
	local cam = Workspace.CurrentCamera
	if not (model and cam) then
		warn("[FirstPersonPreview] select a kart model (or any part of one) first")
		previewButton:SetActive(false)
		return
	end

	previewing = true
	local old = Workspace:FindFirstChild(SCRATCH)
	if old then old:Destroy() end
	scratch = Instance.new("Folder")
	scratch.Name = SCRATCH
	scratch.Parent = Workspace

	local stats = statsFor(templateFor(model) or model)
	setHidden(model, true)

	local rig, animator, seatCF, rootFix = buildRig(model, scratch)
	local eye = eyeWorld(model)
	-- Level down the kart's forward axis: a neutral place to be dropped, and the shipped nose-down
	-- tilt is a judgement about driving, not about where a lens belongs.
	local pose = CFrame.lookAt(eye, eye + forwardOf(model) * 20)
	local fov = (stats and stats.FirstPersonFov) or FALLBACK_FOV
	restoreFov = cam.FieldOfView

	local releaseAt = os.clock() + HOLD_SECONDS
	camConn = RunService.Heartbeat:Connect(function()
		cam.CFrame = pose
		cam.FieldOfView = fov
		if os.clock() >= releaseAt and camConn then
			camConn:Disconnect()
			camConn = nil
		end
	end)

	if rig and animator then
		stepConn = RunService.Heartbeat:Connect(function(dt)
			if not rig.Parent then
				exitPreview()
				return
			end
			animator:StepAnimations(dt)
			solve(rig, seatCF, rootFix)
		end)
	end
	previewButton:SetActive(true)
end

previewButton.Click:Connect(function()
	if previewing then
		exitPreview()
	else
		enterPreview()
	end
end)

-- Set Eye ------------------------------------------------------------

setEyeButton.Click:Connect(function()
	local model = selectedKart()
	local cam = Workspace.CurrentCamera
	if not (model and cam) then
		warn("[FirstPersonPreview] select a kart model first")
		return
	end
	local template = templateFor(model)
	if not (template and template.PrimaryPart) then
		warn(("[FirstPersonPreview] no KartTemplates model named %q to write to"):format(model.Name))
		return
	end

	-- The dragged EyeMarker if there is one, else wherever the camera is. Body-relative is the only
	-- exact channel between a copy and its template: a model's pivot moves when parts are parented
	-- into it, and the audit lineup adds both a marker and a label to every copy.
	local marker = model:FindFirstChild(MARKER_NAME, true)
	local fromMarker = marker ~= nil and marker:IsA("BasePart")
	if not fromMarker and not model:IsDescendantOf(Workspace) then
		-- Camera coordinates are world coordinates; against a model parked in ReplicatedStorage they
		-- resolve to nonsense. Select the Workspace copy (the audit lineup) instead.
		warn(("[FirstPersonPreview] %s has no %s and is not in Workspace -- nothing to read a position from")
			:format(model.Name, MARKER_NAME))
		return
	end
	local world = if fromMarker then marker.Position else cam.CFrame.Position
	local att = template:FindFirstChild(EYE_NAME, true)
	if not (att and att:IsA("Attachment")) then
		att = Instance.new("Attachment")
		att.Name = EYE_NAME
		att.Parent = template.PrimaryPart
	end
	att.CFrame = model.PrimaryPart.CFrame:ToObjectSpace(CFrame.new(world))
	-- Studio draws a visible Attachment as a green orb in the VIEWPORT, Play included -- and this one
	-- sits exactly where the lens does, so a committed eye left visible is a ball in the middle of the
	-- first-person frame. The EyeMarker is what you aim with; the attachment is only the result.
	att.Visible = false

	local p = template:GetPivot():ToObjectSpace(att.WorldCFrame).Position
	print(("[FirstPersonPreview] %s eye from %s: fwd=%+.2f up=%+.2f side=%+.2f")
		:format(template.Name, if fromMarker then MARKER_NAME else "camera", -p.X, p.Y, -p.Z))
end)

plugin.Unloading:Connect(exitPreview)
