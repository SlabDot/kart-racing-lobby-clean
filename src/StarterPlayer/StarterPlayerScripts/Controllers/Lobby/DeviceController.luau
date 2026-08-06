--@title: DeviceController
--[[@description: Reports the local player's input device (pc / mobile / console) to DeviceService,
	so server-built displays (queue / training PlayerCards) can show a device glyph for everyone.
	Re-reported on every swap: the glyph outlived the device it was detected from, so a player who
	plugged in a controller kept a keyboard icon over their card for the rest of the session. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local Controllers = script:FindFirstAncestor("Controllers")
local InputMode = require(Controllers:WaitForChild("Shared"):WaitForChild("InputMode"))

local DeviceController = {}

-- The server's vocabulary (DeviceService.VALID) is about the MACHINE, not the input in hand: a pad
-- plugged into a PC is still a pc, so only the ten-foot interface reads as console.
local function glyph(): string
	if InputMode.isConsole() then
		return "console"
	end
	return if InputMode.isTouch() then "mobile" else "pc"
end

local reported: string? = nil

function DeviceController:Init() end

function DeviceController:Start()
	InputMode.bind(function()
		local device = glyph()
		if device == reported then
			return
		end
		reported = device
		Network:FireServer("ReportDevice", device)
	end)
end

return DeviceController
