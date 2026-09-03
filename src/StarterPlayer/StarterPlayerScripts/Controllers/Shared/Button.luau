--!strict
--@title: Button
--[[@description:
	A press, with the teardown attached: the handler is tracked by Conns and hover reads GuiState.
	See docs/ui-architecture.md. Pure helper: no Init/Start.
]]

local Conns = require(script.Parent.Conns)
local UiSound = require(script.Parent.UiSound)

local Button = {}

export type Options = {
	sound: (string | boolean)?,
	debounce: number?,
	hover: ((on: boolean) -> ())?,
}

local DEFAULT_DEBOUNCE = 0.15

function Button.bind(button: GuiButton?, onPress: () -> (), opts: Options?): () -> ()
	if not button then
		warn("Button.bind: no button")
		return function() end
	end

	local options: Options = opts or {}
	local sound = options.sound
	local debounce = options.debounce or DEFAULT_DEBOUNCE
	local last = 0

	local press = Conns.instance(
		button,
		button.Activated:Connect(function()
			local now = os.clock()
			if now - last < debounce then
				return
			end
			last = now
			if sound ~= false then
				UiSound.play(if type(sound) == "string" then sound else UiSound.TICK)
			end
			onPress()
		end)
	)

	local hoverConn: RBXScriptConnection? = nil
	if options.hover then
		local onHover = options.hover
		-- GuiState is the engine's own hit test; MouseEnter/MouseLeave miss the edges of a button that
		-- moves or is covered.
		hoverConn = Conns.instance(
			button,
			button:GetPropertyChangedSignal("GuiState"):Connect(function()
				onHover(button.GuiState == Enum.GuiState.Hover or button.GuiState == Enum.GuiState.Press)
			end)
		)
	end

	return function()
		press:Disconnect()
		if hoverConn then
			hoverConn:Disconnect()
		end
	end
end

-- Active is what actually gates Activated; AutoButtonColor is the look that has to follow it.
function Button.setEnabled(button: GuiButton?, on: boolean)
	if not button then
		return
	end
	button.Active = on
	button.Selectable = on
	button.AutoButtonColor = on
end

return Button
