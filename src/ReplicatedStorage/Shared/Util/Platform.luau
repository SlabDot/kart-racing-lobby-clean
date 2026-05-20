-- Shared platform-detection helpers. Centralized so DrillInput / DrillHudHide
-- / any future client module agree on what "mobile" means.

local UserInputService = game:GetService("UserInputService")

local Platform = {}

-- A device is considered "mobile" when the only input method available is
-- touch — i.e., no physical keyboard, mouse, or gamepad. This excludes
-- Windows tablets / 2-in-1 laptops that happen to expose touch alongside a
-- keyboard, where the player almost certainly wants the keyboard UX.
function Platform.IsMobile(): boolean
	return UserInputService.TouchEnabled
		and not UserInputService.MouseEnabled
		and not UserInputService.KeyboardEnabled
		and not UserInputService.GamepadEnabled
end

-- "Has a gamepad" — for console UX hints. Note Roblox's GamepadEnabled stays
-- true even if the controller disconnects; for "last input was a gamepad"
-- use UserInputService:GetLastInputType() instead.
function Platform.HasGamepad(): boolean
	return UserInputService.GamepadEnabled
end

-- "Touch is available alongside other input methods" — useful for cosmetic
-- tweaks (slightly bigger buttons) without restricting features to mobile.
function Platform.HasTouch(): boolean
	return UserInputService.TouchEnabled
end

return Platform
