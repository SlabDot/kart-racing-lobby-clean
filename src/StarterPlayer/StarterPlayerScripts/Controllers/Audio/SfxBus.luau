--!strict
--@title: SfxBus
--[[@description:
	The SFX mixer. Applies the settings panel's enable/volume to the "SFX" SoundGroup (SoundKit owns
	the group itself), and adopts strays -- sounds nothing routed, because the SERVER created them or
	they were authored into the place file. Those two can't be fixed at the call site: a group made on
	the server would replicate as a second "SFX", and a Sound authored into a kart never passes
	through our code at all.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)

local SfxBus = {}

-- SoundGroup.Volume runs to 10, so the 0..1 slider scales this master gain rather than being the
-- ceiling. Library cues are authored quiet (0.28-0.6), so a flat 1.0 sits under the music; 2.5 was
-- the overcorrection that put every cue on top of it.
local GAIN = 1.7

-- `enabled` folds in Mute All; `volume` is the raw 0..1 slider.
function SfxBus.apply(enabled: boolean, volume: number)
	local grp = SoundKit.sfxGroup()
	if grp then
		grp.Volume = if enabled then volume * GAIN else 0
	end
end

-- Already grouped means Music, which has its own fader — MusicController assigns the group before it
-- parents the track, so a music sound is never in flight here ungrouped.
local function adopt(inst: Instance)
	if not inst:IsA("Sound") or inst.SoundGroup ~= nil then
		return
	end
	local grp = SoundKit.sfxGroup()
	if grp then
		inst.SoundGroup = grp
	end
end

local function watch(root: Instance)
	for _, d in root:GetDescendants() do
		adopt(d)
	end
	root.DescendantAdded:Connect(adopt)
end

function SfxBus:Init()
	SoundKit.sfxGroup() -- before any controller plays anything, so nothing is born ungrouped
end

function SfxBus:Start()
	-- workspace.DescendantAdded is busy during a race (every VFX clone walks its whole tree through
	-- here), so the callback stays one IsA check. Cheaper than the alternative, which is a sound the
	-- player muted and can't.
	watch(workspace)
	watch(SoundService)
	local playerGui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if playerGui then
		watch(playerGui)
	end
end

return SfxBus
