--@title: DeviceService
--[[@description: Stores each player's input device (pc / mobile / console) as a DeviceType player
	attribute, reported once by the client (DeviceController). The server can't detect device on its
	own, so the displays (queue / training PlayerCards) read this attribute via ProfileInfo to show a
	🖥/📱/🎮 glyph for everyone — not just the local player. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)

local VALID = { pc = true, mobile = true, console = true }

local DeviceService = {}

-- DeviceType is a replicated attribute every display reads, and the honest client reports once (twice
-- if it switches device mid-session).
local reportLimit = RateLimit.New(1)

function DeviceService:Init()
	Network.getRemoteEvent("ReportDevice")
end

function DeviceService:Start()
	Network.OnServerEvent("ReportDevice"):Connect(function(player, device)
		if not reportLimit:CheckRate(player) then
			return
		end
		if type(device) == "string" and VALID[device] then
			player:SetAttribute("DeviceType", device)
		end
	end)
end

return DeviceService
