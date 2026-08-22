--@title: NetInfoController
--[[@description: The "Germany (42 ms)" readout — server region (ReplicatedStorage "ServerRegion",
	written by ServerRegionService) and the local player's live ping. A TopbarText label sitting
	immediately left of the settings gear: it lives in the topbar's own inset-aware holder, so the
	readout stays proportionate on a phone instead of the fixed-offset corner label it used to be (18px
	of a 400px-tall viewport reads as roughly three times its desktop size). Client-only. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PlayerState = Import("PlayerState")
local Loop = Import("Loop")
local InputMode = Import("InputMode")
local TopbarText = Import("TopbarText")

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
local readout: any -- Import() erases the module's exported Readout type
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

local function paint()
	local now = text()
	if now == "" or now == shown then
		return
	end
	shown = now
	readout.setText(now)
end

function NetInfoController:Init()
	readout = TopbarText.new({
		name = "NetInfo",
		align = "Right",
		order = ORDER,
		textSize = TEXT_SIZE,
	})
	paint()
	ReplicatedStorage:GetAttributeChangedSignal(REGION_ATTR):Connect(paint)
	-- Down for the match: the standings board starts at the top of that corner now, and region/ping is
	-- chrome you read while deciding to play, not while driving.
	PlayerState.observe(function()
		readout.setVisible(not PlayerState.isMatch())
	end)
end

function NetInfoController:Start()
	-- Same test the visibility observe uses: the readout is hidden for the whole match, so repainting it
	-- there was work nobody could see.
	Loop.every(REFRESH, paint, { active = function()
		return not PlayerState.isMatch()
	end })
end

return NetInfoController
