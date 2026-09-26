--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: DriftBoost
--[[@description:
	The drift readout authored under the speedo (KartHUD > Content > DriftBoost): the bar fills with
	the charge, the label counts the tier banked. Own-kart, cosmetic, no replication.

	It holds for a beat past the release, because the sim clears the charge on the very tick that pays
	it out -- without the hold, the tier you earned would never be readable.
]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local UIAnim = Import("UIAnim")
local NitroFlames = Import("NitroFlames")
local Log = Import("Scripts/Log")

local DriftBoost = {}

-- How long the verdict stays up after the release. The miss is shorter on purpose: a failed drift is
-- already costing you the corner, and parking the news over the speedo makes it cost more.
local HOLD, FAIL_HOLD = 0.55, 0.34
-- The same red the drift edge used for a miss.
local FAIL = Color3.fromRGB(255, 96, 88)
-- The number is the multiplier the boost is worth, so a drift that banked nothing is x1 -- not x0,
-- which reads as the widget being broken rather than as "no bonus yet". Tier 1 is x2.
local function multiplier(tier: number): string
	return "x" .. tostring(math.max(tier, 0) + 1)
end
-- The highlight travels faster at each tier: the pace is the urgency, the same reading the flames'
-- breath uses. Index 0 (charging, nothing banked yet) is the slow one.
local SHINE_PERIOD = { 2.2, 1.5, 1.1, 0.75, 0.55 }
-- Chasing rather than snapping: the charge climbs smoothly, but a stun or a release drops it in one
-- tick and a spring makes that read as a fall instead of a cut.
local BAR_SPRING = { 1, 9 }
local RISE, SINK = 14, 12
-- The charge runs from the first tick; only the readout waits, so short corner drifts stay uncluttered.
local REVEAL_DELAY = 2
-- Below this the goal has not moved enough to be worth re-targeting the spring.
local FILL_EPSILON = 0.004

export type Handle = {
	set: (charge: number, tier: number, drifting: boolean) -> (),
	release: (paid: boolean, attempt: boolean, tier: number) -> (),
	detach: () -> (),
}

local function noop(): Handle
	return { set = function() end, release = function() end, detach = function() end }
end

-- `tiers` is the three charge thresholds, ascending. The bar fills toward the NEXT tier and starts
-- over as each one banks, so a long slide reads as three earned bars instead of one slow crawl -- the
-- multiplier beside it is what carries the progress that the emptied bar no longer shows.
function DriftBoost.attach(gui: GuiObject, tiers: { number }): Handle
	local box = gui:FindFirstChild("DriftBoost", true) :: GuiObject?
	if not box then
		Log.print("[DriftBoost] no DriftBoost widget under KartHUD; the charge readout is off")
		return noop()
	end
	-- Scoped to the widget: `Bar` is the speedometer's name for its fill too, and which one a
	-- recursive search from the root reaches first is child order, not a contract.
	local fill = box:FindFirstChild("Bar", true) :: GuiObject?
	local count = box:FindFirstChild("Boost", true) :: TextLabel?
	local title = box:FindFirstChild("Title", true) :: TextLabel?
	local gradients: { UIGradient } = {}
	if fill then
		local g = fill:FindFirstChildOfClass("UIGradient")
		if g then
			table.insert(gradients, g)
		end
	end

	local boxHome = box.Visible
	local fillHome = if fill then fill.Size else nil
	local countHome = if count then count.Text else nil
	-- Driven by however many thresholds the caller passes, not a fixed three: the roster gained a
	-- fourth drift tier and a hardcoded loop silently dropped it off the meter.
	local marks: { number } = {}
	for i = 1, #tiers do
		local v = tiers[i]
		marks[i] = if typeof(v) == "number" and v > (marks[i - 1] or 0) then v else (marks[i - 1] or 0) + 1
	end

	-- Progress inside the CURRENT tier: 0 at the rung just banked, 1 at the next one. Past the top tier
	-- there is nothing left to fill toward, so it stays pinned.
	local function fillAlpha(charge: number): number
		local lo = 0
		for _, mark in marks do
			if charge < mark then
				return math.clamp((charge - lo) / (mark - lo), 0, 1)
			end
			lo = mark
		end
		return 1
	end

	local up = false
	local wasDrifting = false
	local driftSince = 0
	local holdUntil = 0
	local shownFill = -1
	local shownTier = -1
	local stopShine: (() -> ())? = nil
	local stopGleam: (() -> ())? = nil
	local sweep: (() -> ())? = nil -- jumps the gleam's queue, for the frame the number changes
	-- The release owns the exit once it has spoken; without this the plain drifting -> not-drifting
	-- transition in `set` would overwrite the verdict's hold with its own.
	local verdictSeen = false

	local function shine(tier: number)
		if stopShine then
			stopShine()
			stopShine = nil
		end
		if #gradients > 0 then
			local period = SHINE_PERIOD[math.clamp(tier, 0, #SHINE_PERIOD - 1) + 1]
			stopShine = UIAnim.shine(gradients, { amount = 0.45, period = period })
		end
	end

	local function paintFill(alpha: number, snap: boolean)
		if not (fill and fillHome) then
			return
		end
		local home = fillHome :: UDim2
		local goal = UDim2.new(home.X.Scale * alpha, home.X.Offset, home.Y.Scale, home.Y.Offset)
		if snap then
			UIAnim.reseat(fill :: GuiObject, "Size") -- the spring's stored position is a drift ago
			;(fill :: GuiObject).Size = goal
		else
			UIAnim.springTo(fill :: GuiObject, { Size = goal }, BAR_SPRING)
		end
		shownFill = alpha
	end

	-- `rise` is false when the widget is already up: a bump mid-slide plays a verdict and the drift
	-- resumes under the same held key, so the readout has to start over WITHOUT re-entering.
	local function arm(rise: boolean)
		up = true
		shownTier = -1
		verdictSeen = false
		holdUntil = 0
		paintFill(0, true)
		if count then
			(count :: TextLabel).Text = multiplier(0)
		end
		if not stopGleam and count then
			-- One sweep as it arrives, then a `gap` no drift outlives: the light is FOR the tier-ups, and
			-- sweeping on its own beat would make the number read as flashing. `delay` is not the way to
			-- park it -- that is a task.delay thread per drift, and task.delay cannot be cancelled.
			stopGleam, sweep = UIAnim.gleam(count :: TextLabel, { band = 0.13, strength = 0, gap = 60 })
		end
		if rise then
			UIAnim.riseIn(box :: GuiObject, RISE)
		end
		shine(0)
	end

	local function show()
		arm(true)
	end

	local function hide()
		up = false
		holdUntil = 0
		if stopShine then
			stopShine()
			stopShine = nil
		end
		UIAnim.sinkOut(box :: GuiObject, SINK, function()
			-- Reset only once it is gone: resetting on the way out is a visible rewind.
			paintFill(0, true)
			if stopGleam then
				stopGleam() -- the streak copy is parented to the label, so it must not outlive the widget
				stopGleam, sweep = nil, nil
			end
			if count and countHome then
				(count :: TextLabel).Text = countHome :: string
			end
		end)
	end

	local function setTier(tier: number)
		local rose = shownTier >= 0 and tier > shownTier
		shownTier = tier
		if count then
			(count :: TextLabel).Text = multiplier(tier)
		end
		if rose then
			-- The banked tier is the whole point of the widget, so it gets the loudest beat we have, and
			-- every layer of it fires on the SAME frame the number changes: the multiplier kicks and a light
			-- sweeps the new figure, the frame and the bar both flash in the tier's own flame colour, the
			-- title nods, and the highlight speeds up for the rest of the slide.
			local hot = select(2, NitroFlames.driftTint(tier))
			if count then
				UIAnim.punch(count :: TextLabel, 1.55)
			end
			if sweep then
				(sweep :: () -> ())()
			end
			if title then
				UIAnim.punch(title :: TextLabel, 1.12)
			end
			UIAnim.punch(box :: GuiObject, 1.07)
			UIAnim.flash(box :: GuiObject, hot)
			if fill then
				UIAnim.flash(fill :: GuiObject, hot)
			end
		end
		shine(tier)
	end

	local handle: Handle = {}

	-- HOW IT ENDED, and the only moment this widget has anything to say. `paid` is the caller's verdict,
	-- not ours: it is the one that knows a stun or a stall also loses the boost you had banked.
	-- A tap that never charged says nothing at all -- it just leaves.
	function handle.release(paid: boolean, attempt: boolean, tier: number)
		if not up then
			return
		end
		verdictSeen = true
		if paid then
			-- It cashed: the bar goes ALL the way, whatever it was sitting at. The charge is spent, and a
			-- bar left half full reads as a boost half taken.
			paintFill(1, false)
			if title then
				UIAnim.punch(title :: TextLabel, 1.18)
			end
			if count then
				UIAnim.punch(count :: TextLabel, 1.5)
			end
			if sweep then
				(sweep :: () -> ())()
			end
			UIAnim.punch(box :: GuiObject, 1.08)
			UIAnim.flash(box :: GuiObject, select(2, NitroFlames.driftTint(tier)))
			shine(3) -- the fastest rung for the beat it is up: it just paid, so it reads as spent energy
			holdUntil = os.clock() + HOLD
		elseif attempt then
			-- It did not. The bar DRAINS rather than snapping empty, because watching the charge go is the
			-- feedback; a bar that is simply gone next frame reads as the widget closing, not as a loss.
			paintFill(0, false)
			if count then
				(count :: TextLabel).Text = multiplier(0)
				UIAnim.punch(count :: TextLabel, 0.82) -- below 1 squashes: UIAnim's own "rejected" poke
			end
			shownTier = 0
			UIAnim.punch(box :: GuiObject, 0.94)
			UIAnim.flash(box :: GuiObject, FAIL)
			holdUntil = os.clock() + FAIL_HOLD
		else
			holdUntil = 0
		end
	end

	function handle.set(charge: number, tier: number, drifting: boolean)
		local now = os.clock()
		if wasDrifting and not drifting and not verdictSeen then
			-- No verdict came (the caller does not track this drift): a drift that banked nothing has
			-- nothing to read, so it leaves at once.
			holdUntil = if tier >= 1 then now + HOLD else 0
		end
		if drifting and not wasDrifting then
			driftSince = now
		end
		wasDrifting = drifting

		if drifting and not up then
			if now - driftSince < REVEAL_DELAY then
				return
			end
			show()
		elseif drifting and verdictSeen then
			arm(false)
		elseif up and not drifting and now >= holdUntil then
			hide()
		end
		-- The verdict owns the bar and the number for as long as it is up: the sim has already zeroed the
		-- charge, so tracking it here would undo the drain or the slam we just started.
		if not up or verdictSeen then
			return
		end

		if tier ~= shownTier then
			-- Empty it on the way up, and SNAP: the tier-up flash is the payoff beat, and a spring draining
			-- the old bar across it would read as the charge being taken away rather than banked. The TOP
			-- tier is the exception -- there is no next rung to fill toward, so it stays full.
			if shownTier >= 0 and tier > shownTier and tier < #marks then
				paintFill(0, true)
			end
			setTier(tier)
		end
		local alpha = fillAlpha(charge)
		if math.abs(alpha - shownFill) >= FILL_EPSILON then
			paintFill(alpha, false)
		end
	end

	function handle.detach()
		if stopShine then
			stopShine()
			stopShine = nil
		end
		if stopGleam then
			stopGleam()
			stopGleam, sweep = nil, nil
		end
		up, wasDrifting, holdUntil, verdictSeen = false, false, 0, false
		shownFill, shownTier = -1, -1
		if fill and fillHome then
			UIAnim.reseat(fill :: GuiObject, "Size")
			;(fill :: GuiObject).Size = fillHome :: UDim2
		end
		if count and countHome then
			(count :: TextLabel).Text = countHome :: string
		end
		(box :: GuiObject).Visible = boxHome
	end

	return handle
end

return DriftBoost
