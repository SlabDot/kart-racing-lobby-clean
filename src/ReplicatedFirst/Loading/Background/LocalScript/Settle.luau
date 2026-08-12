--!strict
--@title: Settle
--[[@description:
	Puts the loading screen's logo straight into the pose the intro animation ends on, as plain
	property writes. Two callers need that pose without playing the four seconds that reach it:
	the intro script's SkipIntro branch, and the teleport GUI, which Roblox renders with no scripts
	running at all.
]]

local Settle = {}

-- The screen's contract with anything that raises it again. Set on the ScreenGui, read by the intro
-- script. Named here because Settle is the one module both sides already require.
Settle.SKIP_ATTR = "SkipIntro"
Settle.STATUS_ATTR = "StatusText"

-- Where RunLoadingScreen leaves the wheel, the flame and the whole logo frame. Duplicated from the
-- intro rather than exported by it: the intro is a LocalScript and cannot be required.
local WHEEL_POS = UDim2.fromScale(0.322, 0.468)
local FLAME_POS = UDim2.fromScale(0.322, 0.44)
local LOGO_POS = UDim2.fromScale(0.5, 0.525)
local LOGO_SCALE = 1.25
-- Matches BACKDROP_ZOOM_MIN. The authored image is exactly full-screen, so anything at 1.0 shows the
-- void the moment the drift moves it — and on the teleport GUI nothing ever moves it back.
local BACKDROP_ZOOM = 1.22

function Settle.apply(ui: Instance)
	local logo = ui:FindFirstChild("Logo")
	local origins = ui:FindFirstChild("OriginalLogoPositions")
	if not (logo and origins) then
		return
	end

	local wheel = logo:FindFirstChild("Wheel") :: ImageLabel?
	if wheel then
		wheel.Position = WHEEL_POS
		wheel.Rotation = 0
		wheel.ImageTransparency = 0
		local scale = wheel:FindFirstChildOfClass("UIScale")
		if scale then
			scale.Scale = 1
		end
	end

	local flame = logo:FindFirstChild("Flame") :: ImageLabel?
	if flame then
		flame.Position = FLAME_POS
		flame.ImageTransparency = 0
	end

	-- The "Based" plate is the intro's opening beat and is tweened away before the letters arrive.
	local based = logo:FindFirstChild("Based") :: ImageLabel?
	if based then
		based.Visible = false
	end

	for _, origin in origins:GetChildren() do
		local letter = origin:IsA("ImageLabel") and logo:FindFirstChild(origin.Name) :: ImageLabel?
		if letter then
			letter.Position = origin.Position
			letter.Rotation = 0
			letter.ImageTransparency = 0
			letter.Visible = true
			local scale = letter:FindFirstChildOfClass("UIScale")
			if scale then
				scale.Scale = 1
			end
		end
	end

	-- Authored disabled and switched on once the letters have landed, so the word doesn't assemble
	-- out of gradient-less pieces.
	for _, child in logo:GetChildren() do
		local gradient = child:FindFirstChildOfClass("UIGradient")
		if gradient then
			gradient.Enabled = true
		end
	end

	local logoScale = logo:FindFirstChildOfClass("UIScale")
	if logoScale then
		logoScale.Scale = LOGO_SCALE
	end
	if logo:IsA("GuiObject") then
		logo.Position = LOGO_POS
		-- The intro parks the whole frame hidden until its cue, and the spare is cloned somewhere in
		-- that window. Whatever it caught, this is the settled pose and the settled pose is visible.
		logo.Visible = true
	end

	local backdrop = ui:FindFirstChild("Background")
	if backdrop and backdrop:IsA("ImageLabel") then
		backdrop.Size = UDim2.fromScale(BACKDROP_ZOOM, BACKDROP_ZOOM)
		backdrop.Position = UDim2.fromScale(0.5, 0.5)
		backdrop.Rotation = 0
	end
end

return Settle
