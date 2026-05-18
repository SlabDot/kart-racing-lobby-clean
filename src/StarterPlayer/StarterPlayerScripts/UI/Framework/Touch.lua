--[[
	Touch — hover, long-press, and outside-dismiss helpers.

	Why: Mouse{Enter,Leave,Move} do not fire on touch devices, so every
	hover-driven tooltip / highlight that worked on desktop is dead on
	mobile. Rewriting each screen to branch on Platform every time is
	error-prone — this module gives one consistent shim.

	Behavior matrix:

	          Desktop                         Touch
	          ─────────────────────────────── ───────────────────────────
	  Hover   MouseEnter → onEnter            Tap → onEnter (toggles)
	          MouseLeave → onLeave            Tap again / tap outside → onLeave
	  LongPr. (n/a; right-click via Bind...)  Hold >= duration → fire

	Returns a `disconnect()` for each binding so screens can clean up in
	their :OnDestroy(). All bindings respect Platform.OnBucketChanged so
	plugging in a keyboard mid-session swaps behavior live.
--]]

local UserInputService = game:GetService("UserInputService")
local Platform         = require(script.Parent:WaitForChild("Platform"))

local LONG_PRESS_DEFAULT = 0.35  -- seconds; matches iOS Haptic Touch threshold

local Touch = {}

local function isPointerInput(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch
end

-- ── Hover (mouse) / Tap-toggle (touch) ──────────────────────────────────
-- onEnter(): show tooltip / highlight
-- onLeave(): hide
--
-- Desktop semantics are unchanged. On touch the element behaves as a
-- two-state toggle: first tap calls onEnter, subsequent tap (anywhere)
-- calls onLeave. The global "tap anywhere else" listener is created once
-- per binding and cleaned up by the returned disconnect.
function Touch.BindHover(guiObject, onEnter, onLeave)
	local connections = {}
	local entered = false
	local outsideConn

	local function enter()
		if entered then return end
		entered = true
		if onEnter then onEnter() end
	end
	local function leave()
		if not entered then return end
		entered = false
		if onLeave then onLeave() end
		if outsideConn then outsideConn:Disconnect() outsideConn = nil end
	end

	local function wireDesktop()
		table.insert(connections, guiObject.MouseEnter:Connect(enter))
		table.insert(connections, guiObject.MouseLeave:Connect(leave))
	end

	local function wireTouch()
		table.insert(connections, guiObject.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch then return end
			if entered then
				leave()
			else
				enter()
				-- Tap-outside dismisses. Start the listener AFTER this frame
				-- so the activating tap doesn't immediately dismiss us.
				task.defer(function()
					if not entered then return end
					outsideConn = UserInputService.InputBegan:Connect(function(other)
						if other.UserInputType ~= Enum.UserInputType.Touch then return end
						-- AbsolutePosition+Size hit-test (cheaper than rebuilding from
						-- input.Position vs every descendant; tooltips are atomic).
						local p, s = guiObject.AbsolutePosition, guiObject.AbsoluteSize
						local x, y = other.Position.X, other.Position.Y
						if x < p.X or x > p.X + s.X or y < p.Y or y > p.Y + s.Y then
							leave()
						end
					end)
				end)
			end
		end))
	end

	if Platform.IsTouch() then wireTouch() else wireDesktop() end

	return function()
		for _, c in ipairs(connections) do c:Disconnect() end
		if outsideConn then outsideConn:Disconnect() end
		connections = {}
	end
end

-- ── Long-press (touch only; on desktop you'd bind MouseButton2 separately) ──
function Touch.BindLongPress(guiObject, onLongPress, duration)
	duration = duration or LONG_PRESS_DEFAULT
	local thread
	local connections = {}

	table.insert(connections, guiObject.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.Touch then return end
		if thread then task.cancel(thread) end
		thread = task.delay(duration, function()
			thread = nil
			if onLongPress then onLongPress() end
		end)
	end))
	local function cancel(input)
		if input and input.UserInputType ~= Enum.UserInputType.Touch then return end
		if thread then task.cancel(thread) thread = nil end
	end
	table.insert(connections, guiObject.InputEnded:Connect(cancel))
	table.insert(connections, guiObject.InputChanged:Connect(function(input)
		-- Cancel if finger drags significantly (treat as scroll, not press).
		if input.UserInputType == Enum.UserInputType.Touch then
			if input.Delta and input.Delta.Magnitude > 10 then cancel(input) end
		end
	end))

	return function()
		for _, c in ipairs(connections) do c:Disconnect() end
		if thread then task.cancel(thread) end
		connections = {}
	end
end

-- ── Outside-dismiss (used by panels that should close on any tap outside) ──
function Touch.BindOutsideDismiss(guiObject, onDismiss)
	local conn = UserInputService.InputBegan:Connect(function(input)
		if not isPointerInput(input) then return end
		if not guiObject.Parent then return end
		local p, s = guiObject.AbsolutePosition, guiObject.AbsoluteSize
		local x, y = input.Position.X, input.Position.Y
		if x < p.X or x > p.X + s.X or y < p.Y or y > p.Y + s.Y then
			if onDismiss then onDismiss() end
		end
	end)
	return function() conn:Disconnect() end
end

return Touch
