return {
	Name = "MoneyRain";
	Aliases = {"mr"};
	Description = "Makes it rain money.";
	Group = "DefaultAdmin";
	Args = {
		{
			Type = "number";
			Name = "Duration";
			Description = "The number in seconds the rain will last.";
		},
	};
}