--!nonstrict
-- Audio/SFX: registered Sound library with 2D/3D one-shots.
--
-- SFX.registerLibrary(ReplicatedStorage.Sounds)
-- SFX.play("Click")                                    -- 2D, fire-and-forget
-- SFX.playAt("Explosion", part, { volume = 1, pitch = 1, falloff = 60 })
-- SFX.playRandom({"Step1","Step2","Step3"}, part)      -- random pick
-- SFX.preload({"Click","Hover","Buy"})                 -- ContentProvider warm

local ContentProvider   = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService      = game:GetService("SoundService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Audio    = Packages.Audio
local Mixer    = require(Audio.Mixer)

local SFX = {}

local PITCH_VARIANCE = 0.05  -- ±5% on non-UI sounds

local _libs = {}   -- list of Folders to search
local _cache = {}  -- name -> Sound template (first hit wins)

local function findInLib(lib: Instance, name: string): Sound?
	local direct = lib:FindFirstChild(name)
	if direct and direct:IsA("Sound") then return direct end
	-- Allow nested folders so callers can group by category.
	for _, descendant in ipairs(lib:GetDescendants()) do
		if descendant.Name == name and descendant:IsA("Sound") then
			return descendant
		end
	end
	return nil
end

local function resolve(name: string): Sound?
	local hit = _cache[name]
	if hit and hit.Parent then return hit end
	for _, lib in ipairs(_libs) do
		local s = findInLib(lib, name)
		if s then _cache[name] = s; return s end
	end
	return nil
end

local function applyPitch(sound: Sound, pitch: number?, allowVariance: boolean)
	local base = pitch or 1
	if allowVariance then
		base = base * (1 + (math.random() * 2 - 1) * PITCH_VARIANCE)
	end
	-- Roblox uses PlaybackSpeed for pitch.
	sound.PlaybackSpeed = base
end

local function autoDestroyOnEnd(sound: Sound)
	local conn
	conn = sound.Ended:Connect(function()
		if conn then conn:Disconnect() end
		sound:Destroy()
	end)
	-- Safety: if it never fires Ended (looped or zero-length), kill on Stopped.
	sound.Stopped:Connect(function()
		if conn then conn:Disconnect(); conn = nil end
		sound:Destroy()
	end)
end

function SFX.registerLibrary(folder: Instance)
	assert(folder, "SFX.registerLibrary: folder is nil")
	for _, lib in ipairs(_libs) do
		if lib == folder then return end
	end
	table.insert(_libs, folder)
	_cache = {}  -- invalidate
end

function SFX.play(name: string, opts): Sound?
	local template = resolve(name)
	if not template then
		warn("SFX.play: unknown sound '" .. tostring(name) .. "'")
		return nil
	end
	opts = opts or {}
	local clone = template:Clone()
	clone.Volume = opts.volume or template.Volume
	applyPitch(clone, opts.pitch, opts.variance ~= false and opts.ui ~= true)
	clone.SoundGroup = Mixer.group(opts.bus or (opts.ui and "UI" or "SFX"))
	clone.Parent = SoundService
	clone:Play()
	autoDestroyOnEnd(clone)
	return clone
end

function SFX.playAt(name: string, target: Instance, opts): Sound?
	local template = resolve(name)
	if not template then
		warn("SFX.playAt: unknown sound '" .. tostring(name) .. "'")
		return nil
	end
	opts = opts or {}
	local clone = template:Clone()
	clone.Volume = opts.volume or template.Volume
	applyPitch(clone, opts.pitch, opts.variance ~= false)
	if opts.falloff then
		clone.RollOffMaxDistance = opts.falloff
	end
	if opts.minDistance then
		clone.RollOffMinDistance = opts.minDistance
	end
	clone.SoundGroup = Mixer.group(opts.bus or "SFX")
	clone.Parent = target
	clone:Play()
	autoDestroyOnEnd(clone)
	return clone
end

function SFX.playRandom(names: { string }, target: Instance?, opts): Sound?
	if not names or #names == 0 then return nil end
	local pick = names[math.random(1, #names)]
	if target then
		return SFX.playAt(pick, target, opts)
	else
		return SFX.play(pick, opts)
	end
end

function SFX.preload(names: { string })
	local assets = {}
	for _, name in ipairs(names) do
		local template = resolve(name)
		if template then
			table.insert(assets, template)
		else
			warn("SFX.preload: missing '" .. tostring(name) .. "'")
		end
	end
	if #assets > 0 then
		task.spawn(function()
			pcall(ContentProvider.PreloadAsync, ContentProvider, assets)
		end)
	end
end

function SFX.exists(name: string): boolean
	return resolve(name) ~= nil
end

function SFX.clearCache()
	_cache = {}
end

return SFX
