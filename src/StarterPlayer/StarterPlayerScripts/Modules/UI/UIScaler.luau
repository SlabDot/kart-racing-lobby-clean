-- Uniform UI scaling: every "AutoScaledUI"-tagged frame gets a UIScale that
-- keeps it at a constant percent of the viewport (built against 1920x1080).

local CollectionService = game:GetService("CollectionService")
local UserInputService = game:GetService("UserInputService")

local UIScaler = {}

local TAG = "AutoScaledUI"
local STUDIO_W = 1920
local STUDIO_H = 1080
local MOBILE_BOOST = 1.3
local MOBILE_HEIGHT_THRESHOLD = 800
local MIN_SCALE = 0.1
local MAX_SCALE = 4

local camera = workspace.CurrentCamera
local activeScales = {}

local function targetScale(frame)
	local cw = camera.ViewportSize.X
	local ch = camera.ViewportSize.Y
	local uiW = frame:GetAttribute("BaseWidth") or frame.AbsoluteSize.X
	local uiH = frame:GetAttribute("BaseHeight") or frame.AbsoluteSize.Y
	local sX = (cw * (uiW / STUDIO_W)) / uiW
	local sY = (ch * (uiH / STUDIO_H)) / uiH
	local s = math.min(sX, sY)
	if UserInputService.TouchEnabled and ch < MOBILE_HEIGHT_THRESHOLD then s *= MOBILE_BOOST end
	local tweak = frame:GetAttribute("ScaleMultiplier") or 1
	return math.clamp(s * tweak, MIN_SCALE, MAX_SCALE)
end

local function setupFrame(frame)
	if not frame:IsA("GuiObject") then return end
	local uiScale = frame:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
	uiScale.Parent = frame
	uiScale.Scale = targetScale(frame)
	table.insert(activeScales, { scaleObj = uiScale, targetFrame = frame })
end

function UIScaler.Init() end

function UIScaler.Start()
	camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		for _, data in ipairs(activeScales) do
			if data.scaleObj and data.targetFrame and data.scaleObj.Parent then
				data.scaleObj.Scale = targetScale(data.targetFrame)
			end
		end
	end)
	CollectionService:GetInstanceAddedSignal(TAG):Connect(setupFrame)
	for _, frame in ipairs(CollectionService:GetTagged(TAG)) do setupFrame(frame) end
end

return UIScaler
