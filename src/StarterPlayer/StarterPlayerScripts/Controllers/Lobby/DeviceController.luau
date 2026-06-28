--@title: DeviceController
--[[@description: Reports the local player's input device (pc / mobile / console) to DeviceService
	once on start, so server-built displays (queue / training PlayerCards) can show a device glyph
	for everyone. Mirrors VsHudController's deviceGlyph detection. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local Network = require(ReplicatedStorage.Scripts.Network)

local DeviceController = {}

local function detect(): string
	if GuiService:IsTenFootInterface() then
		return "console"
	end
	if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
		return "mobile"
	end
	return "pc"
end

function DeviceController:Init() end

function DeviceController:Start()
	Network:FireServer("ReportDevice", detect())
end

return DeviceController
