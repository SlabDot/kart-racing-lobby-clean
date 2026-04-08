local WorkspaceAuditService = {}

local Workspace = game:GetService("Workspace")

local SCRIPT_CLASSES = {
	Script = true;
	LocalScript = true;
	ModuleScript = true;
}

local SUSPICIOUS_NAME_PATTERNS = {
	"troll";
	"admin";
	"owner";
	"virus";
	"purchase";
	"product";
	"prompt";
}

local function IsScript(instance)
	return SCRIPT_CLASSES[instance.ClassName] == true
end

local function IsSuspiciousName(name)
	local loweredName = string.lower(name)

	for _, pattern in ipairs(SUSPICIOUS_NAME_PATTERNS) do
		if string.find(loweredName, pattern, 1, true) then
			return true
		end
	end

	return false
end

local function CollectNearbyScripts(instance)
	local results = {}
	local parent = instance.Parent
	if not parent then return results end

	for _, child in ipairs(parent:GetChildren()) do
		if child ~= instance and IsScript(child) then
			table.insert(results, child:GetFullName())
		end
	end

	return results
end

function WorkspaceAuditService.Scan()
	local report = {
		Scripts = {};
		ProximityPrompts = {};
		Suspicious = {};
	}

	for _, descendant in ipairs(Workspace:GetDescendants()) do
		if IsScript(descendant) then
			local entry = {
				Path = descendant:GetFullName();
				ClassName = descendant.ClassName;
			}

			table.insert(report.Scripts, entry)

			if IsSuspiciousName(descendant.Name) then
				table.insert(report.Suspicious, entry)
			end
		elseif descendant:IsA("ProximityPrompt") then
			local entry = {
				Path = descendant:GetFullName();
				ActionText = descendant.ActionText;
				ObjectText = descendant.ObjectText;
				Enabled = descendant.Enabled;
				NearbyScripts = CollectNearbyScripts(descendant);
			}

			table.insert(report.ProximityPrompts, entry)

			if IsSuspiciousName(descendant.Name)
				or IsSuspiciousName(descendant.ActionText)
				or IsSuspiciousName(descendant.ObjectText)
			then
				table.insert(report.Suspicious, entry)
			end
		end
	end

	return report
end

function WorkspaceAuditService.PrintReport()
	local report = WorkspaceAuditService.Scan()

	print("=== Workspace Audit: Scripts ===")
	for _, entry in ipairs(report.Scripts) do
		print(entry.ClassName, entry.Path)
	end

	print("=== Workspace Audit: ProximityPrompts ===")
	for _, entry in ipairs(report.ProximityPrompts) do
		print(entry.Path, "ActionText=" .. tostring(entry.ActionText), "ObjectText=" .. tostring(entry.ObjectText), "Enabled=" .. tostring(entry.Enabled))
		for _, scriptPath in ipairs(entry.NearbyScripts) do
			print("NearbyScript", scriptPath)
		end
	end

	print("=== Workspace Audit: Suspicious ===")
	for _, entry in ipairs(report.Suspicious) do
		print(entry.Path)
	end

	return report
end

return WorkspaceAuditService
