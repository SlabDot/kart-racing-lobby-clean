--@title: NetInfoController
--[[@description: The "Germany (42 ms)" readout — server region (ReplicatedStorage "ServerRegion",
	written by ServerRegionService) and the local player's live ping. A LOCKED TopbarPlus widget sitting
	immediately left of the settings gear: the topbar sizes itself against Roblox's own inset, so the
	readout stays proportionate on a phone instead of the fixed-offset corner label it used to be (18px
	of a 400px-tall viewport reads as roughly three times its desktop size). Client-only. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PlayerState = Import("PlayerState")
local InputMode = Import("InputMode")

local NetInfoController = {}

local REGION_ATTR = "ServerRegion"
-- The engine starts a new ping/pong roughly every 5s and hands back the mean of the last 5, so a
-- faster loop just repaints a number that cannot have moved. The region arrives on its own signal.
local REFRESH = 5
-- Right-aligned icons lay out in LayoutOrder left to right, so the HIGHEST order hugs the screen edge:
-- the gear keeps the corner (SettingsController sets its own order), the standings button sits beside
-- it (LeaderboardController, order 1), and this readout takes the inside end. It gives way because the
-- two BUTTONS belong together — a readout wedged between them reads as a gap, not as chrome.
local ORDER = 0
-- Secondary chrome; the topbar default (16) is the weight a real button carries. Smaller again on
-- touch hardware — the topbar strip is fixed pixels, so desktop-weight text dominates a phone's
-- shorter viewport. isTouchDevice, not the live mode: chrome must not resize on a keypress.
local TEXT_SIZE = if InputMode.isTouchDevice() then 11 else 14

local player = Players.LocalPlayer
local icon: any
local shown = ""

-- Seconds, and already a round trip — Roblox defines network ping as the client-to-server-and-back
-- echo, so ×1000. The ×2000 doing the rounds chases the Shift+F3 figure, which is DATA ping: this
-- plus the replication pipeline, and not the number the performance stats bar shows a player.
local function text(): string
	local region = ReplicatedStorage:GetAttribute(REGION_ATTR)
	local place = if type(region) == "string" and region ~= "" then region else nil
	local ping = math.floor(player:GetNetworkPing() * 1000 + 0.5)
	if ping <= 0 then
		return place or "" -- 0 until the first pong lands; printing "0 ms" would be a lie
	end
	return if place then `{place} ({ping} ms)` else `{ping} ms`
end

-- setLabel rather than writing IconLabel.Text: the widget's width is recomputed from a theme change,
-- so a raw write would leave the pill sized for whatever the first reading happened to be.
local function paint()
	local now = text()
	if now == "" or now == shown then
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
	ReplicatedStorage:GetAttributeChangedSignal(REGION_ATTR):Connect(paint)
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
