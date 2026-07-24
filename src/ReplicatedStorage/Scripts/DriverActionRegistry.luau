--!strict
--@title: DriverActionRegistry
--[[@description:
	Client-only bridge from the ability layer to the LOCAL player's DriverAnimator. The own-kart
	DriverAnimator binds its playAction handler here on attach; abilities (which run OnActivated on
	every client) call play() guarded to the caster, so only the caster's own driver animates. The
	overlay then replicates to peers via the network-owned character. Inert on the server.

	One local driver at a time, so a single slot: a later bind replaces an earlier one; unbind only
	clears if it still owns the slot (guards a stale detach after a kart swap).
]]

local DriverActionRegistry = {}

export type Phase = "play" | "release"
type Handler = (action: string, phase: Phase) -> ()
local current: Handler? = nil

function DriverActionRegistry.bind(handler: Handler)
	current = handler
end

function DriverActionRegistry.unbind(handler: Handler)
	if current == handler then
		current = nil
	end
end

-- Play a named driver action on the local kart, if a driver is bound. No-op otherwise
-- (no kart, driver anims off, or action unknown for this kart's grip style). An action with a
-- DriverActionConfig.HoldWindow loops its idle-hold segment until release().
function DriverActionRegistry.play(action: string)
	local h = current
	if h then
		h(action, "play")
	end
end

-- Resume a held action's swing (call when the ability's windup ends / the projectile launches).
function DriverActionRegistry.release(action: string)
	local h = current
	if h then
		h(action, "release")
	end
end

return DriverActionRegistry
