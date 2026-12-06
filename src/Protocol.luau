--!native
return {
	Tag = "TempoEntity",
	RemotesName = "TempoRemotes",
	ShardAttribute = "TempoShard",
	ReadyAttribute = "TempoReady",
	Attributes = {
		Id = "TempoId",
		Owner = "TempoOwner",
		Full = "TempoFull",
		Direct = "TempoDirect",
		Locked = "TempoLocked",
	},
	Topics = {
		Init = "Init",
		Add = "Add",
		Remove = "Remove",
		Owner = "Owner",
		Teleport = "Teleport",
		Pause = "Pause",
		Viewers = "Viewers",
		Resync = "Resync",
		Offset = "Offset",
		Bind = "Bind",
		Unbind = "Unbind",
	},
}
