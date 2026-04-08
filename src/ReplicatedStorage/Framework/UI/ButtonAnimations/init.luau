local ButtonAnimations = {}


--------------------------------------------------------------------------------------------------------------
-- Load all Button Animation Implementations

local Implementations = {}

for _, module in ipairs(script:GetDescendants()) do
	if not module:IsA("ModuleScript") then continue end
	Implementations[module.Name] = require(module)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Facade functions (DOCUMENTED)

--[[
	ApplyEffect_Shine(button: GuiButton, config: table?)

	Applies a looping shine animation across the button using a cloned shine frame.

	Config Options:
	- TweenInfo (TweenInfo) : TweenInfo used for the shine animation
	                           (default: TweenInfo.new(
	                               1,
	                               Enum.EasingStyle.Circular,
	                               Enum.EasingDirection.In,
	                               -1, -- loop forever
	                               false
	                           ))

	Notes:
	- Clones a ShineFrame template parented under this module
	- The shine animation loops indefinitely
	- Prevents double-binding using the module name
	- Intended for decorative / ambient UI effects
]]
function ButtonAnimations.ApplyEffect_Shine(button : GuiButton, config : {})
	return Implementations.ApplyEffect_Shine(button, config)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Facade functions (DOCUMENTED)

--[[
	OnClick_Bounce(button: GuiButton, config: table?)

	Applies a bounce animation to a button when clicked.

	Config Options:
	- BounceUp   (number)     : Y scale offset when bouncing upward (default: -0.02)
	- BounceDown (number)     : Y scale offset when bouncing downward (default: 0.02)
	- TweenInfo  (TweenInfo)  : TweenInfo used for all tweens (default: TweenInfo.new(0.15, Quad, InOut))
]]
function ButtonAnimations.OnClick_Bounce(button : GuiButton, config : {})
	return Implementations.OnClick_Bounce(button, config)
end

--[[
	OnClick_Shrink(button: GuiButton, config: table?)

	Applies a brief shrink animation when the button is clicked.

	Config Options:
	- ClickScale (number)    : Scale applied on click (default: 0.9)
	- TweenInfo  (TweenInfo): TweenInfo used for the animation (default: TweenInfo.new(0.2, Quad, InOut))
]]
function ButtonAnimations.OnClick_Shrink(button : GuiButton, config : {})
	return Implementations.OnClick_Shrink(button, config)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Facade functions (DOCUMENTED)

--[[
	OnHover_Expand(button: GuiButton, config: table?)

	Applies an expand animation to a button when hovered.

	Config Options:
	- HoverScale (number)     : Scale applied on hover (default: 1.1)
	- TweenInfo  (TweenInfo)  : TweenInfo used for all tweens (default: TweenInfo.new(0.15, Quad, InOut))
]]
function ButtonAnimations.OnHover_Expand(button : GuiButton, config : {})
	return Implementations.OnHover_Expand(button, config)
end

--[[
	OnHover_ChangeColor(button: GuiButton, config: table?)

	Applies a background color tween when the button is hovered.

	Config Options:
	- HoverColor (Color3) : Background color applied on hover (default: Color3.fromRGB(0, 170, 255))
	- TweenInfo  (TweenInfo) : TweenInfo used for the color tween (default: TweenInfo.new(0.15, Quad, InOut))
]]
function ButtonAnimations.OnHover_ChangeColor(button : GuiButton, config : {})
	return Implementations.OnHover_ChangeColor(button, config)
end

--[[
	OnHover_Rotate(button: GuiButton, config: table?)

	Applies a rotation tween to a button when hovered.

	Config Options:
	- HoverRotation (number)     : Rotation applied on hover (default: 10)
	- TweenInfo  (TweenInfo)  : TweenInfo used for all tweens (default: TweenInfo.new(0.2, Quad, InOut))
]]
function ButtonAnimations.OnHover_Rotate(button : GuiButton, config : {})
	return Implementations.OnHover_Rotate(button, config)
end

--[[
	OnHover_StrokeThickness(button: GuiButton, config: table?)

	Applies a UIStroke thickness tween when the button is hovered.

	Config Options:
	- HoverThickness (Color3) : Stroke thickness applied on hover  (default: origThickness + 0.02)
	- TweenInfo  (TweenInfo)  : TweenInfo used for the color tween (default: TweenInfo.new(0.2, Quad, InOut))
]]
function ButtonAnimations.OnHover_StrokeThickness(button : GuiButton, config : {})
	return Implementations.OnHover_StrokeThickness(button, config)
end

--[[
	OnHover_StrokeVisible(button: GuiButton, config: table?)

	Initially, hide the UI Stroke. Show the UI Stroke when the button is hovered.

	Config Options:
	- TweenInfo  (TweenInfo)  : TweenInfo used for the color tween (default: TweenInfo.new(0.2, Quad, InOut))
]]
function ButtonAnimations.OnHover_StrokeVisible(button : GuiButton, config : {})
	return Implementations.OnHover_StrokeVisible(button, config)
end

--[[
	OnHover_WiggleIcon(button: GuiButton, config: table?)

	Applies a brief wiggle animation to an icon when the button is hovered.

	Config Options:
	- WiggleRotation (number) : Rotation offset applied during the wiggle (default: 10)
	- TweenInfo      (TweenInfo) : TweenInfo used for the wiggle animation (default: TweenInfo.new(0.15, Quad, InOut))
]]
function ButtonAnimations.OnHover_WiggleIcon(button : GuiButton, config : {})
	return Implementations.OnHover_WiggleIcon(button, config)
end
--------------------------------------------------------------------------------------------------------------


return ButtonAnimations