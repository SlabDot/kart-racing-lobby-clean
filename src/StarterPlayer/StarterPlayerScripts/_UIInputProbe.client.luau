--@title: _UIInputProbe  (temporary input-blocker probe — delete when done)
--[[@description:
	For the rare "camera stuck / click indicator everywhere / most buttons dead" bug. F10 toggles.
	While on, every LMB click prints (F9 console) the GuiObject stack under the cursor — whatever
	invisible full-screen element is eating input will be at the top — plus MouseBehavior, the
	ScreenManager modal, and all enabled ScreenGuis by DisplayOrder.
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)

local player = Players.LocalPlayer
local on = false

local function describe(o: GuiObject): string
	local sg = o:FindFirstAncestorOfClass("ScreenGui")
	local bgT = if o:IsA("Frame") or o:IsA("TextButton") or o:IsA("ImageButton") or o:IsA("TextLabel") or o:IsA("ImageLabel")
		then string.format("%.2f", o.BackgroundTransparency)
		else "-"
	return string.format(
		"%-11s Active=%-5s bgT=%-4s z=%-3d gui=%s(do=%d)  %s",
		o.ClassName,
		tostring(o.Active),
		bgT,
		o.ZIndex,
		if sg then sg.Name else "?",
		if sg then sg.DisplayOrder else 0,
		o:GetFullName()
	)
end

local function dumpAtCursor()
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local inset = GuiService:GetGuiInset()
	local m = UserInputService:GetMouseLocation()
	local objs = pg:GetGuiObjectsAtPosition(m.X - inset.X, m.Y - inset.Y)
	Log.printf("[UIProbe] MouseBehavior=%s  cursor=(%d,%d)  %d object(s), top first:",
		UserInputService.MouseBehavior.Name, m.X, m.Y, #objs)
	for i, o in objs do
		Log.printf("  %2d. %s", i, describe(o))
	end
end

local function dumpScreenGuis()
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local guis: { ScreenGui } = {}
	for _, g in pg:GetDescendants() do
		if g:IsA("ScreenGui") and g.Enabled then
			table.insert(guis, g)
		end
	end
	table.sort(guis, function(a, b)
		return a.DisplayOrder > b.DisplayOrder
	end)
	Log.printf("[UIProbe] %d enabled ScreenGui(s), top first:", #guis)
	for _, g in guis do
		Log.printf("  do=%-5d %s", g.DisplayOrder, g.Name)
	end
end

UserInputService.InputBegan:Connect(function(input, _gameProcessed)
	-- Deliberately ignores gameProcessed: the whole point is to probe when a GUI is eating input.
	if input.KeyCode == Enum.KeyCode.F10 then
		on = not on
		Log.printf("[UIProbe] %s — click anywhere to dump the GUI stack under the cursor", if on then "ON" else "OFF")
		if on then
			dumpScreenGuis()
		end
	elseif on and input.UserInputType == Enum.UserInputType.MouseButton1 then
		dumpAtCursor()
	end
end)
