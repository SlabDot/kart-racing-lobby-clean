--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: Notice
--[[@description:
	ONE reusable on-screen notice system — every transient text overlay routes through it
	instead of each owning a ScreenGui. Drives the authored StarterGui.Notice (Root holding
	Banner / Flash / Warning). Three modes:

	  Notice.banner(heading, body, dur?)   -- top slide-in card (admin announcements)
	  Notice.flash(text, {color, dur})     -- centre fade toast (race results, alerts)
	  Notice.setWarning(on, text?, color?) -- persistent flashing centre warning (wrong way)

	Lazy-binds the GUI on first use; a missing GUI just no-ops. Each timed mode is
	token-coalesced (a newer call cancels the previous one's pending hide).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local HudScale = require(script.Parent:WaitForChild("HudScale"))

local Notice = {}

local banner: Frame? = nil
local heading: TextLabel? = nil
local body: TextLabel? = nil
local flash: TextLabel? = nil
local warning: TextLabel? = nil
local bound = false

local BANNER_SHOWN = UDim2.new(0.5, 0, 0, 24)
local BANNER_HIDDEN = UDim2.new(0.5, 0, 0, -90)

-- Resolve the authored GUI once. Returns true if usable.
local function resolve(): boolean
	if bound then
		return banner ~= nil or flash ~= nil or warning ~= nil
	end
	bound = true
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	local root = gui and gui:FindFirstChild("Root")
	if not root then
		return false
	end
	banner = root:FindFirstChild("Banner") :: Frame?
	heading = banner and banner:FindFirstChild("Heading") :: TextLabel?
	body = banner and banner:FindFirstChild("Body") :: TextLabel?
	flash = root:FindFirstChild("Flash") :: TextLabel?
	warning = root:FindFirstChild("Warning") :: TextLabel?
	HudScale.attach(root :: GuiObject, { min = 0.7, max = 1.0 })
	return true
end

-- ── top banner (heading + body, slide in/out) ────────────────────────────────
local bannerToken = 0
function Notice.banner(headingText: string, bodyText: string, duration: number?)
	if not resolve() or not banner then
		return
	end
	bannerToken += 1
	local myToken = bannerToken
	if heading then heading.Text = headingText end
	if body then body.Text = bodyText end
	banner.Position = BANNER_HIDDEN
	banner.Visible = true
	TweenService:Create(banner, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Position = BANNER_SHOWN }):Play()
	task.delay(duration or 4.5, function()
		if myToken ~= bannerToken or not banner then return end
		local out = TweenService:Create(banner, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { Position = BANNER_HIDDEN })
		out:Play()
		out.Completed:Once(function()
			if myToken == bannerToken and banner then banner.Visible = false end
		end)
	end)
end

-- ── centre flash toast (fade in/out) ─────────────────────────────────────────
local flashToken = 0
function Notice.flash(text: string, opts: { color: Color3?, duration: number? }?)
	if not resolve() or not flash then
		return
	end
	local o = opts or {}
	flashToken += 1
	local myToken = flashToken
	flash.Text = text
	flash.TextColor3 = o.color or Color3.fromRGB(255, 220, 80)
	flash.TextTransparency = 0
	flash.Visible = true
	task.delay(o.duration or 2, function()
		if myToken ~= flashToken or not flash then return end
		local t = TweenService:Create(flash, TweenInfo.new(0.4), { TextTransparency = 1 })
		t:Play()
		t.Completed:Once(function()
			if myToken == flashToken and flash then flash.Visible = false end
		end)
	end)
end

-- ── persistent flashing warning (toggle) ─────────────────────────────────────
local warnConn: RBXScriptConnection? = nil
function Notice.setWarning(on: boolean, text: string?, color: Color3?)
	if not resolve() or not warning then
		return
	end
	if on then
		warning.Text = text or "⚠ WRONG WAY"
		warning.TextColor3 = color or Color3.fromRGB(255, 70, 70)
		warning.Visible = true
		if not warnConn then
			local w = warning
			warnConn = RunService.RenderStepped:Connect(function()
				-- 0..0.7 transparency pulse (~2.5 Hz)
				w.TextTransparency = (math.sin(os.clock() * 16) + 1) * 0.35
			end)
		end
	else
		warning.Visible = false
		if warnConn then
			warnConn:Disconnect()
			warnConn = nil
		end
	end
end

return Notice
