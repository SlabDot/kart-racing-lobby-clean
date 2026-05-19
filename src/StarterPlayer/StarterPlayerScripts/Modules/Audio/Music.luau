-- Shuffled playlist from SoundService.Playlist.

local SoundService = game:GetService("SoundService")

local Music = {}

local SONG_VOLUME = 0.6
local GAP_SECONDS = 2

local function shuffle(t)
	for i = #t, 2, -1 do
		local j = math.random(i)
		t[i], t[j] = t[j], t[i]
	end
end

function Music.Start()
	local playlist = SoundService:WaitForChild("Playlist", 10)
	if not playlist then
		warn("[Music] SoundService.Playlist not found — music disabled")
		return
	end
	local songs = playlist:GetChildren()
	if #songs == 0 then return end

	task.spawn(function()
		while true do
			shuffle(songs)
			for _, song in ipairs(songs) do
				if song:IsA("Sound") then
					song.Volume = SONG_VOLUME
					song:Play()
					song.Ended:Wait()
					task.wait(GAP_SECONDS)
				end
			end
		end
	end)
end

return Music
