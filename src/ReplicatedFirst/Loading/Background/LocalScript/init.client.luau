local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")

local TweenService = require(script:WaitForChild("Tweener"))
local spr = require(script.Tweener:WaitForChild("Spring"))
local Settle = require(script:WaitForChild("Settle"))

local plr = Players.LocalPlayer
local UI = script.Parent

local Letters = {
	[1] = UI.Logo.E2;
	[2] = UI.Logo.K;
	[3] = UI.Logo.A;
	[4] = UI.Logo.T;
	[5] = UI.Logo.R;
	[6] = UI.Logo.E;
	[7] = UI.Logo.V;
}

-- Deliberately NOT SoundKit and NOT on the SFX bus: this plays before ReplicatedStorage has
-- replicated and before the player's settings exist, so a routed sound would be gambling on both.
-- The boot sting is the one thing in the game that always plays. Parented to SoundService, or the
-- boot script's Destroy cuts it off mid-note. Built at script load, played on the logo's first
-- move: the 3s before that is a dead hold, and a sting spent under a black screen is a sting nobody
-- hears land.
local sting = script:WaitForChild("Sound")

-- THE CUE. Everything below is a per-frame simulation — letters fly in on gravity, the wheel spins on
-- accumulated dt — so a frame the sequence doesn't get is a letter that teleports across the screen.
-- It used to start on script load, which is the single heaviest moment the client has: the DataModel
-- is still replicating and ClientInit has just fired the icon preloads. So it holds for its own art to
-- be resident, for the world to have landed, and for a run of frames that actually arrive.
--
-- All three share ONE deadline, and none of them can outlast it: the boot screen is holding on
-- IntroDone, so a gate that never opens is a screen that never lifts.
local CUE_LIMIT = 10
-- Slower than this and the letters visibly jump between frames rather than fly.
local SMOOTH_DT = 1 / 25
local SMOOTH_FRAMES = 20

-- Short enough that the hold after the intro always gets a few: the boot script goes on holding until
-- the client is dressed, and a tip line that never changes is as dead as no tip at all.
local TIP_SWAP = 7
local TIP_FADE = 0.25
local Tips = require(script:WaitForChild("Tips"))

-- LoadingText's percentage. Each boot signal owns a band, and the number closes on its band's ceiling
-- exponentially — fast while there is ground to cover, creeping once there isn't. That shape is the
-- point: a quick join runs 0-10-50-90-100 in a blink, while a slow one visibly ticks 95, 96, 97 instead
-- of freezing on a dead figure. It can never reach a ceiling until that stage actually completes, and
-- never goes backwards; a percentage that drops is worse than no percentage at all.
-- `rate` is the share of the remaining gap closed per second, so it sets how the band FEELS: the first
-- two snap, the last one deliberately crawls. That last rate is the number worth tuning — it is what
-- puts a long wait around 89% at ten seconds and 97% at twenty, instead of parking on one figure.
-- Percent per second, and LINEAR unlike the bands: an exponential approach converges on 100 without
-- ever printing it, and the last thing the player sees before the screen goes should be it completing.
local PROGRESS_FINISH_SPEED = 120
local PROGRESS_BANDS = {
	{ ceiling = 25, rate = 0.9, label = "Loading the world", done = function()
		return game:IsLoaded()
	end },
	{ ceiling = 55, rate = 0.9, label = "Loading your profile", done = function()
		return plr:GetAttribute("DataReady") == true
	end },
	{ ceiling = 99, rate = 0.15, label = "Starting up", done = function()
		return plr:GetAttribute("ClientBootReady") == true
	end },
}

-- The idle state, held from the end of the intro until the overlay leaves.
local IDLE_SPIN = 90 -- degrees/second
-- The flame is deliberately NOT animated: it sits on the wheel, and anything that moves or pulses it
-- reads as the logo coming apart rather than as fire. The wheel's spin carries that corner on its own.
local LOGO_SETTLE = 0.4 -- hold after the logo's final bounce before the idle takes over
local LETTER_BOB = 0.009 -- scale units, vertical
local LETTER_TILT = 1.5 -- degrees
local LETTER_WAVE_PERIOD = 2.6
-- The wave fades in over this instead of starting at full amplitude, so it grows out of the settling
-- bounce rather than snapping on top of it — a hard start is exactly what reads as a second animation.
local LETTER_WAVE_RAMP = 1.2

-- Backdrop drift. Overscan first so neither the drift nor the tilt can ever expose an edge: the
-- authored image is exactly full-screen and stretched, so any movement at 1.0 shows the void behind it.
-- A slow push-in is what actually sells depth; the drift alone reads as a sliding picture. ZOOM_MIN is
-- the floor the no-edge maths has to hold at, since that is the moment the image covers least.
local BACKDROP_ZOOM_MIN = 1.22
local BACKDROP_ZOOM_MAX = 1.4
local BACKDROP_ZOOM_PERIOD = 26
local BACKDROP_DRIFT = 0.06 -- scale units off centre
local BACKDROP_TILT = 2 -- degrees
-- Explicit bounds rather than a ± swing around the authored 0.8: that put the top of the cycle at
-- fully invisible. These are absolute, so the art can be re-authored without moving the range.
local BACKDROP_FADE_MIN = 0.5
local BACKDROP_FADE_MAX = 0.8
local BACKDROP_FADE_PERIOD = 30

-- The logo pops in letter by letter, so an uncached image reads as a MISSING letter rather than as a
-- slow one — and the wheel, which is the O of the wordmark, is on screen from the sequence's first
-- frame while the letters don't fly in for another two seconds. It therefore has the least time of
-- anything to arrive, which is how a cold join to a reserved server used to read "VERTAKE".
--
-- So the wait is on the asset actually landing (PreloadAsync's per-asset callback) and not on a
-- stopwatch. The logo goes in its own call rather than batched with the rest: the list is worked
-- through in order, so a slow backdrop queued ahead of the wheel IS the wheel arriving late.
local function logoArt(): { Instance }
	local art: { Instance } = {}
	for _, d in UI.Logo:GetDescendants() do
		if d:IsA("ImageLabel") and d.Image ~= "" then
			table.insert(art, d)
		end
	end
	return art
end

local function awaitArt(deadline: number)
	local art = logoArt()

	local rest: { Instance } = { sting }
	for _, d in UI:GetDescendants() do
		if (d:IsA("ImageLabel") or d:IsA("ImageButton")) and d.Image ~= "" and not d:IsDescendantOf(UI.Logo) then
			table.insert(rest, d)
		end
	end
	task.spawn(pcall, ContentProvider.PreloadAsync, ContentProvider, rest)

	local seen = 0
	task.spawn(function()
		pcall(ContentProvider.PreloadAsync, ContentProvider, art, function(id: string, status: Enum.AssetFetchStatus)
			seen += 1
			if status ~= Enum.AssetFetchStatus.Success then
				warn(`[Loading] logo art {id} came back {status.Name}; that piece of the wordmark will be missing`)
			end
		end)
	end)

	while seen < #art and os.clock() < deadline do
		task.wait(0.05)
	end
	if seen < #art then
		warn(`[Loading] starting the sequence with {#art - seen} logo image(s) still downloading`)
	end
end

-- Held here rather than by the boot script: what the sequence needs is renderable art and frames to
-- render it in, both of which only this side can see.
local function awaitCue()
	local deadline = os.clock() + CUE_LIMIT
	awaitArt(deadline)
	-- The world landing is the biggest hitch the client ever takes, and taking it under the logo is
	-- what made a fast join look worse than a slow one.
	while not game:IsLoaded() and os.clock() < deadline do
		task.wait(0.05)
	end
	local streak = 0
	while streak < SMOOTH_FRAMES and os.clock() < deadline do
		streak = if RunService.RenderStepped:Wait() <= SMOOTH_DT then streak + 1 else 0
	end
end

-- The boot script fades the whole overlay out; anything still writing text or transparency after that
-- would pull its label back to full opacity as the screen leaves.
local function leaving(node: Instance): boolean
	return node.Parent == nil or UI.Parent:GetAttribute("FadingOut") == true
end

-- Drawn from a shuffled bag rather than math.random each swap, so a short boot can't show you the
-- same tip twice while the pool still has twenty unseen ones in it. Tips only — the loading status is
-- LoadingText's job now, so neither line has to take turns with the other.
local function runTips()
	local label = UI:FindFirstChild("Tip")
	if not (label and label:IsA("TextLabel")) then
		return
	end
	local rest = label.TextTransparency
	local bag: { string } = {}
	local function draw(): string
		if #bag == 0 then
			bag = Tips.all()
			for i = #bag, 2, -1 do
				local j = math.random(i)
				bag[i], bag[j] = bag[j], bag[i]
			end
		end
		return table.remove(bag) :: string
	end

	label.Text = draw()
	task.spawn(function()
		while not leaving(label) do
			task.wait(TIP_SWAP)
			if leaving(label) then
				break
			end
			TweenService:Tween(label, TweenInfo.new(TIP_FADE), { TextTransparency = 1 })
			task.wait(TIP_FADE + 0.05)
			label.Text = draw()
			TweenService:Tween(label, TweenInfo.new(TIP_FADE), { TextTransparency = rest })
		end
	end)
end

-- The percentage readout. See PROGRESS_BANDS for the curve and why it is shaped that way. Started only
-- once the sequence has played out, and NOT during the cue's wait in front of it: a percentage on
-- screen before the logo is a number the player is asked to watch instead of the thing they came for.
local function runLoadingText()
	local label = UI:FindFirstChild("LoadingText")
	if not (label and label:IsA("TextLabel")) then
		return
	end
	local screen = UI.Parent
	local rest = label.TextTransparency
	label.TextTransparency = 1
	label.Visible = true
	TweenService:Tween(label, TweenInfo.new(TIP_FADE), { TextTransparency = rest })
	-- Starts wherever the boot already is: the first frame snaps to the floor of the furthest finished
	-- band, so a fast join opens at 55% rather than counting up from nothing it actually waited for.
	local shown = 0
	local conn
	conn = RunService.RenderStepped:Connect(function(dt)
		if leaving(label) then
			conn:Disconnect()
			return
		end
		-- The first unfinished band caps the number; every finished one is a floor it can't fall below.
		local floor, ceiling, rate, stage = 0, 100, nil, "Loading"
		for _, band in PROGRESS_BANDS do
			if not band.done() then
				ceiling, rate, stage = band.ceiling, band.rate, band.label
				break
			end
			floor = band.ceiling
		end
		shown = math.max(shown, floor)
		if rate then
			shown += (ceiling - shown) * math.min(1, dt * rate)
		else
			shown = math.min(100, shown + PROGRESS_FINISH_SPEED * dt)
		end
		-- A raiser with something real to say owns the line (MatchHost's arrival status, under the hold
		-- on a match server). The bands keep counting underneath, so clearing it returns the percentage.
		local status = screen:GetAttribute(Settle.STATUS_ATTR)
		if type(status) == "string" and status ~= "" then
			label.Text = status
			return
		end
		label.Text = `{stage} ({math.floor(shown)}%)`
	end)
end

-- The authored backdrop is one still full-screen image, and a still image behind a finished logo is
-- most of what makes a long hold read as a freeze. Runs from the first frame, not from the end of the
-- intro — the screen should never be motionless. Two sines whose periods share no small factor never
-- visibly repeat, which is what keeps a slow drift from reading as a loop.
local function runBackdrop()
	local bg = UI:FindFirstChild("Background")
	if not (bg and bg:IsA("ImageLabel")) then
		return
	end
	local t = 0
	local conn
	conn = RunService.RenderStepped:Connect(function(dt)
		if bg.Parent == nil or UI.Parent:GetAttribute("FadingOut") == true then
			conn:Disconnect()
			return
		end
		t += dt
		-- Zoom on its own period, so the push-in and the drift never line up into one obvious loop.
		local zoom = BACKDROP_ZOOM_MIN + (BACKDROP_ZOOM_MAX - BACKDROP_ZOOM_MIN)
			* (0.5 - 0.5 * math.cos(t * (2 * math.pi) / BACKDROP_ZOOM_PERIOD))
		bg.Size = UDim2.fromScale(zoom, zoom)
		bg.Position = UDim2.fromScale(
			0.5 + math.sin(t / 19 * 2 * math.pi) * BACKDROP_DRIFT,
			0.5 + math.sin(t / 23 * 2 * math.pi) * BACKDROP_DRIFT
		)
		bg.Rotation = math.sin(t / 31 * 2 * math.pi) * BACKDROP_TILT
		-- Owning ImageTransparency is only safe because of the guard above: the boot script's fadeOut
		-- tweens this same property, and it raises FadingOut BEFORE starting those tweens, so this
		-- disconnects and hands the property over rather than fighting the exit for it.
		--bg.ImageTransparency = BACKDROP_FADE_MIN + (BACKDROP_FADE_MAX - BACKDROP_FADE_MIN)
		--	* (0.5 - 0.5 * math.cos(t * (2 * math.pi) / BACKDROP_FADE_PERIOD))
	end)
end

-- The intro finishing is not the screen finishing: the boot script holds until the client is actually
-- dressed, which on a cold join is seconds more. A completed logo sitting perfectly still for all of
-- that reads as a hang, so the wheel keeps turning and the letters keep rolling until the overlay
-- leaves. Each letter's own Position/Rotation only — the Logo frame's Scale and Position, and every
-- letter's UIScale, are still owned by the springs the intro left settling, and two writers fight.
local function runIdle()
	local wheel = UI.Logo.Wheel

	-- Ordered by where each letter actually SITS, not by the Letters table (which is not in reading
	-- order), or the wave hops around the word instead of travelling across it. Position and Rotation
	-- only: UIScale is still owned by the springs the intro left settling on every letter.
	local letters = {}
	for _, letter in Letters do
		table.insert(letters, { obj = letter, base = letter.Position })
	end
	table.sort(letters, function(a, b)
		return a.base.X.Scale < b.base.X.Scale
	end)
	for index, entry in letters do
		entry.phase = (index - 1) / #letters * 2 * math.pi
	end

	local t = 0
	local conn
	conn = RunService.RenderStepped:Connect(function(dt)
		-- The boot script raises FadingOut before it starts the exit tweens, so this hands the two
		-- properties over rather than fighting the fade for them.
		if wheel.Parent == nil or UI.Parent:GetAttribute("FadingOut") == true then
			conn:Disconnect()
			return
		end
		t += dt
		wheel.Rotation = (wheel.Rotation - IDLE_SPIN * dt) % 360
		local ramp = math.min(1, t / LETTER_WAVE_RAMP)
		for _, entry in letters do
			local wave = math.sin(t * (2 * math.pi) / LETTER_WAVE_PERIOD - entry.phase) * ramp
			local base = entry.base
			entry.obj.Position = UDim2.new(base.X.Scale, base.X.Offset,
				base.Y.Scale + wave * LETTER_BOB, base.Y.Offset)
			entry.obj.Rotation = wave * LETTER_TILT
		end
	end)
end

-- The pose the sequence opens on, taken on the first frame and not on the cue: the art is authored as
-- the FINISHED logo, and the cue can be seconds away — long enough to show the player the ending first.
local function primeLogo()
	UI.Logo.Visible = false
	spr.stop(UI.Logo.Wheel.UIScale,"Scale")
	UI.Logo.Wheel.Position = UDim2.fromScale(1.3,0.468)
	UI.Logo.Flame.Position = UDim2.fromScale(1.3,0.44)
	UI.Logo.Wheel.UIScale.Scale = 1
	UI.Logo.Flame.ImageTransparency = 0

	UI.Logo.Based.Size = UDim2.fromScale(0,0.117)
	UI.Logo.Based.Visible = true

	for _, v in UI.Logo:GetChildren() do
		if v:FindFirstChild("UIGradient") then
			v.UIGradient.Enabled = false
		end
	end
end

local function RunLoadingScreen()
	UI.Logo.Visible = true

	sting:Play()
	TweenService:TweenBounce(UI.Logo.Based,{
		Size = UDim2.fromScale(0.251,0.117)
	})
	
	task.wait(1.5)
	
	--task.wait(.15)
	
	--[[TweenService:TweenBounce(UI.Logo.Wheel.UIScale, {
		Scale = 1
	})
	
	task.wait(.1)
	
	TweenService:Tween(UI.Logo.Flame,TweenInfo.new(.25),{
		ImageTransparency = 0
	})
	
	task.wait(.5)]]
	
	local duration = 2
	local spins = 5
	local t = 0
	local wheelSpin

	wheelSpin = RunService.RenderStepped:Connect(function(dt)
		t += dt
		local progress = math.min(t / duration, 1)
		local eased = 1 - (1 - progress) ^ 3  -- ease out cubic, tweak the exponent for more/less slowdown

		UI.Logo.Wheel.Rotation = -(spins * 360) * eased

		if progress >= 1 then
			UI.Logo.Wheel.Rotation = 0
			wheelSpin:Disconnect()
		end
	end)
	
	TweenService:Tween(UI.Logo.Wheel,TweenInfo.new(2),{
		Position = UDim2.fromScale(0.322,0.468)
	})
	TweenService:Tween(UI.Logo.Flame,TweenInfo.new(2),{
		Position = UDim2.fromScale(0.322,0.44)
	})
	
	task.wait(.8)
	
	TweenService:Tween(UI.Logo.Based,TweenInfo.new(.375),{
		Size = UDim2.fromScale(0.251,0);
		ImageTransparency = 1;
	})
	
	for index, letter in Letters do
		local startPos  = UI.Logo.Wheel.Position
		
		letter.Position = startPos
		letter.ImageTransparency = 1
		letter.Visible = true
		spr.stop(letter.UIScale,"Scale")
		
		letter.UIScale.Scale = 0
		local targetPos = UI.OriginalLogoPositions[letter.Name].Position
		-- Off our own screen, not off PlayerGui.Loading: the sequence can now still be in flight when the
		-- boot script gives up and destroys it, and a name lookup through PlayerGui at that moment throws
		-- — taking IntroDone with it, which is the one thing the rest of the boot is waiting on.
		local screenSize = (UI.Parent :: ScreenGui).AbsoluteSize
		local startX  = startPos.X.Scale  * screenSize.X
		local startY  = startPos.Y.Scale  * screenSize.Y
		local targetX = targetPos.X.Scale * screenSize.X
		local targetY = targetPos.Y.Scale * screenSize.Y
		local gravity = math.random(600, 850)
		local flightTime = .3
		local velX = (targetX - startX) / flightTime
		local velY = (targetY - startY - 0.5 * gravity * flightTime * flightTime) / flightTime
		local spinDir = math.random(0, 1) == 0 and 1 or -1
		local spins = 2
		local rotVel = spinDir * (spins * 360) / flightTime
		local t = 0
		
		local conn
		conn = RunService.RenderStepped:Connect(function(dt)
			t += dt
			local x = startX + velX * t
			local y = startY + velY * t + 0.5 * gravity * t * t
			letter.Rotation = rotVel * t
			letter.Position = UDim2.fromScale(x / screenSize.X, y / screenSize.Y)
			
			if t >= flightTime then
				letter.Rotation = 0
				letter.Position = targetPos
				conn:Disconnect()
			end
		end)
		
		TweenService:TweenBounce(letter.UIScale, {
			Scale = 1
		})
		TweenService:Tween(letter,TweenInfo.new(.35),{
			ImageTransparency = 0
		})

		task.wait(.1)
	end
	
	task.wait(.5)
	
	for _, v in UI.Logo:GetChildren() do
		if v:FindFirstChild("UIGradient") then
			v.UIGradient.Enabled = true
		end
	end
	
	TweenService:TweenBounce(UI.Logo.UIScale, {
		Scale = 1.25
	})
	TweenService:TweenBounce(UI.Logo, {
		Position = UDim2.fromScale(0.5,0.525)
	})

	-- Just long enough for the bounce above to be clearly under way, NOT long enough to be a pause: the
	-- idle wave starts the moment this returns, and the two overlapping is what makes the handover
	-- invisible. This used to be a flat 2s, which read as the screen freezing right after the payoff.
	task.wait(LOGO_SETTLE)
end

-- The same label as runLoadingText, driven by a sentence the raiser writes instead of by the boot
-- bands. A re-raise is waiting on a teleport, which reports where it is in words ("Finding a
-- server…") and has no percentage to show — a made-up one would be describing nothing.
local function runStatusText()
	local label = UI:FindFirstChild("LoadingText")
	if not (label and label:IsA("TextLabel")) then
		return
	end
	local screen = UI.Parent
	local function apply()
		local text = screen:GetAttribute(Settle.STATUS_ATTR)
		label.Text = if type(text) == "string" then text else "Loading\226\128\166"
	end
	apply()
	label.Visible = true
	screen:GetAttributeChangedSignal(Settle.STATUS_ATTR):Connect(function()
		if not leaving(label) then
			apply()
		end
	end)
end

-- Authored visible, so it has to come down before the first frame renders or the percentage flashes
-- over the intro for the whole logo sequence. runLoadingText brings it back when the wait really starts.
local loadingText = UI:FindFirstChild("LoadingText")
if loadingText and loadingText:IsA("GuiObject") then
	loadingText.Visible = false
end

-- EVERY STAGE BELOW IS DECORATION; THE TWO ATTRIBUTES AT THE BOTTOM ARE NOT. They are what the boot
-- script and ClientInit wait on, and a stage that throws used to take them with it — turning a missing
-- authored child into a full-length give-up on a screen the player could not leave. So each stage is
-- run through here: a broken one costs its own animation and nothing else.
local function stage(name: string, fn: (() -> ()))
	local ok, err = pcall(fn)
	if not ok then
		warn(`[Loading] boot-screen stage {name} errored; carrying on without it: {err}`)
	end
end

stage("backdrop", runBackdrop)
stage("tips", runTips)

-- Set while the sequence is actually playing. The boot script reads it so its give-up can't land
-- mid-flight and cut the one animation this screen exists for.
local PLAYING_ATTR = "IntroPlaying"
-- On the PLAYER, not the screen: ClientInit holds its preload storm until this is up, and by then the
-- screen it would have read is on its way to being destroyed.
local INTRO_DONE_ATTR = "BootIntroDone"

if UI.Parent:GetAttribute(Settle.SKIP_ATTR) == true then
	-- Raised a second time, over a teleport rather than a join. The letters have already flown in for
	-- this player once and the sting is a boot sting — replaying either on every match launch turns the
	-- game's opening beat into a transition noise. Straight to the settled pose, keep the idle motion.
	stage("settle", function()
		Settle.apply(UI)
	end)
	stage("idle", runIdle)
	stage("status", runStatusText)
else
	stage("prime", primeLogo)
	stage("cue", awaitCue)
	UI.Parent:SetAttribute(PLAYING_ATTR, true)
	-- The sequence is a per-frame gravity sim over authored images, and it runs while the screen it
	-- draws into can be destroyed under it. PLAYING_ATTR is lowered on the way out whichever way it
	-- ends: the boot script holds its give-up while that flag is up, so leaving it raised on a throw
	-- would buy the failure an extra grace period it has not earned.
	local ok, err = pcall(RunLoadingScreen)
	UI.Parent:SetAttribute(PLAYING_ATTR, false)
	if not ok then
		warn("[Loading] the logo sequence errored; settling it and carrying on: " .. tostring(err))
		stage("settle", function()
			Settle.apply(UI)
		end)
	end
	stage("idle", runIdle)
	stage("progress", runLoadingText)
end

plr:SetAttribute(INTRO_DONE_ATTR, true)

-- Tell the ReplicatedFirst boot script the sequence has played out. Without this it holds only on
-- game.Loaded + leaderstats, and a cached load satisfies both in about two seconds -- which cut the
-- logo off somewhere around the letters flying in.
--
-- This is the END of the animation, NOT the end of the screen: the boot script goes on holding until
-- the client is actually dressed, and this frame has to stay opaque for all of it. Fading the
-- background here (a 5s tween that used to start on this line) uncovered the live game underneath and
-- left the logo hanging over it. The overlay's exit belongs to ONE owner -- the boot script's fadeOut,
-- which takes this frame with it.
UI.Parent:SetAttribute("IntroDone", true)