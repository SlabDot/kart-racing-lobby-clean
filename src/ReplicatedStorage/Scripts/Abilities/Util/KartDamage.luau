--!strict
--@title: KartDamage
--[[@description:
	The seam abilities deal kart HP through. Shared code cannot require a server service, so
	KartHealthService binds the sink at Start; with the system off, or on a client, a hit does nothing.
]]

local KartDamage = {}

type Sink = (kart: Model, amount: number, away: Vector3?) -> ()

local sink: Sink? = nil

function KartDamage.bind(fn: Sink)
	sink = fn
end

function KartDamage.hit(kart: Model, amount: number, away: Vector3?)
	local fn = sink
	if fn and amount > 0 then
		fn(kart, amount, away)
	end
end

return KartDamage
