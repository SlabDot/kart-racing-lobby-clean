--!strict
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local EMIT_DURATION = 9
-- Gameplay bite of driving into the cloud: a brief slow that re-arms on
-- re-entry. Without this the cloud was a pure visual blind (a gameplay
-- no-op you could just floor through). Stamped by the VICTIM's own client
-- so their local integrator caps speed on the right tick -- same lane the
-- trap abilities use for per-client victim reactions.
local BLIND_SLOW_FACTOR = 0.6
local BLIND_SLOW_DURATION = 1.5
local PARTICLE_TAIL = 9
-- Why: previous cloud was a single 12-stud bubble — easy to drive
-- around. The new cloud spans the road width via several anchor points
-- spread along the activator's right axis, so opponents have to
-- physically push through it instead of nudging around it.
local CLOUD_RADIUS = 26
local SPREAD_WIDTH = 28
-- 3 rigs (was 5) still span the road: each cloud's ~26-stud visual radius vs a
-- 28-stud spread means the three heavily overlap, so coverage is unchanged --
-- but we drop 40% of the emitters. The big lag driving INTO the cloud is
-- transparent-particle OVERDRAW (the camera ends up inside dozens of huge
-- screen-filling smoke quads layered on top of each other); fewer rigs ×
-- smaller, shorter-lived, less-frequent puffs cuts the redrawn pixels ~7x while
-- the cloud still reads as a thick gray wall.
local SPREAD_ANCHORS = 3

-- Builds one procedural smoke emitter. We layer several of these with
-- slightly different size/lifetime curves so the cloud reads as a
-- thick, churning volume instead of a uniform fog.
local function buildEmitter(layer: number): ParticleEmitter
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	-- Slight color variation per layer: darker core, lighter halo.
	local shade = if layer == 1 then 90 elseif layer == 2 then 150 else 200
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(shade + 20, shade + 20, shade + 20)),
		ColorSequenceKeypoint.new(0.6, Color3.fromRGB(shade, shade, shade)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(math.max(shade - 40, 50), math.max(shade - 40, 50), math.max(shade - 40, 50))),
	})
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 10 + layer * 2),
		NumberSequenceKeypoint.new(0.5, 18 + layer * 3),
		NumberSequenceKeypoint.new(1, 24 + layer * 4),
	})
	-- Realistic dissipation: nearly opaque at birth, fades smoothly out.
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.4),
		NumberSequenceKeypoint.new(0.15, 0.15),
		NumberSequenceKeypoint.new(0.7, 0.55),
		NumberSequenceKeypoint.new(1, 1),
	})
	-- Shorter lifetime + much lower rate than the original (was 5-10s @ 60-120/s):
	-- live particle count is rate × lifetime, and that product is what fills the
	-- screen with overlapping quads when the camera is inside the cloud.
	pe.Lifetime = NumberRange.new(3 + layer, 5 + layer)
	pe.Rate = if layer == 1 then 34 elseif layer == 2 then 26 else 18
	pe.Speed = NumberRange.new(3, 9)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Drag = 1.5
	pe.Acceleration = Vector3.new(0, 1.2, 0)  -- gentle upward billow
	pe.Rotation = NumberRange.new(0, 360)
	pe.RotSpeed = NumberRange.new(-25, 25)
	pe.LightEmission = 0.02
	pe.LightInfluence = 1
	return pe
end

-- Code-side boosts on top of whatever the artist authored, so the cloud reads
-- BIGGER, more alive, and lingers longer without re-rigging in Studio.
-- Smoke emitters (names containing "Smoke") get the full treatment; sparks /
-- glow just get a small lifetime bump so they trail off with the cloud.
-- These boosts were tuned for "bigger/more alive" before the inside-the-cloud
-- lag showed up. The three biggest overdraw drivers are particle SIZE (huge
-- quads fill the screen when you're inside), LIFETIME (live count = rate ×
-- lifetime, so long-lived particles pile up), and RATE. All three pulled back:
-- the cloud still looks thick, it just stops melting the GPU when you drive in.
local SMOKE_SIZE_MULT = 1.3       -- bigger puffs (was 1.8 — smaller quads = far less fill)
local SMOKE_LIFETIME_MULT = 1.2   -- billow a bit longer (was 1.7 — fewer live particles)
local SMOKE_RATE_MULT = 0.8       -- thin the stream (was 1.3 — was over-emitting)
local SMOKE_ROT_EXTRA = 45        -- extra tumble (deg/s) for "more animated"
-- Hard ceiling on emission after scaling, so a heavy artist-authored Rate can't
-- reintroduce the overdraw. 36/sec × ~10s lifetime × 3 rigs is still a dense wall.
local MAX_SMOKE_RATE = 36
local SPARK_LIFETIME_MULT = 1.2   -- sparks/glow last a bit longer too
-- The "Last Smoke" emitter is the lingering tail: a touch bigger / longer (stacks
-- on top of the smoke boost) and it keeps emitting after the rest stop.
local LAST_SIZE_MULT = 1.25
local LAST_LIFETIME_MULT = 1.25
local LAST_EMIT_EXTRA = 4.5

local function scaleEmitterSize(pe: ParticleEmitter, mult: number)
	local scaled: { NumberSequenceKeypoint } = {}
	for _, k in pe.Size.Keypoints do
		table.insert(scaled, NumberSequenceKeypoint.new(k.Time, k.Value * mult, k.Envelope * mult))
	end
	pe.Size = NumberSequence.new(scaled)
end

local function scaleLifetime(pe: ParticleEmitter, mult: number)
	pe.Lifetime = NumberRange.new(pe.Lifetime.Min * mult, pe.Lifetime.Max * mult)
end

-- Enable every emitter / light / beam / trail in an authored Smoke rig (they're
-- saved disabled in the asset), boost it, and sort the "Last Smoke" emitter into
-- `lasts` (lingers latest); everything else — Start Smoke, Sparkles, Sparks,
-- Glow — goes into `primary` (stopped when the cloud stops biting).
local function prepRig(rig: Instance, primary: { Instance }, lasts: { Instance })
	for _, d in rig:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") or d:IsA("Light") then
			(d :: any).Enabled = true
			local isLast = string.find(d.Name, "Last") ~= nil
			if d:IsA("ParticleEmitter") then
				if string.find(d.Name, "Smoke") ~= nil then
					-- Bigger, denser, longer-lived, more tumble.
					scaleEmitterSize(d, SMOKE_SIZE_MULT)
					scaleLifetime(d, SMOKE_LIFETIME_MULT)
					d.Rate = math.min(d.Rate * SMOKE_RATE_MULT, MAX_SMOKE_RATE)
					d.RotSpeed = NumberRange.new(d.RotSpeed.Min - SMOKE_ROT_EXTRA, d.RotSpeed.Max + SMOKE_ROT_EXTRA)
				else
					scaleLifetime(d, SPARK_LIFETIME_MULT)
				end
				if isLast then
					-- Stacks on top of the smoke boost so the tail is the biggest.
					scaleEmitterSize(d, LAST_SIZE_MULT)
					scaleLifetime(d, LAST_LIFETIME_MULT)
				end
			end
			if isLast then
				table.insert(lasts, d)
			else
				table.insert(primary, d)
			end
		end
	end
end

return {
	Id = "SmokeScreen",
	Name = "Smoke Screen",
	Icon = "🌫️",
	Description = "Leaves a thick gray cloud behind your kart that blinds opponents driving through it.",
	Cooldown = 8.0,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Skin overlay slot: an authored Skins/<skinId>/VFX/Smoke (or
		-- Sounds/Hiss) wins over the default rig, else procedural fallback.
		local skin = Karts.getSkin(kart, "SmokeScreen")

		-- Spawn the cloud at the kart's BackMount attachment (artist-placed) so
		-- the smoke pours out the back; falls back to a body-local rear offset
		-- (kart local +Z is the rear) for karts without the mount. The spread
		-- still fans across the road along the kart's right axis.
		local centerCFrame = Karts.mountCFrame(kart, "SmokeScreen", "back", CFrame.new(0, 0.5, 10))
			or body.CFrame * CFrame.new(0, 0.5, 10)
		local rightVec = body.CFrame.RightVector

		-- Hidden anchor box used as the centroid for trigger checks and
		-- as parent for the asset rig. Sized to the full spread so
		-- workspace explorer can see what's happening.
		local cloud = Instance.new("Part")
		cloud.Name = "SmokeScreenCloud"
		cloud.Size = Vector3.new(SPREAD_WIDTH + 12, 24, 36)
		cloud.Anchored = true
		cloud.CanCollide = false
		cloud.CanQuery = false
		cloud.CanTouch = false
		cloud.Transparency = 1
		cloud.CFrame = centerCFrame
		cloud.Parent = workspace

		-- Authored Smoke rig (a Part named "Smoke" holding Star / Last /
		-- Sparkles under an Attachment, plus Glow + Sparks). We clone one rig per
		-- spread anchor so the cloud forms a wall across the road, enable every
		-- emitter (they're authored disabled), and keep the "Last" smoke going
		-- after the rest stop so it lingers latest. Falls back to the procedural
		-- layered emitters when no asset is authored.
		local primary: { Instance } = {} -- stopped when the cloud stops biting
		local lasts: { Instance } = {}    -- the "Last" smoke -- lingers longest
		local halfSpread = (SPREAD_ANCHORS - 1) / 2

		if Assets.has("SmokeScreen", "VFX/Smoke", skin) then
			for i = 1, SPREAD_ANCHORS do
				local offset = (i - 1 - halfSpread) * (SPREAD_WIDTH / math.max(SPREAD_ANCHORS - 1, 1))
				local rig = Assets.get("SmokeScreen", "VFX/Smoke", skin)
				if rig then
					if rig:IsA("BasePart") then
						rig.Anchored = true
						rig.CanCollide = false
						rig.CanQuery = false
						rig.CanTouch = false
						rig.CFrame = CFrame.new(centerCFrame.Position + rightVec * offset)
					end
					rig.Parent = cloud
					prepRig(rig, primary, lasts)
				end
			end
		else
			-- Procedural fallback: layered smoke emitters across the spread.
			for i = 1, SPREAD_ANCHORS do
				local offset = (i - 1 - halfSpread) * (SPREAD_WIDTH / math.max(SPREAD_ANCHORS - 1, 1))
				for layer = 1, 3 do
					local att = Instance.new("Attachment")
					att.Position = Vector3.new(
						offset + (layer - 2) * 1.5,
						(layer - 2) * 1.2,
						(layer - 2) * 2
					)
					att.WorldPosition = centerCFrame.Position + rightVec * offset + Vector3.new(0, (layer - 2) * 1.2, 0)
					att.Parent = cloud
					local pe = buildEmitter(layer)
					pe.Parent = att
					table.insert(primary, pe)
				end
			end
		end

		-- Optional looped hiss while the cloud is emitting.
		Assets.playSound("SmokeScreen", "Hiss", cloud, 0.5, skin)

		-- Stop the main emitters when the cloud stops biting; let the "Last"
		-- smoke keep emitting a few seconds longer so it trails off latest.
		task.delay(EMIT_DURATION, function()
			for _, e in primary do
				if e.Parent then (e :: any).Enabled = false end
			end
		end)
		task.delay(EMIT_DURATION + LAST_EMIT_EXTRA, function()
			for _, e in lasts do
				if e.Parent then (e :: any).Enabled = false end
			end
		end)
		-- Keep the cloud alive past the Last emitter's longer particle tail.
		Debris:AddItem(cloud, EMIT_DURATION + LAST_EMIT_EXTRA + PARTICLE_TAIL)

		-- Overlay logic only runs for the local client driving into the cloud,
		-- and not for the activator (you don't blind yourself).
		local lp = Players.LocalPlayer
		if not lp or lp.UserId == ownerId then return end

		local localKart = Karts.findByOwner(lp.UserId)
		local localBody = Karts.getBody(localKart)
		if not localKart or not localBody then return end

		-- The cloud only BITES (slow + blind) while it's actively emitting --
		-- once EMIT_DURATION passes the smoke is just dissipating particles
		-- and shouldn't grab a kart driving through the wisps. Deadline is
		-- computed and read on this same client, so os.clock() (driver-local,
		-- matching the integrator) is correct here -- no cross-machine stamp.
		local emitDeadline = os.clock() + EMIT_DURATION

		-- Scope owns the watcher so the Heartbeat can't leak if the kart
		-- despawns mid-cloud; it's force-cleaned on the safety timer below.
		local scope = Scope.new()

		-- Blind GUI is a one-shot (don't restack overlays); the slow re-arms
		-- every tick the kart is inside the cloud so sitting in it keeps you
		-- capped, and it lifts shortly after you punch out the far side.
		local blinded = false
		scope:Connect(RunService.Heartbeat, function()
			if not cloud.Parent or not localBody.Parent or not localKart.Parent then
				scope:Clean()
				return
			end
			if os.clock() > emitDeadline then return end
			if (localBody.Position - cloud.Position).Magnitude > CLOUD_RADIUS then return end

			-- Inside the active cloud: re-arm the authoritative slow on our own
			-- kart so the local integrator caps speed this window.
			Effects.slow(localKart, BLIND_SLOW_FACTOR, BLIND_SLOW_DURATION)

			if not blinded then
				-- Resolve PlayerGui BEFORE marking blinded — otherwise a momentary
				-- nil PlayerGui would latch blinded=true and the overlay would
				-- never draw for this entry. Retry next frame instead.
				local pg = lp:FindFirstChildOfClass("PlayerGui")
				if not pg then return end
				blinded = true

				local gui = Instance.new("ScreenGui")
				gui.Name = "SmokeScreenOverlay"
				gui.IgnoreGuiInset = true
				gui.ResetOnSpawn = false
				gui.DisplayOrder = 50
				gui.Parent = pg

				local frame = Instance.new("Frame")
				frame.Size = UDim2.new(1, 0, 1, 0)
				frame.BackgroundColor3 = Color3.fromRGB(110, 110, 115)
				frame.BackgroundTransparency = 0.1
				frame.BorderSizePixel = 0
				frame.Parent = gui

				TweenService:Create(frame, TweenInfo.new(2.5, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
					BackgroundTransparency = 1,
				}):Play()
				Debris:AddItem(gui, 2.6)
			end
		end)

		-- Safety: drop the watcher when the cloud goes away even if no entry.
		scope:CleanAfter(EMIT_DURATION + PARTICLE_TAIL + 0.1)
	end,
}
