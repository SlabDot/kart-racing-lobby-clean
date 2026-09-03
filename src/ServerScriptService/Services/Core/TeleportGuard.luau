--@title: TeleportGuard
--@description: Every server teleport goes through here. Latches off for the life of the server the
-- first time Roblox refuses one for being in Studio, so a retry loop cannot spam a session that was
-- never able to travel.

local TeleportService = game:GetService("TeleportService")

local TeleportGuard = {}

-- Roblox refuses a Studio teleport ASYNCHRONOUSLY, through TeleportInitFailed rather than an error out
-- of TeleportAsync, so the caller's pcall always succeeds and every retry ladder runs to the end. The
-- flag is the only thing that tells a second attempt apart from a first.
local refused = false

TeleportService.TeleportInitFailed:Connect(function(_player, _result, message)
	if refused or type(message) ~= "string" or not string.find(message, "Studio") then
		return
	end
	refused = true
	warn("[TeleportGuard] Roblox refused a teleport for being in Studio. Every further teleport on this"
		.. " server is skipped. Team Test is not RunService:IsStudio() but still cannot travel — see"
		.. " MatchmakingConfig.IsStudioSession().")
end)

function TeleportGuard.blocked(): boolean
	return refused
end

-- Returns false plus a reason instead of throwing, so a caller's retry ladder reads it as the failure
-- it is and stops rather than sleeping through its remaining attempts.
function TeleportGuard.send(placeId: number, players: { Player }, options: TeleportOptions?, reason: string?): (boolean, string?)
	local names = {}
	for _, p in players do
		table.insert(names, p.Name)
	end
	local who = string.format("%s -> place %d for %d player(s): %s",
		reason or "unattributed", placeId, #players, table.concat(names, ", "))
	if refused then
		warn("[TeleportGuard] SKIPPED " .. who .. " (teleports already refused on this server)")
		return false, "teleports are disabled on this server (Roblox already refused one for being in Studio)"
	end
	print("[TeleportGuard] ATTEMPT " .. who)
	local ok, err = pcall(function()
		TeleportService:TeleportAsync(placeId, players, options)
	end)
	return ok, if ok then nil else tostring(err)
end

return TeleportGuard
