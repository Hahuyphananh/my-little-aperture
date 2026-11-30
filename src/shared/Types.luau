--!strict
-- Shared type definitions for My Little Aperture.
--
-- Every type here describes *plain serialisable data*. Nothing in this module may
-- reference an Instance, Vector3, CFrame or any other engine value: the same shapes
-- are written to DataStore, pushed over remotes, and consumed by the client UI.
--
-- The canonical persistence shape is `Profile`. Anything sent to the client is a
-- reduced projection of it (see `ProfileView`), never the raw record.

-- ---------------------------------------------------------------------------
-- Aperture vocabulary
-- ---------------------------------------------------------------------------

-- Eight cultivation ranks. The order is meaningful: index 1 is the lowest.
export type ApertureRank =
	"Mortal"
	| "QiCondensation"
	| "FoundationEstablishment"
	| "CoreFormation"
	| "NascentSoul"
	| "SoulTransformation"
	| "VoidRefinement"
	| "ImmortalAscension"

-- A Blessed Land grade. `Unformed` is the placeholder a player holds until the
-- generation phase assigns a real grade; it is deliberately not a power grade.
export type BlessedLandGrade = "Unformed" | "Mortal" | "Earth" | "Heaven" | "Mystic" | "Immortal"

-- ---------------------------------------------------------------------------
-- Aperture sub-records
-- ---------------------------------------------------------------------------

-- Elemental composition is a sparse weight map, e.g. { Fire = 0.6, Wood = 0.4 }.
-- Weights are normalised to 1 by the future generation phase; the foundation only
-- stores and validates them.
export type ElementalComposition = { [string]: number }

export type Region = {
	Id: string,
	Name: string,
	Capacity: number,
	TerrainTheme: string?,
}

export type ResourcePoint = {
	Id: string,
	RegionId: string,
	ResourceId: string,
	Quantity: number,
	Capacity: number,
}

export type PopulationGroup = {
	Id: string,
	SpeciesId: string,
	Count: number,
	RegionId: string?,
}

export type Creature = {
	Id: string,
	SpeciesId: string,
	Name: string,
	Stage: number,
	RegionId: string?,
}

export type WorldEvent = {
	Id: string,
	Kind: string,
	Message: string,
	At: number,
}

export type Aperture = {
	Rank: ApertureRank,
	Grade: BlessedLandGrade,
	Capacity: number,
	UsedCapacity: number,
	ElementalComposition: ElementalComposition,
	InnateCharacteristic: string?,
	Regions: { Region },
	ResourcePoints: { ResourcePoint },
	Population: { PopulationGroup },
	Creatures: { Creature },
	WorldHistory: { WorldEvent },
}

-- ---------------------------------------------------------------------------
-- Profile sub-records
-- ---------------------------------------------------------------------------

export type PlayerInfo = {
	UserId: number,
	DisplayName: string,
	CreatedAt: number,
	LastSeenAt: number,
	SessionCount: number,
}

export type Currency = {
	SpiritStones: number,
}

export type Progression = {
	Level: number,
	Experience: number,
	TotalExperience: number,
	RankUpCount: number,
}

export type ActiveQuest = {
	Id: string,
	Progress: number,
	StartedAt: number,
}

export type Quests = {
	Active: { [string]: ActiveQuest },
	Completed: { [string]: number },
}

export type InventoryItem = {
	Id: string,
	Quantity: number,
}

export type Inventory = {
	Items: { [string]: InventoryItem },
	Capacity: number,
}

export type Achievements = {
	Unlocked: { [string]: number },
}

export type Statistics = {
	PlayTimeSeconds: number,
	SessionCount: number,
	CurrencyEarned: number,
	CurrencySpent: number,
	WorldDaysElapsed: number,
}

-- The persisted record. `DataVersion` is the migration key and must be the first
-- field a migration inspects.
export type Profile = {
	DataVersion: number,
	Player: PlayerInfo,
	Currency: Currency,
	Progression: Progression,
	Aperture: Aperture,
	Quests: Quests,
	Inventory: Inventory,
	Achievements: Achievements,
	Statistics: Statistics,
}

-- On-disk envelope. The lock lives beside the data so a single UpdateAsync can
-- atomically check ownership and write, which is the only way to avoid a stale
-- server overwriting newer progress.
export type SessionLock = {
	owner: string,
	at: number,
}

export type StoredRecord = {
	data: Profile?,
	lock: SessionLock?,
}

-- ---------------------------------------------------------------------------
-- Network contract
-- ---------------------------------------------------------------------------

-- A reduced, client-safe projection. It carries no ownership decisions and no
-- values the client is allowed to mutate.
export type ProfileView = {
	ViewVersion: number,
	Player: {
		UserId: number,
		DisplayName: string,
	},
	Currency: Currency,
	Progression: Progression,
	Aperture: {
		Rank: ApertureRank,
		Grade: BlessedLandGrade,
		Capacity: number,
		UsedCapacity: number,
		IsGenerated: boolean,
		RegionCount: number,
		ResourcePointCount: number,
		CreatureCount: number,
		PopulationTotal: number,
	},
	Statistics: {
		PlayTimeSeconds: number,
		SessionCount: number,
	},
}

-- Every remote replies with this envelope so the client has one error path.
export type Result<T> = {
	ok: boolean,
	code: string?,
	message: string?,
	data: T?,
}

return nil
