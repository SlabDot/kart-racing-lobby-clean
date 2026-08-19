--@title: NetInfoController
--[[@description: The "Europe (42 ms)" readout — server region (ReplicatedStorage "ServerRegion",
	written by ServerRegionService) and the local player's live ping. A LOCKED TopbarPlus widget sitting
	immediately left of the settings gear: the topbar sizes itself against Roblox's own inset, so the
	readout stays proportionate on a phone instead of the fixed-offset corner label it used to be (18px
	of a 400px-tall viewport reads as roughly three times its desktop size). Client-only. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PlayerState = Import("PlayerState")

local NetInfoController = {}

local REGION_ATTR = "ServerRegion"
local REFRESH = 1
-- Right-aligned icons lay out in LayoutOrder left to right, so the HIGHEST order hugs the screen edge:
-- the gear keeps the corner (SettingsController sets its own order), the standings button sits beside
-- it (LeaderboardController, order 1), and this readout takes the inside end. It gives way because the
-- two BUTTONS belong together — a readout wedged between them reads as a gap, not as chrome.
local ORDER = 0
local TEXT_SIZE = 14 -- secondary chrome; the topbar default (16) is the weight a real button carries

local player = Players.LocalPlayer
local icon: any
local shown = ""

local function text(): string
	local ping = math.floor(player:GetNetworkPing() * 1000 + 0.5)
	local region = ReplicatedStorage:GetAttribute(REGION_ATTR)
	local ms = `{ping} ms`
	return if type(region) == "string" and region ~= "" then `{region} ({ms})` else ms
end

-- setLabel rather than writing IconLabel.Text: the widget's width is recomputed from a theme change,
-- so a raw write would leave the pill sized for whatever the first reading happened to be.
local function paint()
	local now = text()
	if now == shown then
		return
	end
	shown = now
	icon:setLabel(now)
end

function NetInfoController:Init()
	icon = Icon.new()
	icon:align("Right")
	icon:setOrder(ORDER)
	icon:setTextSize(TEXT_SIZE)
	-- Bare white text, no pill. IconButton is the widget's dark fill and IconOverlay its hover tint;
	-- both are stated with no state argument so Selected/Viewing can't paint them back in.
	icon:modifyTheme({
		{ "IconButton", "BackgroundTransparency", 1 },
		{ "IconOverlay", "BackgroundTransparency", 1 },
		{ "IconLabel", "TextColor3", Color3.new(1, 1, 1) },
		{ "IconLabel", "TextTransparency", 0 },
	})
	icon:lock() -- a readout, not a button: no hover, no press, no selection
	paint()
	-- Down for the match: the standings board starts at the top of that corner now, and region/ping is
	-- chrome you read while deciding to play, not while driving.
	PlayerState.observe(function()
		icon:setEnabled(not PlayerState.isMatch())
	end)
end

function NetInfoController:Start()
	task.spawn(function()
		while true do
			paint()
			task.wait(REFRESH)
		end
	end)
end

return NetInfoController
