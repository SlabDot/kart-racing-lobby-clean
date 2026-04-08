local ADMINS = {
	[3698040927] = true, -- Roblox player userid,
	[3296469635] = true,
	
	[4938536034] = true,
	
	[2316493069] = true, --RacusDev
	[2906296064] = true, --6v6v7v7
}

return function(registry)
	registry:RegisterHook("BeforeRun", function(context)
		if context.Group == "DefaultAdmin" and not ADMINS[context.Executor.UserId] then
			return "You don't have permission to run this command"
		end
	end)
end
