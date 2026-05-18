-- SoundManager: client-only audio engine. No-ops safely on the server.
local RunService = game:GetService("RunService")
if RunService:IsServer() then return {} end

-- Audio disabled — current rbxassetids point at non-Sound assets and spam
-- "Asset type does not match requested type" errors. Re-enable once a new
-- pack is imported and SoundDefs.lua holds valid Sound asset ids.
do
    local Stub = {}
    function Stub.play()      end
    function Stub.playMusic() end
    function Stub.stopMusic() end
    function Stub.setVolume() end
    function Stub.getVolume() return 0 end
    return Stub
end

local SoundService    = game:GetService("SoundService")
local TweenService    = game:GetService("TweenService")
local ContentProvider = game:GetService("ContentProvider")

local Defs = require(script.Parent.SoundDefs)

-- ── SoundGroups ───────────────────────────────────────────────────────────────
-- Each group's .Volume is the master multiplier for its category.
-- SoundManager.setVolume("music", 0.5) just sets musicGroup.Volume — Roblox
-- applies the multiplier to every child Sound automatically, even mid-tween.

local musicGroup  = Instance.new("SoundGroup")
musicGroup.Name   = "Music"
musicGroup.Volume = 1
musicGroup.Parent = SoundService

local sfxGroup    = Instance.new("SoundGroup")
sfxGroup.Name     = "SFX"
sfxGroup.Volume   = 1
sfxGroup.Parent   = SoundService

-- ── Build instances ───────────────────────────────────────────────────────────
local tracks = {}   -- [name] = { sound: Sound, vol: number }
local sfx    = {}   -- [name] = Sound

for name, def in pairs(Defs.music) do
    local s      = Instance.new("Sound")
    s.Name       = name
    s.SoundId    = def.id
    s.Volume     = 0        -- starts silent; playMusic fades it in
    s.Looped     = true
    s.Parent     = musicGroup
    tracks[name] = { sound = s, vol = def.vol }
end

for name, def in pairs(Defs.sfx) do
    local s   = Instance.new("Sound")
    s.Name    = name
    s.SoundId = def.id
    s.Volume  = def.vol
    s.Looped  = false
    s.Parent  = sfxGroup
    sfx[name] = s
end

-- Preload asynchronously; first plays are gapless once this finishes.
task.spawn(function()
    local assets = {}
    for _, t in pairs(tracks) do table.insert(assets, t.sound) end
    for _, s in pairs(sfx)    do table.insert(assets, s) end
    ContentProvider:PreloadAsync(assets)
end)

-- ── Internal state ────────────────────────────────────────────────────────────
local SoundManager = {}
local activeTrack  = nil                          -- currently playing music Sound

local FADE_IN  = TweenInfo.new(1.5, Enum.EasingStyle.Sine, Enum.EasingDirection.In)
local FADE_OUT = TweenInfo.new(1.5, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)

-- ── Public API ────────────────────────────────────────────────────────────────

-- Fire a one-shot SFX by name. No-ops silently on unknown names.
function SoundManager.play(name)
    local s = sfx[name]
    if s then s:Play() end
end

-- Crossfade to a music track. No-ops if the track is already playing.
function SoundManager.playMusic(name)
    local def = tracks[name]
    if not def then return end
    local next = def.sound
    if next == activeTrack and next.IsPlaying then return end

    if activeTrack and activeTrack.IsPlaying then
        local prev = activeTrack
        TweenService:Create(prev, FADE_OUT, { Volume = 0 }):Play()
        -- Stop after fade; bail if another track took over in the meantime.
        task.delay(1.5, function()
            if prev ~= activeTrack then
                prev:Stop()
                prev.Volume = 0
            end
        end)
    end

    activeTrack = next
    next.Volume = 0
    next:Play()
    -- Individual Volume × SoundGroup.Volume = effective volume.
    -- Tweening the individual volume handles crossfade; the group
    -- handles the user's master music preference.
    TweenService:Create(next, FADE_IN, { Volume = def.vol }):Play()
end

-- Fade out and stop the current music track.
-- fadeSecs defaults to 1.5 if not provided.
function SoundManager.stopMusic(fadeSecs)
    if not activeTrack then return end
    local prev  = activeTrack
    activeTrack = nil
    local info  = TweenInfo.new(fadeSecs or 1.5, Enum.EasingStyle.Sine, Enum.EasingDirection.In)
    local tween = TweenService:Create(prev, info, { Volume = 0 })
    tween:Play()
    tween.Completed:Connect(function()
        prev:Stop()
        prev.Volume = 0
    end)
end

-- Set the master volume for a category (0–1).
-- kind = "music" | "sfx"
-- Takes effect instantly on all currently playing sounds in that category.
function SoundManager.setVolume(kind, value)
    value = math.clamp(value, 0, 1)
    if kind == "music" then
        musicGroup.Volume = value
    elseif kind == "sfx" then
        sfxGroup.Volume = value
    end
end

-- Returns the current master volume for a category (0–1).
function SoundManager.getVolume(kind)
    if kind == "music" then return musicGroup.Volume
    elseif kind == "sfx" then return sfxGroup.Volume
    else return 1 end
end

return SoundManager
