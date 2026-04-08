return {
	Name = "x10Luck";
	Aliases = {"x10l"};
	Description = "Give everyone 10x luck for X minutes.";
	Group = "DefaultAdmin";
	Args = {
		{
			Type = "number";
			Name = "Duration";
			Description = "The number in minutes the luck will last.";
		},
	};
}