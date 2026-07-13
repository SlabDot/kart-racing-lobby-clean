--@title: ProfileInfo
--[[@description: Server resolver: a userId -> PlayerCard.Info (name + level + win streak), so the
	queue screens and training board read profile stats one consistent way. Level comes from the
	replicated leaderstats Level, streak from DataService WinStreak. ]]

local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local ProfileInfo = {}

local function levelOf(player: Player): number?
	local ls = player:FindFirstChild("leaderstats")
	local lvl = ls and ls:FindFirstChild("Level")
	return lvl and lvl:IsA("ValueBase") and (lvl :: any).Value or nil
end

function ProfileInfo.forUserId(userId: number)
	local p = Players:GetPlayerByUserId(userId)
	local device = p and p:GetAttribute("DeviceType")
	return {
		userId = userId,
		displayName = if p then p.DisplayName else ("User " .. userId),
		level = if p then levelOf(p) else nil,
		streak = if p then (tonumber(DataService:Get(p, "WinStreak")) or 0) else 0,
		device = if typeof(device) == "string" then device else nil,
	}
end

return ProfileInfo
