--!strict
--@title: KartWonNotice
--[[@description:
	Tells the winner of a 1v1 that they took the loser's personal kart (KartWager fires
	"KartSkinWon" server-side, only ever to the one player who won it).

	Deliberately thin: the whole client surface for a prize is `announce` below. It routes through
	the shared Notice banner because that is what exists today -- when the real notification system
	lands, re-point that one function at it and nothing else moves.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Notice = Import("Notice")
local UiSound = Import("UiSound")

local KartWonNotice = {}

-- The race is still on screen when this lands, so it waits out the finish before interrupting.
local ANNOUNCE_DELAY = 3.0
local BANNER_SECONDS = 7.0

local function announce(skinName: string, fromName: string)
	Notice.banner("🏆  KART WON", string.format("You took %s off %s. It's in your garage.", skinName, fromName), BANNER_SECONDS)
	UiSound.play("Ability Cast", 0.6)
end

function KartWonNotice:Init() end

function KartWonNotice:Start()
	-- Off the loader's Start barrier: the server only creates KartSkinWon when a wager is actually
	-- won, so waiting for it here stalls the whole boot until the first-ever 1v1 prize.
	task.spawn(function()
		Network.OnClientEvent("KartSkinWon"):Connect(function(_skinId, skinName, fromName)
			if type(skinName) ~= "string" or type(fromName) ~= "string" then
				return
			end
			task.delay(ANNOUNCE_DELAY, announce, skinName, fromName)
		end)
	end)
end

return KartWonNotice
