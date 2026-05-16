--[[
	ArenaSeats — Little Legend prefab lifecycle for each podium.

	A custom Humanoid model per podium — the on-podium avatar. NOT the
	player's Roblox character. `Players.CharacterAutoLoads` stays false in
	Main.server; this prefab is what the player sees and right-clicks to
	move.

	Source priority:
	  1. Assets.Get("LittleLegend") — resolved via the Assets registry,
	     which expects the model under ReplicatedStorage.Assets.Objects.
	     Cloned if present.
	  2. The default cube-body prefab built inline below.

	Walking: each prefab's HumanoidRootPart is anchored. PlayerWalk on the
	client finds its prefab by attribute (OwnerSlot = slotIndex) and
	CFrame-tweens the HRP directly.

	Public:
	  Seat(podium, player)   — clone + position + tag + parent.
	  Unseat(player)         — destroy that player's prefab. Idempotent.

	Extracted from Arena. Owns the per-player seat table.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Assets = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Assets"))

local ArenaSeats = {}

local function buildDefaultPrefab()
	local model = Instance.new("Model")
	model.Name = "LittleLegend"

	-- HumanoidRootPart: ANCHORED. Movement is a client-side CFrame tween in
	-- PlayerWalk (no Roblox Humanoid:MoveTo, no physics, no jiggle) — TFT
	-- Little Legend style. The Humanoid still exists below for animation
	-- hooks later but we drive position ourselves.
	local hrp = Instance.new("Part")
	hrp.Name = "HumanoidRootPart"
	hrp.Size = Vector3.new(2, 2, 1)
	hrp.Transparency = 1
	hrp.Anchored = true
	hrp.CanCollide = false
	hrp.CanQuery = false
	hrp.TopSurface = Enum.SurfaceType.Smooth
	hrp.BottomSurface = Enum.SurfaceType.Smooth
	hrp.Parent = model
	model.PrimaryPart = hrp

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = Vector3.new(3, 4, 3)
	body.Color = Color3.fromRGB(120, 160, 220)
	body.Material = Enum.Material.SmoothPlastic
	body.CanCollide = true
	body.CanQuery = false
	body.Parent = model

	local bodyWeld = Instance.new("Weld")
	bodyWeld.Part0 = hrp
	bodyWeld.Part1 = body
	bodyWeld.C0 = CFrame.new(0, -1, 0)   -- body sits a touch below HRP
	bodyWeld.Parent = hrp

	local head = Instance.new("Part")
	head.Name = "Head"
	head.Size = Vector3.new(2, 1.6, 2)
	head.Color = Color3.fromRGB(220, 195, 165)
	head.Material = Enum.Material.SmoothPlastic
	head.CanCollide = false
	head.CanQuery = false
	head.Parent = model

	local headWeld = Instance.new("Weld")
	headWeld.Part0 = body
	headWeld.Part1 = head
	headWeld.C0 = CFrame.new(0, body.Size.Y / 2 + head.Size.Y / 2, 0)
	headWeld.Parent = body

	-- Humanoid is kept so we can hook animations later (idle / walk / emote),
	-- but we drive position ourselves — AutoRotate off, PlatformStand on so
	-- the humanoid state machine doesn't try to push the (anchored) HRP.
	local humanoid = Instance.new("Humanoid")
	humanoid.RigType = Enum.HumanoidRigType.R15
	humanoid.AutoRotate = false
	humanoid.WalkSpeed = 0
	humanoid.JumpHeight = 0
	humanoid.BreakJointsOnDeath = false
	humanoid.PlatformStand = true
	humanoid.Parent = model

	return model
end

local function getPrefab()
	-- Asset registry returns nil if the prefab isn't published (optional
	-- asset). Fall back to the built-in cube body.
	local stored = Assets.Get("LittleLegend")
	if stored then
		return stored:Clone()
	end
	return buildDefaultPrefab()
end

-- Overhead UI: name + HP, parented to the prefab's HRP so it follows the
-- Little Legend when PlayerWalk tweens it around the arena.
local function attachOverhead(prefab)
	local hrp = prefab:FindFirstChild("HumanoidRootPart")
	if not hrp then return end

	local bb = Instance.new("BillboardGui")
	bb.Name = "PlayerOverhead"
	bb.Size = UDim2.fromOffset(160, 48)
	bb.StudsOffset = Vector3.new(0, 3.2, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = hrp

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "NameLabel"
	nameLabel.AnchorPoint = Vector2.new(0.5, 0)
	nameLabel.Position = UDim2.new(0.5, 0, 0, 0)
	nameLabel.Size = UDim2.new(1, 0, 0.55, 0)
	nameLabel.BackgroundTransparency = 1
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextSize = 16
	nameLabel.TextXAlignment = Enum.TextXAlignment.Center
	nameLabel.TextColor3 = Color3.fromRGB(255, 235, 170)
	nameLabel.TextStrokeTransparency = 0.2
	nameLabel.Text = "PLAYER"
	nameLabel.Parent = bb

	local hpBg = Instance.new("Frame")
	hpBg.Name = "HpBg"
	hpBg.AnchorPoint = Vector2.new(0.5, 1)
	hpBg.Position = UDim2.new(0.5, 0, 1, 0)
	hpBg.Size = UDim2.new(1, 0, 0.4, 0)
	hpBg.BackgroundColor3 = Color3.fromRGB(20, 24, 30)
	hpBg.BorderSizePixel = 0
	hpBg.Parent = bb
	local bgCorner = Instance.new("UICorner")
	bgCorner.CornerRadius = UDim.new(0, 4)
	bgCorner.Parent = hpBg

	local hpFill = Instance.new("Frame")
	hpFill.Name = "HpFill"
	hpFill.Size = UDim2.new(1, 0, 1, 0)
	hpFill.BackgroundColor3 = Color3.fromRGB(110, 200, 120)
	hpFill.BorderSizePixel = 0
	hpFill.Parent = hpBg
	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(0, 4)
	fillCorner.Parent = hpFill

	local hpText = Instance.new("TextLabel")
	hpText.Name = "HpText"
	hpText.Size = UDim2.fromScale(1, 1)
	hpText.BackgroundTransparency = 1
	hpText.Font = Enum.Font.GothamBold
	hpText.TextSize = 13
	hpText.TextColor3 = Color3.fromRGB(255, 255, 255)
	hpText.TextStrokeTransparency = 0.2
	hpText.Text = ""
	hpText.Parent = hpBg
end

local seatState = {}   -- [player] = { prefab, podium }

function ArenaSeats.Seat(podium, player)
	if not podium or not podium.avatar or not player then return end

	-- Idempotent: tear down any prior prefab for this player.
	ArenaSeats.Unseat(player)

	local avatarFolder = podium.avatar:FindFirstChild("Avatar") or podium.avatar
	local prefab = getPrefab()
	local hrp = prefab:FindFirstChild("HumanoidRootPart")
	local humanoid = prefab:FindFirstChildOfClass("Humanoid")
	if not hrp or not humanoid then
		warn("[Arena] LittleLegend prefab missing HumanoidRootPart or Humanoid")
		prefab:Destroy()
		return
	end

	-- Position on the Stand top, facing the board.
	local sx = podium.avatar:GetAttribute("SpawnX") or 0
	local sy = podium.avatar:GetAttribute("SpawnY") or 0
	local sz = podium.avatar:GetAttribute("SpawnZ") or 0
	local fx = podium.avatar:GetAttribute("FaceX") or 1
	local fz = podium.avatar:GetAttribute("FaceZ") or 0
	prefab:PivotTo(CFrame.lookAt(Vector3.new(sx, sy, sz), Vector3.new(sx + fx, sy, sz + fz)))

	-- Tag for the client. PlayerWalk finds its prefab by walking workspace
	-- once on Init and matching this attribute. Also written on the HRP so
	-- the client can locate the part directly without descending the model.
	prefab:SetAttribute("OwnerSlot", podium.index)
	hrp:SetAttribute("OwnerSlot", podium.index)

	attachOverhead(prefab)

	prefab.Parent = avatarFolder

	-- HRP is anchored — no network-owner needed. PlayerWalk on the client
	-- writes HRP.CFrame directly; since the part is anchored, replication
	-- treats the client as the position authority and replicates back to
	-- the server.

	seatState[player] = { prefab = prefab, podium = podium }
end

function ArenaSeats.Unseat(player)
	local entry = seatState[player]
	if not entry then return end
	seatState[player] = nil
	ArenaSeats.StopWander(player)
	if entry.prefab then entry.prefab:Destroy() end
end

-- Server-authoritative move for a seated prefab. Used for bots during
-- patron / spacegod ceremonies — humans drive their own prefab from the
-- client via PlayerWalk so this would fight with that path; call this only
-- for participants without a client.
function ArenaSeats.PivotTo(player, worldPos, lookDir)
	local entry = seatState[player]
	if not entry or not entry.prefab then return end
	local hrp = entry.prefab:FindFirstChild("HumanoidRootPart")
	if not hrp then return end
	lookDir = lookDir or Vector3.new(0, 0, 1)
	hrp.CFrame = CFrame.lookAt(worldPos, worldPos + lookDir)
end

-- Per-bot "wander" — picks random nearby points and steps the HRP toward
-- them at a constant speed, so bots on the spacegod platform feel alive
-- instead of statue-still while humans walk past. Pairs with StopWander.
local RunService = game:GetService("RunService")
local wanderState = {}    -- [player] = { connection, target, speed, centre, radius, paused }

local function pickWanderTarget(centre, radius, currentY)
	-- Uniform sample inside a disc; sqrt for uniform area distribution.
	local r = radius * math.sqrt(math.random())
	local a = math.random() * math.pi * 2
	return Vector3.new(centre.X + math.cos(a) * r, currentY, centre.Z + math.sin(a) * r)
end

function ArenaSeats.StartWander(player, opts)
	opts = opts or {}
	ArenaSeats.StopWander(player)    -- idempotent

	local entry = seatState[player]
	if not entry or not entry.prefab then return end
	local hrp = entry.prefab:FindFirstChild("HumanoidRootPart")
	if not hrp then return end

	local centre = opts.centre or hrp.Position
	local radius = opts.radius or 20
	local speed  = opts.speed  or 14
	local lockY  = hrp.Position.Y

	local state = {
		centre = centre, radius = radius, speed = speed,
		lockY = lockY, target = pickWanderTarget(centre, radius, lockY),
		nextPickAt = 0,
	}
	wanderState[player] = state

	state.connection = RunService.Heartbeat:Connect(function(dt)
		if not hrp.Parent then
			ArenaSeats.StopWander(player); return
		end
		local cur = hrp.Position
		local toTarget = Vector3.new(state.target.X - cur.X, 0, state.target.Z - cur.Z)
		local dist = toTarget.Magnitude
		if dist < 0.5 then
			-- Reached: pause a beat, then pick a new spot. Random idle delay
			-- so different bots don't sync up into a synchronised march.
			if state.nextPickAt == 0 then
				state.nextPickAt = os.clock() + 0.4 + math.random() * 1.2
			elseif os.clock() >= state.nextPickAt then
				state.target = pickWanderTarget(state.centre, state.radius, state.lockY)
				state.nextPickAt = 0
			end
			return
		end
		local dir = toTarget.Unit
		local stride = math.min(dist, speed * dt)
		local nextPos = Vector3.new(cur.X + dir.X * stride, state.lockY, cur.Z + dir.Z * stride)
		hrp.CFrame = CFrame.lookAt(nextPos, nextPos + dir)
	end)
end

function ArenaSeats.StopWander(player)
	local state = wanderState[player]
	if not state then return end
	wanderState[player] = nil
	if state.connection then state.connection:Disconnect() end
end

-- Restore the prefab to its podium Stand spawn (the same CFrame Seat()
-- chose originally). Reads the SpawnX/Y/Z + FaceX/Z attributes that
-- ArenaAvatar.Build stamped onto the podium's avatar model.
function ArenaSeats.PivotHome(player)
	local entry = seatState[player]
	if not entry or not entry.prefab or not entry.podium then return end
	local avatar = entry.podium.avatar
	if not avatar then return end
	local sx = avatar:GetAttribute("SpawnX") or 0
	local sy = avatar:GetAttribute("SpawnY") or 0
	local sz = avatar:GetAttribute("SpawnZ") or 0
	local fx = avatar:GetAttribute("FaceX") or 1
	local fz = avatar:GetAttribute("FaceZ") or 0
	ArenaSeats.PivotTo(player,
		Vector3.new(sx, sy, sz),
		Vector3.new(fx, 0, fz))
end

return ArenaSeats
