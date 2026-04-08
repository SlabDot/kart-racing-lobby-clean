return {
	Name = "Announce";
	Aliases = {"anc"};
	Description = "Server message.";
	Group = "DefaultAdmin";
	Args = {
		{
			Type = "string";
			Name = "text";
			Description = "Text to be shown.";
		},
	};
}