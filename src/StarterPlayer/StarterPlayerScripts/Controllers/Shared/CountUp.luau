--@title: CountUp
--[[@description:
	The reward count-up: a number climbing into place with a tick under it, for a figure the player has
	just earned. Smoothstepped so it eases onto the total, and it TICKS as it climbs -- silent digits
	scrolling read as a loading spinner rather than a payout.

	Shared so the win screen's reward and the wallet pill's payout are one beat: a player who watches
	both in the same minute should not be able to tell them apart.

	  CountUp.run(label, 0, volts, { format = function(n) return `+{Money.comma(n)}` end })

	Pure helper, no Init/Start. Returns its thread, so a caller replacing a live roll can cancel the one
	it is superseding -- two rolls on one label land on whichever finished last, not on the true value.
]]

local RunService = game:GetService("RunService")

local Money = require(script.Parent:WaitForChild("Money"))
local UiSound = require(script.Parent:WaitForChild("UiSound"))

local CountUp = {}

-- The reward pace. Long enough that the climb is the event rather than a stutter on the way to the
-- answer; short enough that nothing has to wait on it to become clickable.
CountUp.REWARD_TIME = 0.7
-- Between ticks. Below UiSound's own throttle (MIN_GAP) they would simply be dropped.
CountUp.TICK_GAP = 0.09

export type Opts = {
	duration: number?,
	format: ((number) -> string)?,
	tickGap: number?,
	silent: boolean?, -- for a roll that is bookkeeping rather than a payoff
	-- Checked every frame: false retires the roll WITHOUT landing it, so a superseded reveal cannot
	-- write its total over whatever replaced it.
	alive: (() -> boolean)?,
	onDone: (() -> ())?,
}

function CountUp.run(label: TextLabel, from: number, to: number, opts: Opts?): thread
	local o = opts or {}
	local duration = math.max(o.duration or CountUp.REWARD_TIME, 0.01)
	local format = o.format or Money.comma
	local tickGap = o.tickGap or CountUp.TICK_GAP
	local alive = o.alive
	return task.spawn(function()
		local t0 = os.clock()
		local nextTick = 0
		while true do
			if alive and not alive() then
				return
			end
			local elapsed = os.clock() - t0
			local a = math.min(elapsed / duration, 1)
			local eased = a * a * (3 - 2 * a) -- smoothstep, so it eases onto the total
			label.Text = format(math.floor(from + (to - from) * eased + 0.5))
			if a >= 1 then
				break
			end
			if not o.silent and elapsed >= nextTick then
				nextTick = elapsed + tickGap
				-- Pitch rises with progress: the climb has somewhere it is going, and a flat tick does
				-- not say so.
				UiSound.play(UiSound.TICK, 0.16, 1.5 + a * 0.5)
			end
			RunService.RenderStepped:Wait()
		end
		label.Text = format(to)
		if not o.silent then
			UiSound.play(UiSound.REWARD, 0.5)
		end
		if o.onDone then
			o.onDone()
		end
	end)
end

return CountUp
