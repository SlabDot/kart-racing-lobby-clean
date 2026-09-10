--!strict
--@title: AdminCue
--[[@description:
	Plays the server-wide sound an admin action fires (AdminCue remote). Separate from AdminAnnounce
	because a cue is not a banner: a Volt drop is heard and not written, and a forced-kart event is
	both. Named library sounds only, so a bad name is silence rather than an error.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local UiSound = require(script.Parent.UiSound)

local AdminCue = {}

local REMOTE = "AdminCue"
local VOLUME = 0.55

function AdminCue.Start()
	Network.onClient(REMOTE, function(name: any)
		if typeof(name) ~= "string" or not SoundKit.has(name) then
			return
		end
		-- Layered: these land alongside the announcement's own beat and must not be throttled away.
		UiSound.play(name, VOLUME, nil, true)
	end)
end

return AdminCue
