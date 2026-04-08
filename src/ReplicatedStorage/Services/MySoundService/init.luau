local MySoundService = {}

--------------------------------------------------------------------------------------------------------------
local SoundService = game:GetService("SoundService")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function MySoundService.GetPitchRange(basePitch: number, pitchRange: number?)
	if not pitchRange then pitchRange = 0 end
	return Vector2.new(basePitch - pitchRange, basePitch + pitchRange)	
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function MySoundService.PlaySound_UI(soundId: string, volume: number?, pitchRange: Vector2?)
	local sound = Instance.new("Sound")
	sound.Parent = SoundService
	sound.SoundId = "rbxassetid://" .. soundId
	sound.PlayOnRemove = false
	sound.RollOffMode = Enum.RollOffMode.Linear
	sound.Looped = false
	
	sound.Volume = volume or 1

	-- Random pitch support
	if pitchRange then
		local minPitch, maxPitch = pitchRange.X, pitchRange.Y
		sound.PlaybackSpeed = math.random() * (maxPitch - minPitch) + minPitch
	else
		sound.PlaybackSpeed = 1
	end

	sound:Play()

	-- Auto-destroy when done
	sound.Ended:Once(function()
		sound:Destroy()
	end)
	
	return sound
end

--[[
	Get a reference to the sound instance, then use the :Destroy() method to clean it up.
]]
function MySoundService.PlayMusic(soundId: string, volume: number?, looped: boolean?)
	local sound = Instance.new("Sound")
	sound.Parent = SoundService
	sound.SoundId = "rbxassetid://" .. soundId
	sound.PlayOnRemove = false
	sound.RollOffMode = Enum.RollOffMode.Linear
	
	sound.Volume = volume or 1
	sound.PlaybackSpeed = 1
	sound.Looped = looped or true
	
	sound:Play()

	return sound -- YOU manage when to stop it
end

function MySoundService.PlaySound_CharacterWorld(character: Model, soundId: string, volume: number?, pitchRange: Vector2?)
	local hrp = character:FindFirstChild("HumanoidRootPart")
	if not hrp then return end

	local sound = Instance.new("Sound")
	sound.Parent = hrp
	sound.SoundId = "rbxassetid://" .. soundId
	sound.PlayOnRemove = false
	sound.RollOffMode = Enum.RollOffMode.Linear
	sound.Looped = false
	
	sound.Volume = volume or 1
	
	sound.RollOffMaxDistance = 75 -- max distance player can hear it
	sound.RollOffMinDistance = 20 -- area from which sound emits
	
		-- Random pitch support
	if pitchRange then
		local minPitch, maxPitch = pitchRange.X, pitchRange.Y
		sound.PlaybackSpeed = math.random() * (maxPitch - minPitch) + minPitch
	else
		sound.PlaybackSpeed = 1
	end

	sound:Play()

	-- Clean up after playing
	sound.Ended:Once(function()
		sound:Destroy()
	end)
end

function MySoundService.PlaySound_WorldPosition(position: Vector3, soundId: string, volume: number?, pitchRange: Vector2?, rollOffMinDistance: number?, rollOffMaxDistance: number?)
	
	-- Create sound part
	local soundPart = Instance.new("Part")
	soundPart.Parent = SoundService
	
	soundPart.Anchored = true
	soundPart.CanCollide = false
	soundPart.CanQuery = false
	soundPart.CanTouch = false
	soundPart.Transparency = 1

	soundPart.Position = position
	
	-- Create Sound
	local sound = Instance.new("Sound")
	sound.Parent = soundPart
	sound.SoundId = "rbxassetid://" .. soundId
	sound.PlayOnRemove = false
	sound.RollOffMode = Enum.RollOffMode.Linear
	sound.Looped = false
	
	sound.Volume = volume or 1
	
	sound.RollOffMinDistance = rollOffMinDistance or 20 -- area from which sound emits
	sound.RollOffMaxDistance = rollOffMaxDistance or 75 -- max distance player can hear it

	-- Random pitch support
	if pitchRange then
		local minPitch, maxPitch = pitchRange.X, pitchRange.Y
		sound.PlaybackSpeed = math.random() * (maxPitch - minPitch) + minPitch
	else
		sound.PlaybackSpeed = 1
	end
	
	sound:Play()
	
	-- Clean up after playing
	sound.Ended:Once(function()
		soundPart:Destroy()
	end)
end
--------------------------------------------------------------------------------------------------------------

return MySoundService
