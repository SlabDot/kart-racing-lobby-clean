--@title: EffectsController
--[[@description:
	The Effects strip (SharedUI.Effects): one chip per boost or event the player is under, sent by
	EffectService. SharedUI, not LobbyUI -- an admin event runs during a race too, and lobby chrome is
	blanked there.

	The authored FriendBoost chip is the TEMPLATE every other chip is cloned from, so a new effect
	needs a row in Config/EffectConfig and nothing here.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local EffectConfig = require(ReplicatedStorage.Config.EffectConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local Loop = require(SharedUI:WaitForChild("Loop"))

local EffectsController = {}

local strip: GuiObject? = nil
local template: GuiObject? = nil
local chips: { [string]: GuiObject } = {} -- effect id -> its live chip
local live: { [string]: any } = {} -- effect id -> the row the server last sent

local EXIT_FADE = 0.15

-- "1.2x" where the effect carries one, a countdown where it does not. A multiplier is the whole
-- message when there is one -- how long it lasts is the small print, and the chip has one line.
local function chipText(row: any): string
	local amount = tonumber(row.amount)
	if amount then
		return string.format("%.10gx", amount)
	end
	local left = math.max((tonumber(row.endsAt) or 0) - os.time(), 0)
	if left >= 3600 then
		return string.format("%dh", math.floor(left / 3600))
	elseif left >= 60 then
		return string.format("%dm", math.floor(left / 60))
	end
	return string.format("%ds", left)
end

local function setText(chip: GuiObject, text: string)
	for _, d in chip:GetDescendants() do
		if d:IsA("TextLabel") then
			d.Text = text
		end
	end
end

local function dropChip(id: string)
	local chip = chips[id]
	chips[id] = nil
	live[id] = nil
	if not chip then
		return
	end
	UIAnim.fadeTree(chip, 1, EXIT_FADE)
	task.delay(EXIT_FADE, function()
		if chip.Parent then
			chip:Destroy()
		end
	end)
end

local function chipFor(id: string): GuiObject?
	local held = chips[id]
	if held and held.Parent then
		return held
	end
	local proto, host = template, strip
	if not (proto and host) then
		return nil
	end
	local made = (proto :: GuiObject):Clone()
	made.Name = id
	made.Visible = true
	made.Parent = host
	chips[id] = made
	-- The grid owns where it lands, so the arrival is a pop rather than a slide: a chip travelling to
	-- a cell the layout is still deciding lands twice.
	UIAnim.popIn(made)
	return made
end

local function paint(id: string, row: any)
	local kind = EffectConfig.get(id)
	local chip = if kind then chipFor(id) else nil
	if not (kind and chip) then
		return
	end
	local icon = chip:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") then
		icon.Image = kind.icon
	end
	setText(chip, chipText(row))
end

local function apply(rows: any)
	if type(rows) ~= "table" then
		return
	end
	local seen: { [string]: boolean } = {}
	for _, row in rows do
		local id = if type(row) == "table" then row.id else nil
		if type(id) == "string" and EffectConfig.get(id) then
			seen[id] = true
			live[id] = row
			paint(id, row)
		end
	end
	for id in chips do
		if not seen[id] then
			dropChip(id)
		end
	end
end

-- The clock is ours: the server sends an END, never a tick. Parked whenever nothing is counting, so
-- a lobby with no effects up costs one wakeup a second (docs/performance.md).
local function counting(): boolean
	for _, row in live do
		if row.amount == nil then
			return true
		end
	end
	return false
end

local function tick()
	local now = os.time()
	for id, row in live do
		local ends = tonumber(row.endsAt)
		if ends and ends <= now then
			dropChip(id)
		elseif row.amount == nil then
			local chip = chips[id]
			if chip then
				setText(chip, chipText(row))
			end
		end
	end
end

function EffectsController:Init()
	local found = UI.wait("Effects", 10)
	strip = if found and found:IsA("GuiObject") then found :: GuiObject else nil
	if not strip then
		warn("[Effects] SharedUI.Effects missing; the boost strip is disabled")
		return
	end
	local proto = (strip :: GuiObject):FindFirstChild(EffectConfig.Template)
	if not (proto and proto:IsA("GuiObject")) then
		warn(`[Effects] SharedUI.Effects has no {EffectConfig.Template} chip to clone; the strip is disabled`)
		strip = nil
		return
	end
	-- The authored chip is the template and never a live one: kept parented (it is the design's own
	-- sizing for the grid) but taken out of the layout until something is actually running.
	proto.Visible = false
	template = proto :: GuiObject
end

function EffectsController:Start()
	if not strip then
		return
	end
	Network.onClient(EffectConfig.Remote, apply)
	Loop.every(1, tick, { active = counting })
end

return EffectsController
