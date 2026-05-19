-- DataUtil (ModuleScript in ServerScriptService)
-- Retry-safe DataStore helpers and BindToClose utility.
-- SERVER ONLY — do not require from LocalScripts.

local DataUtil = {}

local MAX_RETRIES = 3
local RETRY_DELAY = 1  -- seconds between retries

-- GetAsync with retry
-- Returns result, didSucceed
-- On success: value, true  (value may be nil for new keys)
-- On failure: nil, false
function DataUtil.safeGet(store, key)
	for i = 1, MAX_RETRIES do
		local ok, result = pcall(function()
			return store:GetAsync(key)
		end)
		if ok then return result, true end
		warn("[DataUtil] GetAsync failed for key", key, "attempt", i, "of", MAX_RETRIES)
		if i < MAX_RETRIES then task.wait(RETRY_DELAY) end
	end
	return nil, false
end

-- SetAsync with retry
function DataUtil.safeSet(store, key, value)
	for i = 1, MAX_RETRIES do
		local ok, err = pcall(function()
			store:SetAsync(key, value)
		end)
		if ok then return true end
		warn("[DataUtil] SetAsync failed for key", key, "attempt", i, "of", MAX_RETRIES, "-", err)
		if i < MAX_RETRIES then task.wait(RETRY_DELAY) end
	end
	return false
end

-- UpdateAsync with retry (atomic read-modify-write)
function DataUtil.safeUpdate(store, key, transform)
	for i = 1, MAX_RETRIES do
		local ok, err = pcall(function()
			store:UpdateAsync(key, transform)
		end)
		if ok then return true end
		warn("[DataUtil] UpdateAsync failed for key", key, "attempt", i, "of", MAX_RETRIES, "-", err)
		if i < MAX_RETRIES then task.wait(RETRY_DELAY) end
	end
	return false
end

-- Run saveFn(player) for every online player and wait for all to finish.
-- Call this inside game:BindToClose() to flush saves before shutdown.
function DataUtil.flushAll(players, saveFn)
	local pending = 0
	local done    = Instance.new("BindableEvent")

	for _, player in ipairs(players) do
		pending += 1
		task.spawn(function()
			local ok, err = pcall(saveFn, player)
			if not ok then warn("[DataUtil] flushAll error for", player.Name, "-", err) end
			pending -= 1
			if pending == 0 then done:Fire() end
		end)
	end

	if pending > 0 then
		-- Wait up to 25 seconds for all saves to complete
		local timeout = task.delay(25, function() done:Fire() end)
		done.Event:Wait()
		task.cancel(timeout)
	end

	done:Destroy()
end

return DataUtil
