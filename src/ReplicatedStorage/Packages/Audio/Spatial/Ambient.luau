--!nonstrict
-- Audio/Ambient: client-side zone soundscapes with fade-in/out layering.
--
-- Ambient.zone({
--   parts    = { workspace.Areas.Cave },
--   sound    = ReplicatedStorage.Sounds.CaveDrips,
--   volume   = 0.5,
--   fadeSecs = 1.5,
-- })
-- Returns a handle with :Destroy(); overlapping zones layer rather than replace.

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")
local SoundService      = game:GetService("SoundService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Audio    = Packages.Audio
local Maid     = require(Packages.Maid)
local Motion   = require(Packages.Motion)
local Mixer    = require(Audio.Mixer)

local Ambient = {}

local POLL_HZ = 4
local DEFAULT_FADE = 1.0

local function inPart(part: BasePart, pos: Vector3): boolean
	local lp = part.CFrame:PointToObjectSpace(pos)
	local hs = part.Size * 0.5
	return math.abs(lp.X) <= hs.X and math.abs(lp.Y) <= hs.Y and math.abs(lp.Z) <= hs.Z
end

local function localRootPos(): Vector3?
	local lp = Players.LocalPlayer
	if not lp then return nil end
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	return root and root.Position or nil
end

function Ambient.zone(cfg)
	assert(RunService:IsClient(), "Ambient.zone: must run on the client")
	assert(cfg and cfg.parts and cfg.sound, "Ambient.zone: parts and sound required")

	local parts    = typeof(cfg.parts) == "Instance" and { cfg.parts } or cfg.parts
	local template: Sound = cfg.sound
	local volume   = cfg.volume or template.Volume or 1
	local fadeSecs = cfg.fadeSecs or DEFAULT_FADE

	local maid = Maid.new()

	-- Each zone gets its own looping clone so overlaps layer naturally.
	local clone = template:Clone()
	clone.Looped = true
	clone.Volume = 0
	clone.SoundGroup = Mixer.group("Ambient")
	clone.Parent = SoundService
	clone:Play()
	maid.sound = clone  -- keyed so we can hand off cleanup on graceful Destroy

	local inside = false
	local activeTween = nil

	local function fadeTo(target: number)
		if activeTween then Motion.cancel(activeTween); activeTween = nil end
		activeTween = Motion.tween(clone, { Volume = target }, fadeSecs)
	end

	local accum = 0
	local interval = 1 / POLL_HZ
	maid:Give(RunService.Heartbeat:Connect(function(dt)
		accum += dt
		if accum < interval then return end
		accum = 0
		local pos = localRootPos()
		local nowInside = false
		if pos then
			for _, part in ipairs(parts) do
				if part.Parent and inPart(part, pos) then nowInside = true; break end
			end
		end
		if nowInside and not inside then
			inside = true
			fadeTo(volume)
		elseif not nowInside and inside then
			inside = false
			fadeTo(0)
		end
	end))

	local handle = {}
	function handle:isInside(): boolean return inside end
	function handle:setVolume(v: number)
		volume = v
		if inside then fadeTo(volume) end
	end
	function handle:Destroy()
		if activeTween then Motion.cancel(activeTween); activeTween = nil end
		-- Hand off the clone before tearing down the maid so we can fade it out.
		maid.sound = nil
		Motion.tween(clone, { Volume = 0 }, fadeSecs):finally(function()
			if clone then clone:Destroy() end
		end)
		maid:Destroy()
	end
	return handle
end

return Ambient
