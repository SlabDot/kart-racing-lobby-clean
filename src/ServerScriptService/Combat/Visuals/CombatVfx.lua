--[[
	CombatVfx — placeholder neon visuals + actor positioning helpers.

	Visual atoms:
	  Beam(fromC, toC, colorKey, thickness)  -- straight neon line, 0.14s
	  AoeBurst(centerC, hexRadius, colorKey) -- expanding fade-out ball
	  DashTrail(c, fromPos, toPos)           -- ribbon left by a dashing unit
	  CastCharge(c, colorKey)               -- swelling glow on caster body
	  ShieldBubble(c)                        -- expanding ring around a shielded unit
	  DotRing(c, colorKey)                  -- small pulsing ring (DoT indicator)
	  ExecuteSlash(fromC, toC)              -- dramatic diagonal slash beam
	  FlashAttack / FlashHit / FlashHeal     -- short body-color flashes
	  KillVisual(c)                          -- ghost out the model on death

	Positional helpers (mutate c.col/row and the unit model):
	  FaceTarget(c, target, podium)
	  MoveToHex(c, col, row, podium)

	All beam/burst parts spawn inside the source combatant's per-podium
	`Effects` folder so combat FX doesn't leak into workspace.Children.

	Extracted from CombatSim.
--]]

local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Debris = game:GetService("Debris")

local Hex = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Hex"))
local UnitOverhead = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("UnitOverhead"))
local SoundDefs = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("SoundDefs"))

local CombatVfx = {}

-- ─── Combat audio ─────────────────────────────────────────────────────────
-- 3D-positional combat SFX. Sounds parented to a Part replicate to all
-- clients automatically with rolloff falloff, so the server can fire and
-- forget. We Debris-clean after 3s.
--
-- Hit sounds are throttled per-target so a 30Hz tick of auto-attacks
-- doesn't carpet-bomb the player's ears.
local HIT_THROTTLE = 0.13   -- seconds between consecutive hit sounds on same model
local SOUND_ROLL_MIN = 8
local SOUND_ROLL_MAX = 80
local lastHitAt = setmetatable({}, { __mode = "k" })  -- model → os.clock

local function playSoundAt(model, sfxName)
	if not model or not model.PrimaryPart then return end
	local def = SoundDefs.sfx and SoundDefs.sfx[sfxName]
	if not def then return end
	local s = Instance.new("Sound")
	s.Name = "CombatSFX_" .. sfxName
	s.SoundId = def.id
	s.Volume = def.vol or 0.4
	s.RollOffMode = Enum.RollOffMode.InverseTapered
	s.RollOffMinDistance = SOUND_ROLL_MIN
	s.RollOffMaxDistance = SOUND_ROLL_MAX
	s.Parent = model.PrimaryPart
	s:Play()
	Debris:AddItem(s, 3)
end

function CombatVfx.PlayHit(targetCombatant, dmgType, isCrit)
	if not targetCombatant or not targetCombatant.model then return end
	local now = os.clock()
	local last = lastHitAt[targetCombatant.model]
	if last and now - last < HIT_THROTTLE then return end
	lastHitAt[targetCombatant.model] = now
	if isCrit then
		playSoundAt(targetCombatant.model, "crit")
	elseif dmgType == "magic" then
		playSoundAt(targetCombatant.model, "hit_magic")
	else
		playSoundAt(targetCombatant.model, "hit_physical")
	end
end

function CombatVfx.PlayCast(casterCombatant)
	if casterCombatant and casterCombatant.model then
		playSoundAt(casterCombatant.model, "cast")
	end
end

function CombatVfx.PlayDeath(combatant)
	if combatant and combatant.model then
		playSoundAt(combatant.model, "death")
	end
end

CombatVfx.BeamColors = {
	attack = Color3.fromRGB(255, 220, 120),
	spell  = Color3.fromRGB(220, 140, 255),
	heal   = Color3.fromRGB(120, 240, 140),
	chain  = Color3.fromRGB(140, 200, 255),
	fire   = Color3.fromRGB(255, 140, 70),
}

-- Pick the per-podium Effects folder for a combatant. Falls back to the
-- root workspace if the model is somehow detached (e.g. mid-cleanup).
local function effectsParentFor(c)
	local m = c and c.model
	local folder = m and m.Parent
	local podium = folder and folder.Parent
	local effects = podium and podium:FindFirstChild("Effects")
	return effects or workspace
end

function CombatVfx.Beam(fromC, toC, colorKey, thickness)
	if not fromC.model or not toC.model then return end
	local a = fromC.model:GetPivot().Position
	local b = toC.model:GetPivot().Position
	local diff = b - a
	local length = diff.Magnitude
	if length < 0.4 then return end
	local beam = Instance.new("Part")
	beam.Anchored = true
	beam.CanCollide = false
	beam.CastShadow = false
	beam.Material = Enum.Material.Neon
	beam.Color = CombatVfx.BeamColors[colorKey] or CombatVfx.BeamColors.attack
	beam.Size = Vector3.new(thickness or 0.25, thickness or 0.25, length)
	beam.CFrame = CFrame.lookAt((a + b) / 2, b)
	beam.Parent = effectsParentFor(fromC)
	task.delay(0.14, function() if beam.Parent then beam:Destroy() end end)
end

function CombatVfx.AoeBurst(centerCombatant, hexRadius, colorKey)
	local body = centerCombatant.model and centerCombatant.model.PrimaryPart
	if not body then return end
	local diameter = hexRadius * 1.6 * Hex.TileWidth()
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = CombatVfx.BeamColors[colorKey] or CombatVfx.BeamColors.fire
	part.Size = Vector3.new(diameter, diameter, diameter)
	part.Position = body.Position
	part.Transparency = 0.5
	part.Parent = effectsParentFor(centerCombatant)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Transparency = 1, Size = part.Size * 1.4 })
	tween:Play()
	task.delay(0.5, function() if part.Parent then part:Destroy() end end)
end

function CombatVfx.FaceTarget(c, target, podium)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local myWorld = body.Position
	local tgLocal = Hex.GridToLocal(target.col, target.row)
	local tgWorld = (podium.boardCFrame * CFrame.new(tgLocal.X, 0, tgLocal.Z)).Position
	local flat = Vector3.new(tgWorld.X, myWorld.Y, tgWorld.Z)
	if (flat - myWorld).Magnitude < 0.05 then return end
	c.model:PivotTo(CFrame.lookAt(myWorld, flat))
end

function CombatVfx.MoveToHex(c, col, row, podium)
	c.col, c.row = col, row
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local local_ = Hex.GridToLocal(col, row)
	local worldXZ = (podium.boardCFrame * CFrame.new(local_.X, 0, local_.Z)).Position
	local pivot = c.model:GetPivot()
	local rotation = pivot - pivot.Position
	c.model:PivotTo(CFrame.new(worldXZ.X, body.Position.Y, worldXZ.Z) * rotation)
end

-- Ribbon left behind a dashing unit (fromPos/toPos are world Vector3).
function CombatVfx.DashTrail(c, fromPos, toPos)
	local diff = toPos - fromPos
	local length = diff.Magnitude
	if length < 0.4 then return end
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Color = Color3.fromRGB(200, 230, 255)
	part.Size = Vector3.new(0.4, 0.4, length)
	part.CFrame = CFrame.lookAt((fromPos + toPos) / 2, toPos)
	part.Transparency = 0.3
	part.Parent = effectsParentFor(c)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Transparency = 1, Size = Vector3.new(0.05, 0.05, length) })
	tween:Play()
	task.delay(0.32, function() if part.Parent then part:Destroy() end end)
end

-- Swelling glow on the caster body right before a cast fires.
function CombatVfx.CastCharge(c, colorKey)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local color = CombatVfx.BeamColors[colorKey] or CombatVfx.BeamColors.spell
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = color
	local sz = body.Size.Y * 0.6
	part.Size = Vector3.new(sz, sz, sz)
	part.Position = body.Position
	part.Transparency = 0.55
	part.Parent = effectsParentFor(c)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Transparency = 1, Size = Vector3.new(sz * 2.2, sz * 2.2, sz * 2.2) })
	tween:Play()
	task.delay(0.25, function() if part.Parent then part:Destroy() end end)
end

-- Expanding ring around a unit that just gained a shield.
function CombatVfx.ShieldBubble(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local sz = body.Size.Y * 1.1
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = Color3.fromRGB(100, 200, 255)
	part.Size = Vector3.new(sz, sz, sz)
	part.Position = body.Position
	part.Transparency = 0.3
	part.Parent = effectsParentFor(c)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Transparency = 1, Size = Vector3.new(sz * 2.5, sz * 2.5, sz * 2.5) })
	tween:Play()
	task.delay(0.42, function() if part.Parent then part:Destroy() end end)
end

-- Small pulsing ring around a unit with an active DoT.
function CombatVfx.DotRing(c, colorKey)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local color = CombatVfx.BeamColors[colorKey] or Color3.fromRGB(200, 80, 255)
	local sz = body.Size.Y * 0.9
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Size = Vector3.new(sz, sz, sz)
	part.Position = body.Position + Vector3.new(0, body.Size.Y * 0.3, 0)
	part.Transparency = 0.6
	part.Parent = effectsParentFor(c)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.35, Enum.EasingStyle.Sine, Enum.EasingDirection.Out),
		{ Transparency = 1, Size = Vector3.new(sz * 1.8, sz * 1.8, sz * 1.8) })
	tween:Play()
	task.delay(0.38, function() if part.Parent then part:Destroy() end end)
end

-- Dramatic diagonal slash between two combatants (execute / heavy hit).
function CombatVfx.ExecuteSlash(fromC, toC)
	if not fromC.model or not toC.model then return end
	local a = fromC.model:GetPivot().Position
	local b = toC.model:GetPivot().Position
	-- Offset slightly so both a diagonal and straight line are visible.
	local perp = Vector3.new(b.Z - a.Z, 0, a.X - b.X).Unit * 1.5
	for _, sign in ipairs({1, -1}) do
		local a2 = a + perp * sign
		local b2 = b - perp * sign
		local diff = b2 - a2
		local length = diff.Magnitude
		if length < 0.4 then continue end
		local beam = Instance.new("Part")
		beam.Anchored = true
		beam.CanCollide = false
		beam.CastShadow = false
		beam.Material = Enum.Material.Neon
		beam.Color = Color3.fromRGB(255, 60, 60)
		beam.Size = Vector3.new(0.4, 0.4, length)
		beam.CFrame = CFrame.lookAt((a2 + b2) / 2, b2)
		beam.Parent = effectsParentFor(fromC)
		task.delay(0.22, function() if beam.Parent then beam:Destroy() end end)
	end
end

-- Spinning ring of sparks for Party Animal trigger (Blitzcrank repair phase).
function CombatVfx.PartyAnimalTrigger(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local sz = body.Size.Y * 1.4
	for i = 1, 6 do
		local angle = (i / 6) * math.pi * 2
		local offset = Vector3.new(math.cos(angle) * sz * 0.5, 0, math.sin(angle) * sz * 0.5)
		local spark = Instance.new("Part")
		spark.Anchored = true
		spark.CanCollide = false
		spark.CastShadow = false
		spark.Shape = Enum.PartType.Ball
		spark.Material = Enum.Material.Neon
		spark.Color = Color3.fromRGB(255, 80, 200)
		spark.Size = Vector3.new(0.5, 0.5, 0.5)
		spark.Position = body.Position + offset
		spark.Transparency = 0.2
		spark.Parent = effectsParentFor(c)
		local tween = TweenService:Create(spark,
			TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Transparency = 1, Position = spark.Position + Vector3.new(0, sz * 0.8, 0) })
		tween:Play()
		task.delay(0.55, function() if spark.Parent then spark:Destroy() end end)
	end
end

-- Upward dark pulse for Dark Star execute / black hole.
function CombatVfx.DarkStarPulse(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local sz = body.Size.Y * 0.8
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = Color3.fromRGB(100, 20, 180)
	part.Size = Vector3.new(sz, sz, sz)
	part.Position = body.Position
	part.Transparency = 0.3
	part.Parent = effectsParentFor(c)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Transparency = 1, Size = Vector3.new(sz * 3, sz * 3, sz * 3) })
	tween:Play()
	task.delay(0.45, function() if part.Parent then part:Destroy() end end)
end

-- Psionic static ring (mana surge / Psionic cast).
function CombatVfx.PsionicRing(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local sz = body.Size.Y
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = Color3.fromRGB(180, 140, 255)
	part.Size = Vector3.new(sz * 0.6, sz * 0.6, sz * 0.6)
	part.Position = body.Position + Vector3.new(0, body.Size.Y * 0.3, 0)
	part.Transparency = 0.4
	part.Parent = effectsParentFor(c)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.3, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut),
		{ Transparency = 1, Size = Vector3.new(sz * 2, sz * 2, sz * 2) })
	tween:Play()
	task.delay(0.35, function() if part.Parent then part:Destroy() end end)
end

-- Space Groove aura — rainbow shimmer rising from a Groovian in The Groove.
function CombatVfx.GrooveAura(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local colors = {
		Color3.fromRGB(255, 80, 80),
		Color3.fromRGB(255, 200, 50),
		Color3.fromRGB(80, 255, 120),
		Color3.fromRGB(80, 160, 255),
		Color3.fromRGB(200, 80, 255),
	}
	for i, color in ipairs(colors) do
		task.delay((i - 1) * 0.06, function()
			if not body or not body.Parent then return end
			local p = Instance.new("Part")
			p.Anchored = true
			p.CanCollide = false
			p.CastShadow = false
			p.Shape = Enum.PartType.Ball
			p.Material = Enum.Material.Neon
			p.Color = color
			local sz = body.Size.Y * 0.35
			p.Size = Vector3.new(sz, sz, sz)
			p.Position = body.Position + Vector3.new(
				math.random() * 1.5 - 0.75, 0, math.random() * 1.5 - 0.75)
			p.Transparency = 0.3
			p.Parent = effectsParentFor(c)
			local tween = TweenService:Create(p,
				TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ Transparency = 1, Position = p.Position + Vector3.new(0, body.Size.Y * 1.5, 0) })
			tween:Play()
			task.delay(0.5, function() if p.Parent then p:Destroy() end end)
		end)
	end
end

function CombatVfx.FlashAttack(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local orig = body.Color
	body.Color = Color3.new(1, 1, 1)
	task.delay(0.08, function()
		if body and body.Parent then body.Color = orig end
	end)
end

function CombatVfx.FlashHit(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local orig = body.Color
	body.Color = Color3.fromRGB(255, 80, 80)
	task.delay(0.08, function()
		if body and body.Parent then body.Color = orig end
	end)
end

function CombatVfx.FlashHeal(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local orig = body.Color
	body.Color = Color3.fromRGB(160, 255, 170)
	task.delay(0.12, function()
		if body and body.Parent then body.Color = orig end
	end)
end

function CombatVfx.KillVisual(c)
	if not c.model then return end
	for _, part in ipairs(c.model:GetDescendants()) do
		if part:IsA("BasePart") then
			part.Transparency = 0.85
		elseif part:IsA("Highlight") then
			part.Enabled = false
		end
	end
	-- Single point of truth for hiding the overhead UI.
	UnitOverhead.MarkDead(c.model)
end

-- Spawned-summon emerge: white pillar puff that fades as the summon settles.
function CombatVfx.SummonEmerge(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local puff = Instance.new("Part")
	puff.Anchored = true
	puff.CanCollide = false
	puff.CastShadow = false
	puff.Shape = Enum.PartType.Cylinder
	puff.Material = Enum.Material.Neon
	puff.Color = Color3.fromRGB(240, 245, 255)
	puff.Size = Vector3.new(0.2, 4.5, 4.5)
	puff.CFrame = CFrame.new(body.Position) * CFrame.Angles(0, 0, math.rad(90))
	puff.Parent = effectsParentFor(c)
	TweenService:Create(puff,
		TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(0.2, 0.4, 0.4), Transparency = 1 }
	):Play()
	task.delay(0.5, function() if puff.Parent then puff:Destroy() end end)
end

-- Doomer mark: small dark crown floating above a marked enemy.
function CombatVfx.DoomCrown(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local crown = Instance.new("Part")
	crown.Name = "DoomCrown"
	crown.Anchored = true
	crown.CanCollide = false
	crown.CastShadow = false
	crown.Shape = Enum.PartType.Ball
	crown.Material = Enum.Material.Neon
	crown.Color = Color3.fromRGB(120, 30, 180)
	crown.Size = Vector3.new(0.9, 0.9, 0.9)
	crown.CFrame = body.CFrame * CFrame.new(0, 4, 0)
	crown.Parent = effectsParentFor(c)
	local light = Instance.new("PointLight")
	light.Color = crown.Color
	light.Brightness = 2
	light.Range = 5
	light.Parent = crown
	-- Track the host: bob in place, auto-destroy when the host dies or the
	-- mark is consumed (DoomMark flag is cleared in CombatDamage).
	task.spawn(function()
		local t0 = Workspace:GetServerTimeNow()
		while crown.Parent and c.model and c.model.Parent and not c.dead and c.doomMark do
			local hostBody = c.model.PrimaryPart
			if hostBody then
				local lift = 4 + math.sin((Workspace:GetServerTimeNow() - t0) * 4) * 0.25
				crown.CFrame = CFrame.new(hostBody.Position + Vector3.new(0, lift, 0))
			end
			task.wait(0.05)
		end
		if crown.Parent then crown:Destroy() end
	end)
end

-- Floating damage number above a unit. Spawns a short-lived BillboardGui
-- with a TextLabel that drifts up and fades. Color/prefix vary by dmg
-- type so spell vs auto vs heal reads at a glance. Caller passes the raw
-- (post-mitigation) amount; we floor + sign it here.
--
--   kind: "physical" | "magic" | "true" | "thorns" | "heal"
local DMG_COLOR = {
	physical = Color3.fromRGB(255, 235, 200),
	magic    = Color3.fromRGB(210, 160, 255),
	["true"] = Color3.fromRGB(255, 255, 255),
	thorns   = Color3.fromRGB(255, 180, 120),
	heal     = Color3.fromRGB(140, 240, 150),
}

local pendingByHost = setmetatable({}, { __mode = "k" })

function CombatVfx.DamageNumber(c, amount, kind, isCrit)
	if not c or amount == nil then return end
	local rounded = math.floor(amount + 0.5)
	if rounded <= 0 then return end
	local body = c.model and c.model.PrimaryPart
	if not body then return end

	local prefix = (kind == "heal") and "+" or "-"
	local color  = DMG_COLOR[kind] or DMG_COLOR.physical
	-- Big-hit emphasis: scale text up a bit for chunky spells/crits so the
	-- player can tell a 400-dmg crit from a 40-dmg auto without reading.
	local big = rounded >= 100 or isCrit
	local textSize = big and (isCrit and 26 or 22) or 16
	-- Crits override the damage-type color with a hot yellow so they stand
	-- out even on small numbers (e.g. a 30-dmg crit on a frontliner).
	if isCrit then
		color = Color3.fromRGB(255, 230, 90)
		prefix = "✦-"
	end

	-- Stagger overlapping numbers on the same target — a 4-frame burst of
	-- autos shouldn't all stack on the exact same pixel. Each new popup
	-- this tick gets a small horizontal offset.
	local now = Workspace:GetServerTimeNow()
	local pending = pendingByHost[body] or { lastT = -1, count = 0 }
	if now - pending.lastT > 0.18 then
		pending.count = 0
	end
	local stagger = (pending.count % 5) - 2  -- -2 .. +2
	pending.count = pending.count + 1
	pending.lastT = now
	pendingByHost[body] = pending

	local bb = Instance.new("BillboardGui")
	bb.Name = "DamagePop"
	bb.Size = UDim2.fromOffset(80, 28)
	bb.StudsOffset = Vector3.new(stagger * 0.35, body.Size.Y / 2 + 1.8, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = body

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = prefix .. tostring(rounded)
	label.Font = Enum.Font.GothamBold
	label.TextSize = textSize
	label.TextColor3 = color
	label.TextStrokeTransparency = 0.1
	label.TextScaled = false
	label.Parent = bb

	-- Drift up + fade. Big numbers float a little farther so they don't
	-- collide with follow-up popups on a target getting bursted.
	local rise = big and 3.4 or 2.6
	local life = big and 1.0 or 0.75
	TweenService:Create(bb,
		TweenInfo.new(life, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ StudsOffset = bb.StudsOffset + Vector3.new(0, rise, 0) }
	):Play()
	TweenService:Create(label,
		TweenInfo.new(life, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ TextTransparency = 1, TextStrokeTransparency = 1 }
	):Play()
	task.delay(life + 0.05, function() if bb.Parent then bb:Destroy() end end)
end

return CombatVfx
