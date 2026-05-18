--[[
	BoonAwakening — one-shot dramatic overlay fired when the player's
	aligned god awakens at the start of Stage 5.

	Server fires `Remotes.BoonAwakened` with the god's identity + boon
	description. We tint a wide banner in the god's color, flash a glyph
	+ name, then fade out after a hold. Pure visual — gameplay state
	mutation already happened server-side in `SpaceGodService.TryAwakenBoons`.

	Sequence (≈ 4.5s total):
	  • 0.0s  — dim overlay fades in, banner slides in from center, glyph
	            pops + colored point-light burst.
	  • 0.4s  — boon description fades up.
	  • 3.0s  — everything fades out over 0.8s.
	  • destroy banner contents; overlay stays mounted (re-usable, though
	    in practice this fires at most once per match).
--]]

local TweenService = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local BoonAwakening = Component.extend("BoonAwakening")
Component.bindNew(BoonAwakening)
BoonAwakening.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

BoonAwakening.Transitions = { enter = "FadeScale", exit = "Fade", stagger = 0.05 }

local function colorFromTuple(t)
	if typeof(t) == "table" and #t >= 3 then
		return Color3.new(t[1], t[2], t[3])
	end
	return Color3.fromRGB(255, 220, 100)
end

function BoonAwakening:Render()
	local refs = self.refs

	local dim = e("Frame", {
		Name = "Dim",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(0, 0, 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Ref = function(i) refs.dim = i end,
	})

	local banner = e("Frame", {
		Name = "Banner",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(0, 720, 0, 200),
		BackgroundColor3 = Color3.fromRGB(20, 24, 34),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Corner = UDim.new(0, 8),
		Stroke = {
			Color = Color3.fromRGB(255, 220, 100),
			Thickness = 3,
			Transparency = 1,
		},
		Ref = function(inst)
			refs.banner = inst
			refs.bannerStroke = inst:FindFirstChildOfClass("UIStroke")
		end,
		Children = {
			-- "★ GOD AWAKENED" eyebrow.
			e("TextLabel", {
				Name = "Eyebrow",
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 18),
				Size = UDim2.new(1, 0, 0, 18),
				BackgroundTransparency = 1,
				Font = Theme.Font,
				TextSize = 14,
				TextColor3 = Color3.fromRGB(255, 220, 100),
				TextStrokeTransparency = 0.6,
				TextTransparency = 1,
				Text = "★  GOD AWAKENED  ★",
				Ref = function(i) refs.eyebrow = i end,
			}),
			-- Glyph (huge).
			e("TextLabel", {
				Name = "Glyph",
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.new(0, 36, 0.5, 8),
				Size = UDim2.fromOffset(96, 96),
				BackgroundTransparency = 1,
				Font = Theme.Font,
				TextSize = 88,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextTransparency = 1,
				TextStrokeTransparency = 0.4,
				Text = "✦",
				Ref = function(i) refs.glyph = i end,
			}),
			-- God name.
			e("TextLabel", {
				Name = "GodName",
				AnchorPoint = Vector2.new(0, 0),
				Position = UDim2.new(0, 148, 0, 52),
				Size = UDim2.new(1, -164, 0, 44),
				BackgroundTransparency = 1,
				Font = Theme.Font,
				TextSize = 38,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTransparency = 1,
				Text = "—",
				Ref = function(i) refs.godName = i end,
			}),
			-- Title.
			e("TextLabel", {
				Name = "Title",
				AnchorPoint = Vector2.new(0, 0),
				Position = UDim2.new(0, 148, 0, 98),
				Size = UDim2.new(1, -164, 0, 20),
				BackgroundTransparency = 1,
				Font = Theme.FontRegular,
				TextSize = 16,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Theme.Colors.TextMuted,
				TextTransparency = 1,
				Text = "",
				Ref = function(i) refs.title = i end,
			}),
			-- Boon description.
			e("TextLabel", {
				Name = "BoonDesc",
				AnchorPoint = Vector2.new(0, 0),
				Position = UDim2.new(0, 148, 0, 128),
				Size = UDim2.new(1, -164, 0, 50),
				BackgroundTransparency = 1,
				Font = Theme.FontRegular,
				TextSize = 15,
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextColor3 = Theme.Colors.Text,
				TextTransparency = 1,
				Text = "",
				Ref = function(i) refs.boonDesc = i end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "BoonAwakeningOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 80,    -- above leaderboard / favored gods, below loading
		Enabled = false,
		Ref = function(i) refs.root = i end,
		Children = { dim, banner },
	})
end

function BoonAwakening:Show(payload)
	local refs = self.refs
	if not refs.root then return end

	local color = colorFromTuple(payload.color)
	refs.glyph.Text       = payload.icon or "✦"
	refs.glyph.TextColor3 = color
	refs.godName.Text     = string.upper(payload.godName or "?")
	refs.godName.TextColor3 = color
	refs.title.Text       = payload.title or ""
	refs.boonDesc.Text    = payload.boonDesc or ""
	refs.eyebrow.TextColor3 = color
	if refs.bannerStroke then refs.bannerStroke.Color = color end

	-- Reset transparencies to the starting "invisible" state — Show may
	-- be re-entered if the player aligned twice (shouldn't happen, but
	-- defensive).
	refs.dim.BackgroundTransparency = 1
	refs.banner.BackgroundTransparency = 1
	if refs.bannerStroke then refs.bannerStroke.Transparency = 1 end
	refs.eyebrow.TextTransparency = 1
	refs.glyph.TextTransparency = 1
	refs.godName.TextTransparency = 1
	refs.title.TextTransparency = 1
	refs.boonDesc.TextTransparency = 1
	refs.banner.Size = UDim2.new(0, 600, 0, 200)

	refs.root.Enabled = true

	-- Fade in.
	TweenService:Create(refs.dim, TweenInfo.new(0.4, Enum.EasingStyle.Quad),
		{ BackgroundTransparency = 0.55 }):Play()
	TweenService:Create(refs.banner, TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ BackgroundTransparency = 0.05, Size = UDim2.new(0, 720, 0, 200) }):Play()
	if refs.bannerStroke then
		TweenService:Create(refs.bannerStroke, TweenInfo.new(0.4, Enum.EasingStyle.Quad),
			{ Transparency = 0 }):Play()
	end
	TweenService:Create(refs.glyph, TweenInfo.new(0.5, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ TextTransparency = 0 }):Play()
	TweenService:Create(refs.godName, TweenInfo.new(0.45, Enum.EasingStyle.Quad),
		{ TextTransparency = 0 }):Play()
	TweenService:Create(refs.eyebrow, TweenInfo.new(0.5, Enum.EasingStyle.Quad),
		{ TextTransparency = 0 }):Play()
	TweenService:Create(refs.title, TweenInfo.new(0.5, Enum.EasingStyle.Quad),
		{ TextTransparency = 0 }):Play()
	task.delay(0.4, function()
		TweenService:Create(refs.boonDesc, TweenInfo.new(0.5, Enum.EasingStyle.Quad),
			{ TextTransparency = 0 }):Play()
	end)

	-- Hold then fade out.
	task.delay(3.0, function()
		if not refs.root or not refs.root.Enabled then return end
		local fadeT = TweenInfo.new(0.8, Enum.EasingStyle.Quad)
		TweenService:Create(refs.dim,      fadeT, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(refs.banner,   fadeT, { BackgroundTransparency = 1 }):Play()
		if refs.bannerStroke then
			TweenService:Create(refs.bannerStroke, fadeT, { Transparency = 1 }):Play()
		end
		for _, k in ipairs({ "eyebrow", "glyph", "godName", "title", "boonDesc" }) do
			local inst = refs[k]
			if inst then TweenService:Create(inst, fadeT, { TextTransparency = 1 }):Play() end
		end
		task.delay(0.85, function()
			if refs.root then refs.root.Enabled = false end
		end)
	end)
end

return BoonAwakening
