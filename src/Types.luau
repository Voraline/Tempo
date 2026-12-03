--!native
export type Config = {
	WorkerCount: number,
	TickRate: number,
	NearDistance: number,
	FarDistance: number,
	LeaveMargin: number,
	FarStride: number,
	PositionEpsilon: number,
	RotationEpsilon: number,
	MinBuffer: number,
	MaxBuffer: number,
	SnapshotCapacity: number,
	HistorySeconds: number,
	HistoryCapacity: number,
	ReportTolerance: number,
	ReportSpeedFactor: number,
	ReportTimeout: number,
	ClockInterval: number,
	TrackCharacters: boolean,
	Broadcast: boolean,
	WorldOriginX: number,
	WorldOriginY: number,
	WorldOriginZ: number,
	WorldRadius: number,
}

export type Options = {
	Owner: Player?,
	Full: boolean?,
	Lock: boolean?,
	Direct: boolean?,
	Paused: boolean?,
}

export type Handle = {
	Id: number,
	Shard: number,
	Instance: BasePart,
	Owner: Player?,
	Full: boolean,
	Locked: boolean,
	Destroyed: boolean,
	Connection: RBXScriptConnection?,
	Destroy: (self: Handle) -> (),
	SetOwner: (self: Handle, Owner: Player?) -> (),
	Teleport: (self: Handle, Target: CFrame) -> (),
	Pause: (self: Handle) -> (),
	Resume: (self: Handle) -> (),
	GetCFrame: (self: Handle) -> CFrame,
	GetCFrameAt: (self: Handle, Time: number) -> CFrame?,
}

export type Target = Handle | BasePart | number

return nil
