--!nonstrict
-- Input/Hold: press/hold/long-press classifier for GuiButtons or custom sources.
--
-- local h = Hold.attach(button, { tap = 0.25, hold = 0.6, longPress = 1.5 })
-- h.Tap:Connect(function() end)         -- released before `hold`
-- h.HoldStart:Connect(function() end)   -- crossed `hold` threshold
-- h.HoldEnd:Connect(function() end)     -- released after HoldStart
-- h.LongPress:Connect(function() end)   -- still held at `longPress`
-- h:Destroy()

local Signal = require(script.Parent.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Parent.Maid)

local Hold = {}

local DEFAULTS = { tap = 0.25, hold = 0.6, longPress = nil }

local function makeHandle(opts)
	opts = opts or {}
	local self = {
		_tap = opts.tap or DEFAULTS.tap,
		_hold = opts.hold or DEFAULTS.hold,
		_longPress = opts.longPress,
		_maid = Maid.new(),
		_pressedAt = nil,
		_holdFired = false,
		_holdThread = nil,
		_longThread = nil,
		Tap       = Signal.new(),
		HoldStart = Signal.new(),
		HoldEnd   = Signal.new(),
		LongPress = Signal.new(),
	}

	function self:_onPressed()
		if self._pressedAt then return end
		self._pressedAt = os.clock()
		self._holdFired = false
		self._holdThread = task.delay(self._hold, function()
			if self._pressedAt then
				self._holdFired = true
				self.HoldStart:Fire()
			end
		end)
		if self._longPress then
			self._longThread = task.delay(self._longPress, function()
				if self._pressedAt and self._holdFired then
					self.LongPress:Fire()
				end
			end)
		end
	end

	function self:_onReleased()
		if not self._pressedAt then return end
		local held = os.clock() - self._pressedAt
		self._pressedAt = nil
		if self._holdThread then pcall(task.cancel, self._holdThread); self._holdThread = nil end
		if self._longThread then pcall(task.cancel, self._longThread); self._longThread = nil end
		if self._holdFired then
			self._holdFired = false
			self.HoldEnd:Fire()
		elseif held <= self._tap then
			self.Tap:Fire()
		end
	end

	function self:cancel()
		if not self._pressedAt then return end
		self._pressedAt = nil
		if self._holdThread then pcall(task.cancel, self._holdThread); self._holdThread = nil end
		if self._longThread then pcall(task.cancel, self._longThread); self._longThread = nil end
		if self._holdFired then
			self._holdFired = false
			self.HoldEnd:Fire()
		end
	end

	function self:isDown(): boolean
		return self._pressedAt ~= nil
	end

	function self:Destroy()
		self:cancel()
		self._maid:Destroy()
		self.Tap:Destroy()
		self.HoldStart:Destroy()
		self.HoldEnd:Destroy()
		self.LongPress:Destroy()
	end

	return self
end

function Hold.attach(button: GuiButton, opts)
	assert(typeof(button) == "Instance", "Hold.attach: button required")
	local self = makeHandle(opts)
	self._maid:Give(button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
			or input.UserInputType == Enum.UserInputType.Gamepad1 then
			self:_onPressed()
		end
	end))
	self._maid:Give(button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
			or input.UserInputType == Enum.UserInputType.Gamepad1 then
			self:_onReleased()
		end
	end))
	-- Auto-cancel if pointer leaves the button so we don't latch.
	self._maid:Give(button.MouseLeave:Connect(function() self:cancel() end))
	return self
end

function Hold.attachCallbacks(source, opts)
	assert(type(source) == "table", "Hold.attachCallbacks: source table required")
	assert(source.pressed and source.released, "Hold.attachCallbacks: needs pressed/released Signals")
	local self = makeHandle(opts)
	self._maid:Give(source.pressed:Connect(function() self:_onPressed() end))
	self._maid:Give(source.released:Connect(function() self:_onReleased() end))
	return self
end

-- Pure programmatic source: call :press()/:release() yourself.
function Hold.attachManual(opts)
	local self = makeHandle(opts)
	function self:press()    self:_onPressed() end
	function self:release()  self:_onReleased() end
	return self
end

return Hold
