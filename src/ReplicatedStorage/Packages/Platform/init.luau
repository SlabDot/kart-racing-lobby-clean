--!nonstrict
-- Platform: detect input device and form factor. Client-only.
-- Reactive: changes (e.g. user plugs in gamepad) re-fire Signal.

local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local Signal = require(script.Parent.Signal)

local Platform = {}

Platform.Changed = Signal.replay()

local function detect()
	local isConsole = GuiService:IsTenFootInterface()
	local touch = UserInputService.TouchEnabled
	local mouse = UserInputService.MouseEnabled
	local gamepad = UserInputService.GamepadEnabled
	local kind
	if isConsole then kind = "Console"
	elseif touch and not mouse then kind = "Mobile"
	elseif gamepad and not mouse then kind = "Gamepad"
	else kind = "Desktop"
	end
	return {
		kind = kind,
		touch = touch,
		mouse = mouse,
		gamepad = gamepad,
		console = isConsole,
		viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1920, 1080),
	}
end

Platform.current = detect()
Platform.Changed:Fire(Platform.current)

local function refresh()
	Platform.current = detect()
	Platform.Changed:Fire(Platform.current)
end

UserInputService.LastInputTypeChanged:Connect(refresh)
if workspace.CurrentCamera then
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(refresh)
end

function Platform.isMobile() return Platform.current.kind == "Mobile" end
function Platform.isConsole() return Platform.current.kind == "Console" end
function Platform.isDesktop() return Platform.current.kind == "Desktop" end
function Platform.isGamepad() return Platform.current.kind == "Gamepad" end

return Platform
