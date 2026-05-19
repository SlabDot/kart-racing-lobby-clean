-- When any "PopupUI"-tagged menu is visible: blur the screen (unless menu is
-- also "NoBlur"-tagged) and hide the custom hotbar.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")

local MenuEffects = {}

local MENU_TAG = "PopupUI"
local NO_BLUR_TAG = "NoBlur"
local MAX_BLUR_SIZE = 20
local FADE_SPEED = 0.3

local blur

local function isMenuOpen(menu, player)
	if not menu:IsDescendantOf(player) then return false end
	if menu:IsA("ScreenGui") then return menu.Enabled end
	if menu:IsA("GuiObject") then
		local sg = menu:FindFirstAncestorWhichIsA("ScreenGui")
		if sg then return menu.Visible and sg.Enabled end
		return menu.Visible
	end
	return false
end

local function update()
	local player = Players.LocalPlayer
	local anyMenuOpen = false
	local shouldBlur = false
	for _, menu in ipairs(CollectionService:GetTagged(MENU_TAG)) do
		if isMenuOpen(menu, player) then
			anyMenuOpen = true
			if not CollectionService:HasTag(menu, NO_BLUR_TAG) then shouldBlur = true end
		end
	end

	local hotbar = player.PlayerGui and player.PlayerGui:FindFirstChild("CustomHotbarGui")
	if hotbar then hotbar.Enabled = not anyMenuOpen end

	if blur then
		local target = shouldBlur and MAX_BLUR_SIZE or 0
		TweenService:Create(blur, TweenInfo.new(FADE_SPEED, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Size = target }):Play()
	end
end

local function hookMenu(menu)
	if menu:IsA("GuiObject") then
		menu:GetPropertyChangedSignal("Visible"):Connect(update)
	end
	local sg = menu:IsA("ScreenGui") and menu or menu:FindFirstAncestorWhichIsA("ScreenGui")
	if sg then sg:GetPropertyChangedSignal("Enabled"):Connect(update) end
end

function MenuEffects.Init()
	blur = Lighting:FindFirstChild("MenuBlur")
	if not blur then
		-- Don't block boot if the artist hasn't placed a MenuBlur instance yet.
		-- Try to find it for up to 5s, then warn and continue without blur.
		task.spawn(function()
			blur = Lighting:WaitForChild("MenuBlur", 5)
			if not blur then
				warn("[MenuEffects] Lighting.MenuBlur not found; menu open/close won't blur the screen")
			end
		end)
	end
end

function MenuEffects.Start()
	for _, menu in ipairs(CollectionService:GetTagged(MENU_TAG)) do hookMenu(menu) end
	CollectionService:GetInstanceAddedSignal(MENU_TAG):Connect(hookMenu)
	task.delay(0.5, update)
end

return MenuEffects
