--!strict
-- Admin "fly [speed]": registers the Fly effect kind into this client's Effects.apply
-- loop so the OWNER of a kart stamped with Effect_Fly_* flies it freely (WASD, drift key
-- to climb) at the stamped speed, gravity/ground-snap bypassed. All the motion logic lives
-- in the shared KartFly kind; this is just the client-side wire-up (like AdminSizeFX).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local KartFly = Import("Scripts/Abilities/Util/KartFly")

local AdminFlyFX = {}
local started = false

function AdminFlyFX.start()
	if started then return end
	started = true
	-- Idempotent register; the kind is inert until the server stamps Effect_Fly_* on
	-- a kart this client owns and OwnKartView's per-tick Effects.apply pumps it.
	KartFly.register()
end

return AdminFlyFX
