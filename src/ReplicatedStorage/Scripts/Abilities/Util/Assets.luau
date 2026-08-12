--!strict
--@title: Abilities.Util.Assets
--[[
	Asset loader for ability VFX / Models / Sounds. Returns nil (never yields) when
	an asset is missing so callers fall back to procedural; assets are an upgrade.

	Layout: ReplicatedStorage.Assets.AbilityAssets.<AbilityId>.<Category>.<Name>
	  A skinId resolves Skins/<skinId>/<path> first, then <path>, then nil.

	API:
	  Assets.get(abilityId, "VFX/Burst", skinId?)   -> Instance? (clone)
	  Assets.has(abilityId, "Sounds/Pop")           -> boolean
	  Assets.getFolder(abilityId, "VFX", skinId?)   -> Folder? (live; do not mutate)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Assets = {}

-- Used only by playSoundWithFallback. VFX requires nothing, so no dependency cycle.
local VFX = require(script.Parent.VFX)
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local AbilitySweep = require(script.Parent:WaitForChild("AbilitySweep"))
local SoundKit = require(script.Parent.Parent.Parent:WaitForChild("SoundKit"))

local ROOT_NAME = "AbilityAssets"

local function getRoot(): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	if not assets then return nil end
	return assets:FindFirstChild(ROOT_NAME)
end

local function resolveByPath(parent: Instance, path: string): Instance?
	local cur: Instance = parent
	for segment in string.gmatch(path, "[^/]+") do
		local nxt = cur:FindFirstChild(segment)
		if not nxt then return nil end
		cur = nxt
	end
	return cur
end

-- Live (uncloned) Instance at AbilityAssets/<id>/<path>, skin overlay first.
local function resolveSkinned(abilityId: string, path: string, skinId: string?): Instance?
	local root = getRoot()
	if not root then return nil end
	local abilityFolder = root:FindFirstChild(abilityId)
	if not abilityFolder then return nil end
	if skinId and #skinId > 0 then
		local skinned = resolveByPath(abilityFolder, "Skins/" .. skinId .. "/" .. path)
		if skinned then return skinned end
	end
	return resolveByPath(abilityFolder, path)
end

-- ── Warm spares ──────────────────────────────────────────────────────────────
-- SOME AUTHORED ASSETS ARE EXPENSIVE TO CLONE, and a cast is the worst moment to pay for one.
-- Measured in Studio: Shield/VFX/Bubble is 339 instances (150 parts, 148 of them MeshParts) and
-- ~6 ms to clone; Rocket/Models/KartRPG ~3 ms; BlackHole/VFX/BlackHole ~1.2 ms. That lands on EVERY
-- client that renders the cast, in the same frame as the particles, the sound and (for the victim)
-- the hit — so the effect the player is meant to read arrives with a stutter attached.
--
-- The work cannot be made cheaper (the instance count IS the effect: 148 tiles that tween
-- individually). It can be moved. A warmed key keeps one ready-made clone parked, hands it over on
-- the next get(), and builds the replacement a beat later — while the shield is already up and
-- nothing else is happening. Each clone is still used exactly once, so nothing has to be reset and
-- no live effect is ever shared; this is a pre-build, not an object pool.
--
-- Keys arm themselves on first use (see warmOnUse below), so nothing needs wiring into the match
-- lifecycle and an asset nobody casts is never cloned.
local spares: { [string]: Instance } = {}
local warmedKeys: { [string]: boolean } = {}
local useCount: { [string]: number } = {}
local refillQueue: { { key: string, abilityId: string, path: string, skinId: string? } } = {}
local draining = false
-- Long enough to land clear of the cast that emptied it, and spaced so a grid casting at once can't
-- stack every rebuild into one frame.
local REFILL_DELAY = 0.6
local REFILL_SPACING = 0.15
-- WHAT GETS WARMED. Both conditions, because either alone is wrong: size alone would park a clone of
-- every heavy asset the GARAGE previews as a player browses the catalogue (each previewed once,
-- never again), and repeat-use alone would warm trivia. Cast something heavy twice and it arms.
local WARM_MIN_DESCENDANTS = 24
local WARM_MIN_USES = 2

local function keyOf(abilityId: string, path: string, skinId: string?): string
	return abilityId .. "\0" .. path .. "\0" .. (skinId or "")
end

local buildSpare: (abilityId: string, path: string, skinId: string?) -> ()

local function scheduleRefill(abilityId: string, path: string, skinId: string?)
	local key = keyOf(abilityId, path, skinId)
	for _, q in refillQueue do
		if q.key == key then return end
	end
	table.insert(refillQueue, { key = key, abilityId = abilityId, path = path, skinId = skinId })
	if draining then return end
	draining = true
	task.delay(REFILL_DELAY, function()
		while #refillQueue > 0 do
			local job = table.remove(refillQueue, 1) :: any
			buildSpare(job.abilityId, job.path, job.skinId)
			if #refillQueue > 0 then
				task.wait(REFILL_SPACING)
			end
		end
		draining = false
	end)
end

-- A CLONE of the asset at AbilityAssets/<id>/<path> (caller owns it). Nil if missing.
-- Tagged for AbilitySweep here, at the one place every authored ability asset is cloned — the clone
-- may end up welded to a kart or parented to a character, where no folder sweep can reach it.
-- Routed onto the SFX bus for the same reason: this is the ONE door every ability sound comes
-- through — one-shots, the hand-managed loops (BlackHole's Hum, UFO's Hovering), skin overrides and
-- the Sounds buried inside authored VFX rigs. They were all born ungrouped, which is why nitro and
-- the rest kept playing with the SFX slider at zero. Same reasoning for the falloff widening.
local function freshClone(found: Instance): Instance
	return AbilitySweep.mark(VFX.tuneSound(SoundKit.route(found:Clone())))
end

function buildSpare(abilityId: string, path: string, skinId: string?)
	local key = keyOf(abilityId, path, skinId)
	if spares[key] then return end
	local found = resolveSkinned(abilityId, path, skinId)
	if not found then return end
	spares[key] = freshClone(found)
end

function Assets.get(abilityId: string, path: string, skinId: string?): Instance?
	local key = keyOf(abilityId, path, skinId)
	local spare = spares[key]
	if spare then
		spares[key] = nil
		scheduleRefill(abilityId, path, skinId)
		return spare
	end
	local found = resolveSkinned(abilityId, path, skinId)
	if not found then return nil end
	-- No spare: pay inline, as it always did. Arm (or re-arm, if the queue was busy last time) on the
	-- way out, so the NEXT cast of anything heavy takes a ready clone instead.
	local n = (useCount[key] or 0) + 1
	useCount[key] = n
	if warmedKeys[key] then
		scheduleRefill(abilityId, path, skinId)
	elseif n >= WARM_MIN_USES and #found:GetDescendants() >= WARM_MIN_DESCENDANTS then
		warmedKeys[key] = true
		scheduleRefill(abilityId, path, skinId)
	end
	return freshClone(found)
end

-- Build a key's spare NOW, for a caller that knows a calm moment (a race about to start, an ability
-- just equipped) and would rather the first cast not pay for it.
function Assets.prewarm(abilityId: string, path: string, skinId: string?)
	warmedKeys[keyOf(abilityId, path, skinId)] = true
	buildSpare(abilityId, path, skinId)
end

-- Every asset of one ability that is heavy enough to be worth parking, without the caller having to
-- know which paths that ability uses. Spread across frames: the point is to be invisible, and
-- building four Shield-sized clones back to back would be its own hitch.
function Assets.prewarmAbility(abilityId: string, skinId: string?)
	for _, category in { "VFX", "Models" } do
		local folder = Assets.getFolder(abilityId, category, skinId)
		if folder then
			for _, item in folder:GetChildren() do
				if #item:GetDescendants() >= WARM_MIN_DESCENDANTS then
					Assets.prewarm(abilityId, category .. "/" .. item.Name, skinId)
					task.wait()
				end
			end
		end
	end
end

function Assets.has(abilityId: string, path: string, skinId: string?): boolean
	return resolveSkinned(abilityId, path, skinId) ~= nil
end

-- The LIVE folder (not a clone) for iterating a category. Do not reparent/destroy it.
-- A skinId prefers Skins/<skinId>/<path>, but only when that folder has contents: most skin
-- folders are stubs, and returning an empty one would render nothing instead of the default.
function Assets.getFolder(abilityId: string, path: string?, skinId: string?): Folder?
	local root = getRoot()
	if not root then return nil end
	local abilityFolder = root:FindFirstChild(abilityId)
	if not abilityFolder then return nil end
	local function folderAt(p: string?): Folder?
		local target: Instance = abilityFolder
		if p and #p > 0 then
			local r = resolveByPath(abilityFolder, p)
			if not r then return nil end
			target = r
		end
		return if target:IsA("Folder") then target :: Folder else nil
	end
	if skinId and #skinId > 0 then
		local suffix = if path and #path > 0 then "/" .. path else ""
		local skinned = folderAt("Skins/" .. skinId .. suffix)
		if skinned and #skinned:GetChildren() > 0 then
			return skinned
		end
	end
	return folderAt(path)
end

-- Clone Sounds/<name>, parent + play it, schedule destruction. Nil if missing.
function Assets.playSound(abilityId: string, name: string, parent: Instance, volume: number?, skinId: string?): Sound?
	local clone = Assets.get(abilityId, "Sounds/" .. name, skinId)
	if not clone or not clone:IsA("Sound") then return nil end
	if volume then clone.Volume = VFX.gain(volume) end
	clone.Parent = parent
	clone:Play()
	local Debris = game:GetService("Debris")
	Debris:AddItem(clone, math.max(clone.TimeLength + 0.25, 5))
	return clone
end

-- Asset-first sound with a raw-id fallback. Nil if the fallback was used.
function Assets.playSoundWithFallback(abilityId: string, name: string, parent: Instance, volume: number, fallbackId: string, fallbackVolume: number?, skinId: string?): Sound?
	local s = Assets.playSound(abilityId, name, parent, volume, skinId)
	if not s then
		VFX.playSound(parent, fallbackId, fallbackVolume or volume)
	end
	return s
end

-- Clone VFX/<name>, parent it at `cframe`, auto-clean after `lifetime`. Nil if missing.
function Assets.spawnVFX(abilityId: string, name: string, parent: Instance, cframe: CFrame, lifetime: number, skinId: string?): Instance?
	local clone = Assets.get(abilityId, "VFX/" .. name, skinId)
	if not clone then return nil end
	if clone:IsA("BasePart") then
		clone.CFrame = cframe
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
	elseif clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(cframe)
		end
	elseif clone:IsA("Attachment") then
		clone.WorldCFrame = cframe
	end
	clone.Parent = parent
	-- Authored emitters ship DISABLED (they're toggled on when the ability fires). Enable continuous
	-- ones for the lifetime + fire one-shot EmitCount bursts, or spawnVFX renders nothing (the same
	-- issue the Garage preview hit). Debris removal below stops them at `lifetime`.
	local function activate(d: Instance)
		if d:IsA("ParticleEmitter") then
			local n = d:GetAttribute("EmitCount")
			if typeof(n) == "number" and n > 0 then
				d:Emit(n)
			else
				d.Enabled = true
			end
		elseif d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
			(d :: any).Enabled = true
		end
	end
	activate(clone)
	for _, d in clone:GetDescendants() do
		activate(d)
	end
	local Debris = game:GetService("Debris")
	Debris:AddItem(clone, lifetime)
	return clone
end

-- One-shot VFX burst: clone VFX/<name>, place it at `cframe`, fire every emitter's
-- authored @EmitCount, then auto-clean. Attachments (which can't sit in workspace) ride
-- a temp invisible anchor part; Parts/Models are placed directly. Returns true if the
-- asset existed. For appear/disappear "pop" effects where parenting alone won't emit.
function Assets.burstVFX(abilityId: string, name: string, cframe: CFrame, skinId: string?): boolean
	local clone = Assets.get(abilityId, "VFX/" .. name, skinId)
	if not clone then
		return false
	end
	local toClean: Instance = clone
	if clone:IsA("Attachment") then
		local host = Instance.new("Part")
		host.Transparency = 1
		host.Size = Vector3.one
		host.Anchored = true
		host.CanCollide = false
		host.CanQuery = false
		host.CanTouch = false
		host.CFrame = cframe
		clone.Parent = host
		host.Parent = MatchScene.localVfxParent()
		toClean = host
	elseif clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.CFrame = cframe
		clone.Parent = MatchScene.localVfxParent()
	elseif clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(cframe)
		end
		clone.Parent = MatchScene.localVfxParent()
	else
		clone:Destroy()
		return false
	end
	local maxLife = 0.5
	local function fire(d: Instance)
		if d:IsA("ParticleEmitter") then
			local n = d:GetAttribute("EmitCount")
			d:Emit(if typeof(n) == "number" and n > 0 then n else 12)
			maxLife = math.max(maxLife, d.Lifetime.Max)
		end
	end
	fire(clone)
	for _, d in clone:GetDescendants() do
		fire(d)
	end
	game:GetService("Debris"):AddItem(toClean, maxLife + 0.4)
	return true
end

-- Recolour a cloned VFX in place: every emitter becomes `from`, or ramps `from` -> `to` across each
-- particle's life. Lets a skin be a COLOUR rather than a duplicated copy of the whole pack — see
-- NitroBoost's FlamePalette, where 23 emitters all share one flat colour so a scheme is 1-2 values.
-- Near-black / desaturated keypoints are left alone: in packs that have them they're the soot and
-- smoke that give the effect depth, and recolouring those flattens it.
-- `ramp` is 1-3+ colours spread evenly across each particle's life (core -> mid -> tip), so a scheme
-- can grade the way real flame does instead of being one flat wash.
function Assets.recolourVFX(inst: Instance, ramp: { Color3 })
	if #ramp == 0 then
		return
	end
	local function sample(t: number): Color3
		if #ramp == 1 then
			return ramp[1]
		end
		local x = math.clamp(t, 0, 1) * (#ramp - 1)
		local i = math.min(math.floor(x) + 1, #ramp - 1)
		return ramp[i]:Lerp(ramp[i + 1], x - (i - 1))
	end
	local function isSoot(c: Color3): boolean
		local _, s, v = Color3.toHSV(c)
		return v < 0.25 or s < 0.15
	end
	local function reseq(seq: ColorSequence): ColorSequence
		-- A pack carrying soot/smoke keeps its own keypoint structure (those stay untouched, or the
		-- effect flattens); a uniformly-lit pack is rebuilt on the ramp's OWN stops, which is what
		-- lets a 3-colour scheme show all three even though the source has only two keypoints.
		local hasSoot = false
		for _, kp in seq.Keypoints do
			if isSoot(kp.Value) then
				hasSoot = true
				break
			end
		end
		local kps = {}
		if hasSoot then
			for _, kp in seq.Keypoints do
				table.insert(kps, ColorSequenceKeypoint.new(kp.Time, if isSoot(kp.Value) then kp.Value else sample(kp.Time)))
			end
		else
			for i = 1, math.max(#ramp, 2) do
				local t = (i - 1) / (math.max(#ramp, 2) - 1)
				table.insert(kps, ColorSequenceKeypoint.new(t, sample(t)))
			end
		end
		return ColorSequence.new(kps)
	end
	local function apply(d: Instance)
		if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") then
			(d :: any).Color = reseq((d :: any).Color)
		elseif d:IsA("Light") then
			(d :: any).Color = sample(0.5)
		end
	end
	apply(inst)
	for _, d in inst:GetDescendants() do
		apply(d)
	end
end

return Assets
