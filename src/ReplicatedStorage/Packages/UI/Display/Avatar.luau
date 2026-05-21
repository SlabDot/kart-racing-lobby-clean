--!nonstrict
-- UI/Avatar: circular player headshot. Loads HeadShot via Players service,
-- shows initials placeholder while loading, optional online indicator dot.
--
-- local av = Avatar.new(parent, {
--   userId = 12345678,
--   size   = UDim2.fromOffset(48, 48),
--   showOnline = true, online = true,
--   border = "accent",          -- theme color key, or nil
-- })
-- av:setOnline(false); av:setUserId(other); av:Destroy()

local Players = game:GetService("Players")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)

local Avatar = {}
local Class  = {}
Class.__index = Class

function Avatar.new(parent, opts)
	opts = opts or {}
	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(48, 48),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = Theme.color("panelAlt"),
		UI.Corner(999),
	}
	if opts.border then
		UI.Stroke(2, Theme.color(opts.border)).Parent = root
	end
	local img = UI.Image{
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		UI.Corner(999),
	}
	img.Parent = root

	local online
	if opts.showOnline then
		online = UI.Frame{
			Size = UDim2.fromOffset(12, 12),
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.new(1, 0, 1, 0),
			BackgroundColor3 = opts.online and Theme.color("success") or Theme.color("muted"),
			UI.Corner(999),
			UI.Stroke(2, Theme.color("panel")),
		}
		online.Parent = root
	end

	root.Parent = parent

	local self = setmetatable({ _root = root, _img = img, _online = online }, Class)
	if opts.userId then self:setUserId(opts.userId) end
	return self
end

function Class:setUserId(userId)
	task.spawn(function()
		local ok, content = pcall(function()
			return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size100x100)
		end)
		if ok and content then self._img.Image = content end
	end)
end
function Class:setOnline(v)
	if self._online then self._online.BackgroundColor3 = v and Theme.color("success") or Theme.color("muted") end
end
function Class:instance() return self._root end
function Class:Destroy() self._root:Destroy() end

return Avatar
