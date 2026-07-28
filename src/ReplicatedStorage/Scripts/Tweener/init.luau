--@title: Tweener
--[[@description:
	Shared front end for GUI motion. TweenBounce is the default for buttons (hover, press, pop): it
	springs to the goal and overshoots slightly rather than easing on a fixed clock, so an interrupt
	picks up from wherever the motion was instead of snapping or queueing.

	SIZE GOES ON A UIScale, never on Size: tweening Size on a layout child shoves its neighbours
	along the row, and on an authored widget it fights the design's own constraints. Spring the
	UIScale's Scale and the whole widget moves as one.

	Spring is spr (Fractality, MIT) vendored as a child so this module is self-contained; it is the
	ONE copy in the game (Controllers/Shared/spr re-exports it) — two copies would each run their own
	loop and state table, and springing the same property from both would fight.

	API:
		Tweener:TweenBounce(obj, goal, damping?, frequency?)  -- springs; defaults 0.375 / 4
		Tweener:Tween(obj, tweenInfo, goal, yield?)           -- fixed-duration TweenService
		Tweener:Stop(obj, property?)                          -- drop the spring, leave it where it is
		Tweener:Completed(obj, callback)
]]

local TweenService = game:GetService("TweenService")
local Spring = require(script:WaitForChild("Spring"))

local module = {}

function module:Tween(obj : Instance,tweeninfo : TweenInfo,goal : {},yield : boolean)
	if obj and tweeninfo and goal then
		local tween = TweenService:Create(obj,tweeninfo,goal)
		tween:Play()

		if not yield then
			tween.Completed:Connect(function()
				tween:Destroy()
				tween = nil
			end)
		else
			tween.Completed:Wait()
			tween:Destroy()
			tween = nil
		end

		return tween
	end
end

function module:TweenBounce(obj : Instance, goal : {},damping : number, frequency : number)
	if obj and goal then
		return Spring.target(obj, damping or 0.375, frequency or 4, goal)
	end
end

-- A spring with no way off it can't be interrupted cleanly: whoever takes the property over next
-- (a jump-to-end, a reduced-motion path) needs the old spring gone or it keeps writing every frame.
function module:Stop(obj : Instance, property : string?)
	if obj then
		Spring.stop(obj, property)
	end
end

function module:Completed(obj : Instance, callback : () -> ())
	if obj and callback then
		Spring.completed(obj, callback)
	end
end

return module
