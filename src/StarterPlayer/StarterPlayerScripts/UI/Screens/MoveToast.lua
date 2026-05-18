--[[
	MoveToast — brief on-screen notification when the server rejects a
	MoveUnit (e.g. team-size cap, can't move during combat). Surfaces the
	"why" so players don't think the system is broken when their unit snaps
	back to its origin.

	Server fires `MoveRejected` with { reason, extra }; we map the reason to
	a one-line message and flash it just below the round HUD for ~2s.

	Auto-stacks: a second reject during the toast resets the timer and
	swaps the text. Same-slot drops are server-filtered (silent).
]]

local TweenService = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local MoveToast = Component.extend("MoveToast")
Component.bindNew(MoveToast)

MoveToast.Transitions = { enter = "SlideDown", exit = "Fade" }

local function messageFor(reason, extra)
	if reason == "team_cap" then
		local cur = extra and extra.count or "?"
		local lvl = extra and extra.level or "?"
		return string.format("BOARD FULL  (%s / %s)  — buy XP to level up", tostring(cur), tostring(lvl))
	elseif reason == "phase_locked" then
		return "CAN'T DO THAT IN COMBAT — board↔board swaps only"
	elseif reason == "bad_target" then
		return "INVALID TILE"
	elseif reason == "no_unit" then
		return "UNIT NO LONGER THERE"
	elseif reason == "no_dest" then
		return "SWAP TARGET MISSING"
	elseif reason == "no_state" then
		return "ELIMINATED"
	elseif reason == "bench_full" then
		if extra and extra.fallbackGold then
			return string.format("BENCH FULL — +%d gold instead", extra.fallbackGold)
		end
		return "BENCH FULL — sell a unit to make room"
	elseif reason == "insufficient_gold" then
		local have = extra and extra.have or 0
		local need = extra and extra.need or 0
		return string.format("NOT ENOUGH GOLD  (%s / %s)", tostring(have), tostring(need))
	end
	return string.upper(tostring(reason or "MOVE REJECTED"))
end

function MoveToast:Render()
	local refs = self.refs

	local panel = Primitives.Panel({
		Name = "Toast",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 196),
		Size = UDim2.fromOffset(440, 36),
		BackgroundColor3 = Color3.fromRGB(60, 28, 28),
		BackgroundTransparency = 0.05,
		Visible = false,
		Stroke = {
			Color = Color3.fromRGB(255, 110, 110),
			Thickness = 2,
			Transparency = 0.2,
		},
		Padding = {
			PaddingLeft  = UDim.new(0, 12),
			PaddingRight = UDim.new(0, 12),
		},
		Ref = function(i) refs.panel = i end,
		Children = {
			Primitives.Label({
				Text = "",
				Font = Theme.Font,
				TextSize = 15,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Color3.fromRGB(255, 220, 220),
				Size = UDim2.fromScale(1, 1),
				Ref = function(i) refs.label = i end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "MoveToastOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 80,
		Enabled = false,
		Ref = function(i) refs.root = i end,
		Children = { panel },
	})
end

function MoveToast:Show(payload)
	local refs = self.refs
	if not refs.panel then return end
	local text = messageFor(payload and payload.reason, payload and payload.extra)
	refs.label.Text = text

	local token = {}
	self._token = token

	refs.root.Enabled = true
	refs.panel.BackgroundTransparency = 1
	refs.label.TextTransparency = 1
	local tweenIn = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(refs.panel, tweenIn, { BackgroundTransparency = 0.05 }):Play()
	TweenService:Create(refs.label, tweenIn, { TextTransparency = 0 }):Play()

	task.delay(2.0, function()
		if self._token ~= token then return end
		local tweenOut = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		TweenService:Create(refs.panel, tweenOut, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(refs.label, tweenOut, { TextTransparency = 1 }):Play()
		task.wait(0.27)
		if self._token == token then refs.root.Enabled = false end
	end)
end

return MoveToast
