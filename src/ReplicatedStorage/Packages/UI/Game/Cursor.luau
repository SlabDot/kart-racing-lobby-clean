--!nonstrict
-- UI/Cursor: center-screen reticle / crosshair with cross-fading states.
-- One ImageLabel per state lives stacked; setState fades the active one in.
-- Hides the system mouse cursor whenever the active state is not "Default".
--
-- Cursor.mount(playerGui)
-- Cursor.setIcons({
--   Default  = "rbxassetid://...",   -- standard dot/arrow
--   Hover    = "rbxassetid://...",
--   Disabled = "rbxassetid://...",
--   Aim      = "rbxassetid://...",
-- })
-- Cursor.setState("Aim")
-- Cursor.setVisible(false)            -- e.g. during cinematic
-- Cursor.setSize(48)                  -- pixels (square)

local UserInputService = game:GetService("UserInputService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local Cursor = {}

local STATES = { "Default", "Hover", "Disabled", "Aim" }

local mount       -- { screen, holder, images = { [name] = ImageLabel } }
local icons = {}  -- state -> rbxassetid
local state = "Default"
local visible = true
local size = 32

local function applySystemCursor()
	if not mount then return end
	local shouldHide = visible and state ~= "Default"
	UserInputService.MouseIconEnabled = not shouldHide
end

function Cursor.mount(parent: Instance)
	if mount and mount.screen and mount.screen.Parent then return end
	local screen = UI.ScreenGui{
		Name = "_Cursor",
		IgnoreGuiInset = true,
		DisplayOrder = 8000,
	}
	screen.Parent = parent

	local holder = UI.Frame{
		Name = "Holder",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(size, size),
		ZIndex = 8000,
	}
	holder.Parent = screen

	local images = {}
	for _, name in ipairs(STATES) do
		local img = UI.Image{
			Name = name,
			Size = UDim2.fromScale(1, 1),
			ImageTransparency = name == "Default" and 0 or 1,
			Image = icons[name] or "",
			ZIndex = 8001,
		}
		img.Parent = holder
		images[name] = img
	end

	mount = { screen = screen, holder = holder, images = images }
	applySystemCursor()
end

function Cursor.setIcons(map)
	for k, v in pairs(map or {}) do
		icons[k] = v
		if mount and mount.images[k] then
			mount.images[k].Image = v
		end
	end
end

function Cursor.setState(name: string)
	if not table.find(STATES, name) then return end
	if state == name then return end
	state = name
	if not mount then return end
	for _, k in ipairs(STATES) do
		local img = mount.images[k]
		if img then
			local goal = (k == state) and 0 or 1
			Motion.tween(img, { ImageTransparency = goal }, { 0.12, "Quad", "Out" })
		end
	end
	applySystemCursor()
end

function Cursor.setVisible(b: boolean)
	visible = b and true or false
	if mount and mount.screen then mount.screen.Enabled = visible end
	applySystemCursor()
end

function Cursor.setSize(px: number)
	size = px
	if mount and mount.holder then
		mount.holder.Size = UDim2.fromOffset(size, size)
	end
end

function Cursor.state() return state end

function Cursor.unmount()
	if not mount then return end
	if mount.screen then mount.screen:Destroy() end
	mount = nil
	UserInputService.MouseIconEnabled = true
end

return Cursor
