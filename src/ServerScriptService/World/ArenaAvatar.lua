--[[
	ArenaAvatar — the "PlayerAvatar" model on each podium: the Stand the
	Little Legend walks on, the spawn-point marker, and the overhead UI
	(name + HP bar) that floats above the avatar.

	Build(parent, cf, bounds, slotIndex) returns the model so the caller
	stashes it on `podium.avatar`. Set(podium, opts) writes the name + HP
	fields on the overhead UI.

	The Stand carries the `WalkSurface = slotIndex` attribute so PlayerWalk
	can validate "my own podium" vs. someone else's during RMB targeting.

	Extracted from Arena. No state of its own.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Config"))

local ArenaAvatar = {}

local STAND_SIZE = Vector3.new(14, 4, 14)

function ArenaAvatar.Build(parent, cf, bounds, slotIndex)
	local model = Instance.new("Model")
	model.Name = "PlayerAvatar"

	-- Off the board: LEFT of the content (-X) and pulled toward the player
	-- (+Z, near the bench/sell row).
	local sideX = -bounds.halfX - 8
	local frontZ = bounds.sellCenterZ

	local stand = Instance.new("Part")
	stand.Name = "Stand"
	stand.Anchored = true
	stand.CanCollide = true
	stand.Size = STAND_SIZE
	stand.CFrame = cf * CFrame.new(sideX, Config.Board.SurfaceY - STAND_SIZE.Y / 2 + 0.1, frontZ)
	stand.Material = Enum.Material.SmoothPlastic
	stand.Color = Color3.fromRGB(40, 44, 52)
	stand:SetAttribute("WalkSurface", slotIndex)
	stand.Parent = model

	-- (Stand-perimeter walls removed: the whole podium base is now walkable —
	-- the Little Legend roams the entire arena. The Stand stays as a visual
	-- "home spot" the prefab can step on and off freely.)

	local pad = Instance.new("Part")
	pad.Name = "Pad"
	pad.Anchored = true
	pad.CanCollide = false
	pad.Shape = Enum.PartType.Cylinder
	pad.Size = Vector3.new(0.5, 6, 6)
	pad.CFrame = cf * CFrame.new(sideX, Config.Board.SurfaceY + 0.15, frontZ)
		* CFrame.Angles(0, 0, math.rad(90))
	pad.Material = Enum.Material.Neon
	pad.Color = Color3.fromRGB(80, 120, 180)
	pad.Transparency = 0.5
	pad.CanQuery = false   -- click should hit the Stand (WalkSurface), not the disc on top
	pad.Parent = model

	-- Invisible Marker. PrimaryPart for the model so SetAvatar /
	-- ShowDamagePopup / ShowWinPopup can find it after the character respawns
	-- (the character model is parented elsewhere and has its own lifecycle).
	local marker = Instance.new("Part")
	marker.Name = "Marker"
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.Transparency = 1
	marker.Size = Vector3.new(0.4, 0.4, 0.4)
	marker.CFrame = cf * CFrame.new(sideX, Config.Board.SurfaceY + 6, frontZ)
	marker.Parent = model
	model.PrimaryPart = marker

	-- Folder the loaded player character will be parented into.
	local avatarFolder = Instance.new("Folder")
	avatarFolder.Name = "Avatar"
	avatarFolder.Parent = model

	-- Save the Stand-top spawn CFrame on the model so SeatPlayerCharacter
	-- can position the character without re-deriving these numbers.
	model:SetAttribute("SpawnX", stand.Position.X)
	model:SetAttribute("SpawnY", stand.Position.Y + STAND_SIZE.Y / 2 + 3)
	model:SetAttribute("SpawnZ", stand.Position.Z)
	-- Face the board (look toward +X in podium-local space → world dir = cf.LookVector rotated).
	local faceDir = (cf * CFrame.Angles(0, math.rad(90), 0)).LookVector
	model:SetAttribute("FaceX", faceDir.X)
	model:SetAttribute("FaceZ", faceDir.Z)

	model.Parent = parent

	-- Overhead UI (name + HP bar) lives on the seated Little Legend prefab's
	-- HumanoidRootPart, not on the static Marker — so it follows when the
	-- prefab walks. ArenaSeats builds it; ArenaAvatar.Set finds it.

	return model
end

local function findOverhead(podium)
	if not podium or not podium.avatar then return nil end
	local avatarFolder = podium.avatar:FindFirstChild("Avatar")
	if not avatarFolder then return nil end
	local prefab = avatarFolder:FindFirstChildOfClass("Model")
	local hrp = prefab and prefab:FindFirstChild("HumanoidRootPart")
	return hrp and hrp:FindFirstChild("PlayerOverhead") or nil
end

function ArenaAvatar.Set(podium, opts)
	local bb = findOverhead(podium)
	if not bb then return end
	if opts.displayName then
		local n = bb:FindFirstChild("NameLabel")
		if n then n.Text = opts.displayName end
	end
	if opts.hp and opts.maxHp and opts.maxHp > 0 then
		local frac = math.clamp(opts.hp / opts.maxHp, 0, 1)
		local fill = bb:FindFirstChild("HpBg") and bb.HpBg:FindFirstChild("HpFill")
		local text = bb:FindFirstChild("HpBg") and bb.HpBg:FindFirstChild("HpText")
		if fill then fill.Size = UDim2.new(frac, 0, 1, 0) end
		if text then text.Text = string.format("%d / %d", math.max(0, math.floor(opts.hp)), opts.maxHp) end
	end
end

return ArenaAvatar
