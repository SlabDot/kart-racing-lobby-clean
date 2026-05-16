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

local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))

local TweenService = game:GetService("TweenService")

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

-- Build the rival's avatar on the OPPOSITE side of the podium from the
-- player avatar: right side (+X) at the back of the board (enemy zone).
-- Uses boardCFrame (already includes SurfaceY) so callers don't need `cf`.
function ArenaAvatar.BuildRival(parent, boardCFrame, bounds)
	local model = Instance.new("Model")
	model.Name = "RivalAvatar"

	local sideX = bounds.halfX + 8       -- right side (mirror of player's -halfX-8)
	local backZ  = bounds.minZ            -- back of enemy zone (mirror of sellCenterZ)

	-- Stand (dark red tint to read as "enemy side")
	local stand = Instance.new("Part")
	stand.Name = "Stand"
	stand.Anchored = true
	stand.CanCollide = true
	stand.Size = STAND_SIZE
	stand.CFrame = boardCFrame * CFrame.new(sideX, -STAND_SIZE.Y / 2 + 0.1, backZ)
	stand.Material = Enum.Material.SmoothPlastic
	stand.Color = Color3.fromRGB(52, 30, 30)
	stand.Parent = model

	-- Neon disc (red, mirrors the player's blue disc)
	local pad = Instance.new("Part")
	pad.Name = "Pad"
	pad.Anchored = true
	pad.CanCollide = false
	pad.Shape = Enum.PartType.Cylinder
	pad.Size = Vector3.new(0.5, 6, 6)
	pad.CFrame = boardCFrame * CFrame.new(sideX, 0.15, backZ)
		* CFrame.Angles(0, 0, math.rad(90))
	pad.Material = Enum.Material.Neon
	pad.Color = Color3.fromRGB(200, 60, 60)
	pad.Transparency = 0.5
	pad.CanQuery = false
	pad.Parent = model

	-- Invisible marker: PrimaryPart so popups + position queries work
	local marker = Instance.new("Part")
	marker.Name = "Marker"
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.Transparency = 1
	marker.Size = Vector3.new(0.4, 0.4, 0.4)
	marker.CFrame = boardCFrame * CFrame.new(sideX, 6, backZ)
	marker.Parent = model
	model.PrimaryPart = marker

	-- Overhead UI: name label + HP bar, parented directly to Marker
	local bb = Instance.new("BillboardGui")
	bb.Name = "RivalOverhead"
	bb.Size = UDim2.fromOffset(160, 50)
	bb.StudsOffset = Vector3.new(0, 3, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = marker

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "NameLabel"
	nameLabel.BackgroundTransparency = 1
	nameLabel.Size = UDim2.new(1, 0, 0, 18)
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextSize = 14
	nameLabel.TextColor3 = Color3.fromRGB(255, 210, 210)
	nameLabel.TextStrokeTransparency = 0.2
	nameLabel.TextXAlignment = Enum.TextXAlignment.Center
	nameLabel.Text = "Opponent"
	nameLabel.Parent = bb

	local hpBg = Instance.new("Frame")
	hpBg.Name = "HpBg"
	hpBg.Size = UDim2.new(0.85, 0, 0, 8)
	hpBg.AnchorPoint = Vector2.new(0.5, 0)
	hpBg.Position = UDim2.new(0.5, 0, 0, 22)
	hpBg.BackgroundColor3 = Color3.fromRGB(30, 12, 12)
	hpBg.BorderSizePixel = 0
	hpBg.Parent = bb

	local hpFill = Instance.new("Frame")
	hpFill.Name = "HpFill"
	hpFill.Size = UDim2.fromScale(1, 1)
	hpFill.BackgroundColor3 = Color3.fromRGB(220, 60, 60)
	hpFill.BorderSizePixel = 0
	hpFill.Parent = hpBg

	local hpText = Instance.new("TextLabel")
	hpText.Name = "HpText"
	hpText.Size = UDim2.fromScale(1, 1)
	hpText.BackgroundTransparency = 1
	hpText.Font = Enum.Font.Gotham
	hpText.TextSize = 9
	hpText.TextColor3 = Color3.fromRGB(255, 255, 255)
	hpText.TextXAlignment = Enum.TextXAlignment.Center
	hpText.Text = ""
	hpText.Parent = hpBg

	model.Parent = parent
	return model
end

-- Update the rival avatar's name and HP bar.
function ArenaAvatar.SetRival(rivalModel, opts)
	if not rivalModel then return end
	local marker = rivalModel:FindFirstChild("Marker")
	local bb = marker and marker:FindFirstChild("RivalOverhead")
	if not bb then return end
	if opts.displayName then
		local n = bb:FindFirstChild("NameLabel")
		if n then n.Text = opts.displayName end
	end
	if opts.hp ~= nil and opts.maxHp and opts.maxHp > 0 then
		local frac = math.clamp(opts.hp / opts.maxHp, 0, 1)
		local hpBg = bb:FindFirstChild("HpBg")
		local fill = hpBg and hpBg:FindFirstChild("HpFill")
		local text = hpBg and hpBg:FindFirstChild("HpText")
		if fill then fill.Size = UDim2.fromScale(frac, 1) end
		if text then text.Text = string.format("%d / %d", math.max(0, math.floor(opts.hp)), opts.maxHp) end
	end
end

-- Flash the rival avatar's neon disc on combat result.
-- won = true → player won (rival flashes green/dimmed), false → player lost (rival glows orange).
function ArenaAvatar.FlashRival(rivalModel, playerWon)
	if not rivalModel then return end
	local pad = rivalModel:FindFirstChild("Pad")
	if not pad then return end
	local flashColor = playerWon and Color3.fromRGB(60, 220, 80) or Color3.fromRGB(255, 140, 20)
	TweenService:Create(pad,
		TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Color = flashColor }
	):Play()
end

return ArenaAvatar
