--!strict
--!optimize 2
--!native

-- Plink ECS v0.1
local Plink = {}

local _unpack = table.unpack
local _floor = math.floor
-- ============================================================
-- Public types
-- ============================================================
export type Entity = number
export type ComponentId = number

export type OnAddCallback = (entity: Entity, value: unknown) -> ()
export type OnChangeCallback = (entity: Entity, newValue: unknown, oldValue: unknown) -> ()
export type OnRemoveCallback = (entity: Entity, oldValue: unknown) -> ()

export type World = {
	--- Register a new component type. Returns a plain integer ID.
	--- Optional name is stored for debugging only.
	component: (self: World, name: string?) -> ComponentId,
	--- Allocate a new entity with no components.
	entity: (self: World) -> Entity,
	--- Allocate an entity and attach the given components atomically.
	--- components = { [ComponentId] = value, ... }.
	spawn: (self: World, components: { [ComponentId]: unknown }) -> Entity,
	--- Destroy an entity and remove all its components. Fires onRemove hooks.
	destroy: (self: World, entity: Entity) -> (),
	--- Remove all components from an entity without destroying it.
	clear: (self: World, entity: Entity) -> (),
	--- Return true if the entity is alive.
	alive: (self: World, entity: Entity) -> boolean,
	--- Set a component value.
	--- If the component is new on this entity: structural change, fires onAdd.
	--- If it already exists: value-only update, fires onChange.
	--- Passing nil is equivalent to world:remove.
	set: (self: World, entity: Entity, compId: ComponentId, value: unknown) -> (),
	--- Same as set but suppresses all hook calls.
	--- Structural changes still pass so queries remain correct.
	setSilent: (self: World, entity: Entity, compId: ComponentId, value: unknown) -> (),
	--- Single-slot patch: computes new value from old without repeated decode/get and guarantees one update event
	patch: (self: World, entity: Entity, compId: ComponentId, fn: (unknown) -> unknown) -> (),
	--- Remove a component from an entity. Fires onRemove hook.
	remove: (self: World, entity: Entity, compId: ComponentId) -> (),
	--- Read a component value. Returns nil if entity is dead or lacks the component.
	get: (self: World, entity: Entity, compId: ComponentId) -> unknown,
	--- Returns all components attached to an entity as a map.
	--- If the entity is invalid or no longer matches its internal slot handle, returns an empty table.
	getAll: (self: World, entity: Entity) -> { [ComponentId]: unknown },
	--- Return true if the entity has the given component.
	has: (self: World, entity: Entity, compId: ComponentId) -> boolean,
	--- Return true if the entity has ANY of the given components.
	hasAny: (self: World, entity: Entity, ...ComponentId) -> boolean,
	--- Return true if the entity has ALL specified components.
	hasAll: (self: World, entity: Entity, ...ComponentId) -> boolean,
	--- Return the number of entities that currently have compId.
	count: (self: World, compId: ComponentId) -> number,
	--- Iterate all entities with compId without a query object.
	--- Mutation-safe for the current entity; structural mutations to OTHER
	--- entities during func are NOT deferred (raw storage walk).
	each: (self: World, compId: ComponentId, fn: OnAddCallback) -> (),
	--- Reconcile all deferred query membership changes.
	--- Call this explicitly between system phases and not in loops.
	sync: (self: World) -> (),
	--- Build a maintained deferred query on one or more components.
	query: (self: World, ...ComponentId) -> Query,
	--- Build a pending-set observer on one or more components.
	observer: (self: World, ...ComponentId) -> Observer,
	--- Build an immutable point-in-time snapshot on one or more components.
	snapshot: (self: World, ...ComponentId) -> Snapshot,
	--- Allocate epoch tracking for components used with world:changed.
	trackChanges: (self: World, ...ComponentId) -> (),
	--- Return true if entity's tracked component was written during the current epoch.
	changed: (self: World, entity: Entity, compId: ComponentId) -> boolean,
	--- Run a hook on every entities with zero components.
	orphans: (self: World, fn: (entity: Entity) -> ()) -> (),
	--- Register a hook fired synchronously when compId is ADDED to an entity.
	onAdd: (self: World, compId: ComponentId, fn: OnAddCallback) -> (),
	--- Register a hook fired synchronously when compId VALUE changes on an entity.
	onChange: (self: World, compId: ComponentId, fn: OnChangeCallback) -> (),
	--- Register a hook fired synchronously when compId is REMOVED from an entity.
	onRemove: (self: World, compId: ComponentId, fn: OnRemoveCallback) -> (),
}

export type Snapshot = {
	--- Filter out entities that have any of the given components.
	--- Rebuilds the snapshot in-place and returns self for chaining.
	without: (self: Snapshot, ...ComponentId) -> Snapshot,
	--- Return the number of entities in this snapshot.
	size: (self: Snapshot) -> number,
	--- Call fn(entity, v1, v2, ...) for every entity in the snapshot.
	each: (self: Snapshot, fn: (...unknown) -> ()) -> (),
	--- Return a stateless iterator: for entity, v1, v2, ... in snap:iter() do
	iter: (self: Snapshot) -> () -> ...any,
}

export type Query = {
	--- Exclude entities that have any of the given components from results.
	--- Rebuilds membership immediately and returns self for chaining.
	without: (self: Query, ...ComponentId) -> Query,
	--- Return the number of entities currently matching this query.
	size: (self: Query) -> number,
	--- Call fn(entity, v1, v2, ...) for every matching entity.
	--- Query membership reflects the last world:sync().
	each: (self: Query, fn: (...unknown) -> ()) -> (),
	--- Return a stateless iterator: for entity, v1, v2, ... in q:iter() do
	--- Query membership reflects the last world:sync().
	iter: (self: Query) -> () -> ...any,
	--- Capture a point-in-time immutable snapshot of current query results.
	snapshot: (self: Query) -> Snapshot,
	--- Deregister this query from the world. Must be called when done.
	--- After release, each/iter return nothing and size returns 0.
	release: (self: Query) -> (),
}

export type Observer = {
	--- Call fn(entity, v1, v2, ...) for each entity that changed since last drain.
	--- Drains the pending set: entities are not re-reported until they change again.
	each: (self: Observer, fn: (...unknown) -> ()) -> (),
	--- Return a stateless iterator over changed entities, draining as it goes.
	--- Entities visited before the iterator is exhausted are not re-reported.
	iter: (self: Observer) -> () -> ...any,
	--- Discard all pending change records without visiting them.
	clear: (self: Observer) -> (),
	--- Return the number of entities pending in this observer.
	size: (self: Observer) -> number,
	--- Deregister this observer and remove all its hooks.
	--- Must be called when done to avoid hook accumulation.
	release: (self: Observer) -> (),
}

-- ============================================================
-- Internal types
-- ============================================================
type Slot = number
type Generation = number

type Storage = {
	slots: { Slot },
	slotIndex: { [Slot]: number },
	values: { [Slot]: unknown },
	pending: { [Slot]: true }?,
	pendingCount: number,
	versions: { [Slot]: number }?,
}
type StorageMap = { [ComponentId]: Storage }
type ComponentIdList = { ComponentId }
type ComponentIdMap = { [Slot]: ComponentIdList }
type SlotList = { Slot }
type SlotIndex = { [Slot]: number }
type HandleMap = { [Slot]: Entity }
type ValueTable = { [Slot]: unknown }
type ValueTableList = { ValueTable }
type StorageList = { Storage }

type HookEntry = {
	onAdd: { OnAddCallback },
	onChange: { OnChangeCallback },
	onRemove: { OnRemoveCallback },
}
type HookMap = { [ComponentId]: HookEntry }
type HookRef<T> = {
	arr: { T },
	fn: T,
}

type SnapshotInternal = {
	_worldHandles: HandleMap,
	_worldStorages: StorageMap,
	_reqStorages: StorageList,
	_reqCount: number,
	_exclIds: ComponentIdList,
	_exclCount: number,
	_handles: { Entity },
	_columns: { ValueTable },
	_rebuild: (self: SnapshotInternal) -> (),
} & Snapshot

type QueryInternal = {
	_reqIds: ComponentIdList,
	_exclIds: ComponentIdList,
	_reqCount: number,
	_exclCount: number,
	_reqValues: ValueTableList,
	_reqStorages: StorageList,
	_handles: HandleMap,
	_storages: StorageMap,
	_worldQueries: { any },
	_slots: SlotList,
	_slotIndex: SlotIndex,
	_released: boolean,
} & Query

type ObserverInternal = {
	_reqIds: ComponentIdList,
	_reqCount: number,
	_reqValues: ValueTableList,
	_handles: HandleMap,
	_pending: SlotList,
	_pendingIndex: SlotIndex,
	_addRefs: { HookRef<OnAddCallback> },
	_changeRefs: { HookRef<OnChangeCallback> },
	_removeRefs: { HookRef<OnRemoveCallback> },
	_released: boolean,
} & Observer

-- ============================================================
-- Encoding
-- ============================================================
local ENTITY_STRIDE = 67108864
local INV_STRIDE = 1 / ENTITY_STRIDE

local function encodeEntity(slot: Slot, generation: Generation): Entity
	return generation * ENTITY_STRIDE + slot
end

local function decodeSlot(entity: Entity): Slot
	if entity < ENTITY_STRIDE then
		return entity
	end
	local gen = _floor(entity * INV_STRIDE)
	return entity - gen * ENTITY_STRIDE
end

-- ============================================================
-- Helpers
-- ============================================================
local function makeHookEntry(): HookEntry
	return { onAdd = {}, onChange = {}, onRemove = {} }
end

local function makeStorage(): Storage
	return { slots = {}, slotIndex = {}, values = {}, pendingCount = 0 }
end

--- Creates storage for compId if it does not yet exist
local function getStorage(storages: StorageMap, compId: ComponentId): Storage
	local s = storages[compId]
	if s == nil then
		s = makeStorage()
		storages[compId] = s
	end
	return s
end

--- Schedules a slot for query-membership re-evaluation on the next world:sync()
local function markDirty(dirtySlots: { [Slot]: boolean }, dirtyList: SlotList, slot: Slot)
	if not dirtySlots[slot] then
		dirtySlots[slot] = true
		dirtyList[#dirtyList + 1] = slot
	end
end

--- Writes a component onto a slot. Returns true (structural add) or false (value update).
--- Used by world:spawn only; world:set inlines this logic for possible hot-path.
local function addComponentToSlot(
	storages: StorageMap,
	componentIds: ComponentIdMap,
	slot: Slot,
	compId: ComponentId,
	value: unknown,
	epoch: number
): boolean
	local storage = getStorage(storages, compId)
	local pending = storage.pending :: { [Slot]: true }
	local isPending = pending ~= nil and pending[slot] == true
	local versions = storage.versions

	if storage.values[slot] ~= nil and not isPending then -- Usual update
		storage.values[slot] = value
		if versions ~= nil then
			versions[slot] = epoch
		end
		return false
	end

	-- Add path (new or re-add after pending removal)
	if isPending then
		pending[slot] = nil -- Cancel pending removal
		storage.pendingCount -= 1
	end
	storage.values[slot] = value
	if versions ~= nil then
		versions[slot] = epoch
	end

	-- Extend the sparse set on new slot
	if not isPending then
		local n = #storage.slots + 1
		storage.slots[n] = slot
		storage.slotIndex[slot] = n
	end
	local ids = componentIds[slot]
	ids[#ids + 1] = compId
	return true
end

local function buildReqValues(storages: StorageMap, reqIds: ComponentIdList, reqCount: number): ValueTableList
	local rv = table.create(reqCount) :: ValueTableList
	for i = 1, reqCount do
		rv[i] = getStorage(storages, reqIds[i]).values
	end
	return rv
end

local function buildReqStorages(storages: StorageMap, reqIds: ComponentIdList, reqCount: number): StorageList
	local rs = table.create(reqCount) :: StorageList
	for i = 1, reqCount do
		rs[i] = getStorage(storages, reqIds[i])
	end
	return rs
end

local function copyNumArray(src: ComponentIdList): ComponentIdList
	local n = #src
	local dst = table.create(n) :: ComponentIdList
	for i = 1, n do
		dst[i] = src[i]
	end
	return dst
end

-- ============================================================
-- Query slot management
-- ============================================================
local function queryAddSlot(qSlots: SlotList, qSlotIndex: SlotIndex, slot: Slot)
	if qSlotIndex[slot] ~= nil then
		return
	end
	local n = #qSlots + 1
	qSlots[n] = slot
	qSlotIndex[slot] = n
end

local function queryDropSlot(qSlots: SlotList, qSlotIndex: SlotIndex, slot: Slot)
	local idx = qSlotIndex[slot]
	if idx == nil then
		return
	end
	local last = #qSlots
	if idx ~= last then
		local moved = qSlots[last]
		qSlots[idx] = moved
		qSlotIndex[moved] = idx
	end
	qSlots[last] = nil
	qSlotIndex[slot] = nil
end

local function queryRefresh(
	qSlots: SlotList,
	qSlotIndex: SlotIndex,
	handles: HandleMap,
	storages: StorageMap,
	reqIds: ComponentIdList,
	reqCount: number,
	reqValues: ValueTableList,
	exclIds: ComponentIdList,
	exclCount: number,
	slot: Slot
)
	if handles[slot] == nil then -- Dead entity: drop
		queryDropSlot(qSlots, qSlotIndex, slot)
		return
	end
	for i = 1, reqCount do -- Required: all must be present
		if reqValues[i][slot] == nil then
			queryDropSlot(qSlots, qSlotIndex, slot)
			return
		end
	end
	for i = 1, exclCount do -- Excluded: none may be present
		local s = storages[exclIds[i]]
		if s ~= nil and s.values[slot] ~= nil then
			queryDropSlot(qSlots, qSlotIndex, slot)
			return
		end
	end
	queryAddSlot(qSlots, qSlotIndex, slot)
end

--- Fills outSlots with matching slots. Clears outSlots first.
local function collectMatchingSlots(
	storages: StorageMap,
	reqIds: ComponentIdList,
	exclIds: ComponentIdList,
	reqCount: number,
	exclCount: number,
	outSlots: SlotList
)
	table.clear(outSlots)
	local outN = 0
	-- Pick anchor (smallest required storage)
	local anchorStor = storages[reqIds[1]] or makeStorage()
	local anchorSlots = anchorStor.slots
	local anchorSize = #anchorSlots
	local anchorIdx = 1
	for i = 2, reqCount do
		local s = storages[reqIds[i]]
		local sz = s and #s.slots or 0
		if sz < anchorSize then
			anchorStor = s
			anchorSlots = s.slots
			anchorSize = sz
			anchorIdx = i
		end
	end

	-- Required value tables (excluding anchor)
	local reqVals = table.create(reqCount - 1) :: ValueTableList
	local r = 0
	for i = 1, reqCount do
		if i ~= anchorIdx then
			r += 1
			reqVals[r] = storages[reqIds[i]].values
		end
	end

	-- Exclusion value tables
	local exclVals = table.create(exclCount)
	for i = 1, exclCount do
		local s = storages[exclIds[i]]
		exclVals[i] = s and s.values
	end
	for i = 1, anchorSize do
		local slot = anchorSlots[i]
		local ok = true
		for j = 1, r do
			if reqVals[j][slot] == nil then
				ok = false
				break
			end
		end
		if ok then
			for j = 1, exclCount do
				local ev = exclVals[j] :: ComponentIdList
				if ev and ev[slot] ~= nil then
					ok = false
					break
				end
			end
		end
		if ok then
			outN += 1
			outSlots[outN] = slot
		end
	end
end

-- ============================================================
-- Iterator factories
-- ============================================================
type IterFn1 = () -> (Entity?, unknown)
type IterFn2 = () -> (Entity?, unknown, unknown)
type IterFn3 = () -> (Entity?, unknown, unknown, unknown)
type IterFn4 = () -> (Entity?, unknown, unknown, unknown, unknown)
type IterFn5 = () -> (Entity?, unknown, unknown, unknown, unknown, unknown)
type IterFn6 = () -> (Entity?, unknown, unknown, unknown, unknown, unknown, unknown)
type IterFn7 = () -> (Entity?, unknown, unknown, unknown, unknown, unknown, unknown, unknown)
type IterFn8 = () -> (Entity?, unknown, unknown, unknown, unknown, unknown, unknown, unknown, unknown)

local function makeIter1(handles: HandleMap, slots: SlotList, n: number, v1: ValueTable): IterFn1
	local i = 0
	return function(): (Entity?, unknown)
		while true do
			i += 1
			if i > n then
				return nil, nil
			end

			local s = slots[i]
			local val1 = v1[s]

			if val1 ~= nil then
				return handles[s], val1
			end
		end
	end
end

local function makeIter2(handles: HandleMap, slots: SlotList, n: number, v1: ValueTable, v2: ValueTable): IterFn2
	local i = 0
	return function(): (Entity?, unknown, unknown)
		while true do
			i += 1
			if i > n then
				return nil, nil, nil
			end

			local s = slots[i]
			local val1, val2 = v1[s], v2[s]

			if val1 ~= nil and val2 ~= nil then
				return handles[s], val1, val2
			end
		end
	end
end

local function makeIter3(
	handles: HandleMap,
	slots: SlotList,
	n: number,
	v1: ValueTable,
	v2: ValueTable,
	v3: ValueTable
): IterFn3
	local i = 0
	return function(): (Entity?, unknown, unknown, unknown)
		while true do
			i += 1
			if i > n then
				return nil, nil, nil, nil
			end

			local s = slots[i]
			local val1, val2, val3 = v1[s], v2[s], v3[s]

			if val1 ~= nil and val2 ~= nil and val3 ~= nil then
				return handles[s], val1, val2, val3
			end
		end
	end
end

local function makeIter4(
	handles: HandleMap,
	slots: SlotList,
	n: number,
	v1: ValueTable,
	v2: ValueTable,
	v3: ValueTable,
	v4: ValueTable
): IterFn4
	local i = 0
	return function(): (Entity?, unknown, unknown, unknown, unknown)
		while true do
			i += 1
			if i > n then
				return nil, nil, nil, nil, nil
			end

			local s = slots[i]
			local val1, val2, val3, val4 = v1[s], v2[s], v3[s], v4[s]

			if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil then
				return handles[s], val1, val2, val3, val4
			end
		end
	end
end

local function makeIter5(handles: HandleMap, slots: SlotList, n, v1, v2, v3, v4, v5): IterFn5
	local i = 0
	return function()
		while true do
			i += 1
			if i > n then
				return nil, nil, nil, nil, nil, nil
			end

			local s = slots[i]
			local val1, val2, val3, val4, val5 = v1[s], v2[s], v3[s], v4[s], v5[s]

			if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil and val5 ~= nil then
				return handles[s], val1, val2, val3, val4, val5
			end
		end
	end
end

local function makeIter6(handles: HandleMap, slots: SlotList, n, v1, v2, v3, v4, v5, v6): IterFn6
	local i = 0
	return function()
		while true do
			i += 1
			if i > n then
				return nil, nil, nil, nil, nil, nil, nil
			end

			local s = slots[i]
			local val1, val2, val3, val4, val5, val6 = v1[s], v2[s], v3[s], v4[s], v5[s], v6[s]

			if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil and val5 ~= nil and val6 ~= nil then
				return handles[s], val1, val2, val3, val4, val5, val6
			end
		end
	end
end

local function makeIter7(handles: HandleMap, slots: SlotList, n, v1, v2, v3, v4, v5, v6, v7): IterFn7
	local i = 0
	return function()
		while true do
			i += 1
			if i > n then
				return nil, nil, nil, nil, nil, nil, nil, nil
			end

			local s = slots[i]
			local val1, val2, val3, val4, val5, val6, val7 = v1[s], v2[s], v3[s], v4[s], v5[s], v6[s], v7[s]

			if
				val1 ~= nil
				and val2 ~= nil
				and val3 ~= nil
				and val4 ~= nil
				and val5 ~= nil
				and val6 ~= nil
				and val7 ~= nil
			then
				return handles[s], val1, val2, val3, val4, val5, val6, val7
			end
		end
	end
end

local function makeIter8(handles: HandleMap, slots: SlotList, n, v1, v2, v3, v4, v5, v6, v7, v8): IterFn8
	local i = 0
	return function()
		while true do
			i += 1
			if i > n then
				return nil, nil, nil, nil, nil, nil, nil, nil, nil
			end

			local s = slots[i]
			local val1, val2, val3, val4, val5, val6, val7, val8 =
				v1[s], v2[s], v3[s], v4[s], v5[s], v6[s], v7[s], v8[s]

			if
				val1 ~= nil
				and val2 ~= nil
				and val3 ~= nil
				and val4 ~= nil
				and val5 ~= nil
				and val6 ~= nil
				and val7 ~= nil
				and val8 ~= nil
			then
				return handles[s], val1, val2, val3, val4, val5, val6, val7, val8
			end
		end
	end
end

-- ============================================================
-- Snapshot prototype
-- ============================================================
local SnapshotProto = {}
local SnapshotMeta = { __index = SnapshotProto }

function SnapshotProto._rebuild(self: SnapshotInternal)
	local rs: StorageList = self._reqStorages
	local reqCount = self._reqCount
	local exclIds = self._exclIds
	local exclCount = self._exclCount
	local outH = self._handles
	local cols = self._columns
	local wh = self._worldHandles
	local wStor = self._worldStorages

	-- Clear outputs in-place
	for i = 1, reqCount do
		local c = cols[i]
		for j = #c, 1, -1 do
			c[j] = nil
		end
	end
	for i = #outH, 1, -1 do
		outH[i] = nil
	end

	-- Anchor = required storage with fewest current members
	local anchorStor = rs[1]
	local anchorSize = #anchorStor.slots
	for i = 2, reqCount do
		local sz = #rs[i].slots
		if sz < anchorSize then
			anchorStor = rs[i]
			anchorSize = sz
		end
	end

	-- Values tables to avoid repeated field reads per entity
	local vals = table.create(reqCount) :: ValueTableList
	for i = 1, reqCount do
		vals[i] = rs[i].values
	end
	local anchorSlots = anchorStor.slots
	local outN = 0
	for i = 1, anchorSize do
		local slot = anchorSlots[i]
		local ok = true
		for j = 1, reqCount do
			if vals[j][slot] == nil then
				ok = false
				break
			end
		end
		if ok and exclCount > 0 then
			for j = 1, exclCount do
				local st = wStor[exclIds[j]]
				if st ~= nil and st.values[slot] ~= nil then
					ok = false
					break
				end
			end
		end
		if ok then
			outN += 1
			outH[outN] = wh[slot]
			for j = 1, reqCount do
				cols[j][outN] = vals[j][slot]
			end
		end
	end
end

function SnapshotProto:without(...): Snapshot
	local exclIds = self._exclIds
	for i = 1, select("#", ...) do
		exclIds[#exclIds + 1] = select(i, ...)
	end
	self._exclCount = #exclIds
	self:_rebuild()
	return self
end

function SnapshotProto:size(): number
	return #(self :: SnapshotInternal)._handles
end

function SnapshotProto:each(fn: (...unknown) -> ())
	local h = self._handles
	local cols = self._columns
	local reqCount = self._reqCount
	local n = #h

	if reqCount == 1 then
		local c1 = cols[1]
		for i = 1, n do
			fn(h[i], c1[i])
		end
	elseif reqCount == 2 then
		local c1, c2 = cols[1], cols[2]
		for i = 1, n do
			fn(h[i], c1[i], c2[i])
		end
	elseif reqCount == 3 then
		local c1, c2, c3 = cols[1], cols[2], cols[3]
		for i = 1, n do
			fn(h[i], c1[i], c2[i], c3[i])
		end
	elseif reqCount == 4 then
		local c1, c2, c3, c4 = cols[1], cols[2], cols[3], cols[4]
		for i = 1, n do
			fn(h[i], c1[i], c2[i], c3[i], c4[i])
		end
	else
		local packed = table.create(reqCount + 1)
		for i = 1, n do
			packed[1] = h[i]
			for j = 1, reqCount do
				packed[j + 1] = cols[j][i]
			end
			fn(_unpack(packed, 1, reqCount + 1))
		end
	end
end

function SnapshotProto.iter(self: SnapshotInternal): () -> ...any
	local h = self._handles
	local cols = self._columns
	local reqCount = self._reqCount
	local n = #h
	local i = 0
	if reqCount == 1 then
		local c1 = cols[1]
		return function()
			i += 1
			if i > n then
				return nil
			end
			return h[i], c1[i]
		end
	elseif reqCount == 2 then
		local c1, c2 = cols[1], cols[2]
		return function()
			i += 1
			if i > n then
				return nil
			end
			return h[i], c1[i], c2[i]
		end
	elseif reqCount == 3 then
		local c1, c2, c3 = cols[1], cols[2], cols[3]
		return function()
			i += 1
			if i > n then
				return nil
			end
			return h[i], c1[i], c2[i], c3[i]
		end
	elseif reqCount == 4 then
		local c1, c2, c3, c4 = cols[1], cols[2], cols[3], cols[4]
		return function()
			i += 1
			if i > n then
				return nil
			end
			return h[i], c1[i], c2[i], c3[i], c4[i]
		end
	else
		local packed = table.create(reqCount + 1)
		local function nextN()
			i += 1
			if i > n then
				return nil
			end
			packed[1] = h[i]
			for j = 1, reqCount do
				packed[j + 1] = cols[j][i]
			end
			return table.unpack(packed, 1, reqCount + 1) :: any
		end
		return nextN
	end
end

-- ============================================================
-- Query prototype
-- ============================================================
local QueryProto = {}
local QueryMeta = { __index = QueryProto }

function QueryProto:without(...): Query
	if self._released then
		return self
	end
	local exclIds = self._exclIds
	for i = 1, select("#", ...) do
		exclIds[#exclIds + 1] = select(i, ...)
	end
	self._exclCount = #exclIds
	self:_rebuild()
	return self
end

function QueryProto:_rebuild()
	local slots = self._slots
	local slotIndex = self._slotIndex :: SlotIndex
	-- Clear slotIndex & slot list using the slot list
	for i = #slots, 1, -1 do
		slotIndex[slots[i]] = nil
		slots[i] = nil
	end
	collectMatchingSlots(self._storages, self._reqIds, self._exclIds, self._reqCount, self._exclCount, slots)
	-- Rebuild the index
	for i = 1, #slots do
		slotIndex[slots[i]] = i
	end
end

function QueryProto:size(): number
	return #(self :: QueryInternal)._slots
end

function QueryProto:release()
	if self._released then
		return
	end
	self._released = true

	-- Swap-remove from world query list
	local qs = self._worldQueries
	local qsN = #qs
	for i = #qs, 1, -1 do
		if qs[i] == self then
			qs[i] = qs[qsN]
			qs[qsN] = nil
			break
		end
	end

	-- Release internal arrays
	local slots = self._slots
	local slotIndex = self._slotIndex
	for i = #slots, 1, -1 do
		slotIndex[slots[i]] = nil
		slots[i] = nil
	end
end

function QueryProto:each(fn: (...unknown) -> ())
	local slots = self._slots
	local handles = self._handles
	local n = #slots
	local reqCount = self._reqCount
	local rv = self._reqValues

	if reqCount == 1 then
		local v1 = rv[1]
		for i = 1, n do
			local s = slots[i]
			local val1 = v1[s]
			if val1 ~= nil then
				fn(handles[s], val1)
			end
		end
	elseif reqCount == 2 then
		local v1, v2 = rv[1], rv[2]
		for i = 1, n do
			local s = slots[i]
			local val1, val2 = v1[s], v2[s]
			if val1 ~= nil and val2 ~= nil then
				fn(handles[s], val1, val2)
			end
		end
	elseif reqCount == 3 then
		local v1, v2, v3 = rv[1], rv[2], rv[3]
		for i = 1, n do
			local s = slots[i]
			local val1, val2, val3 = v1[s], v2[s], v3[s]
			if val1 ~= nil and val2 ~= nil and val3 ~= nil then
				fn(handles[s], val1, val2, val3)
			end
		end
	elseif reqCount == 4 then
		local v1, v2, v3, v4 = rv[1], rv[2], rv[3], rv[4]
		for i = 1, n do
			local s = slots[i]
			local val1, val2, val3, val4 = v1[s], v2[s], v3[s], v4[s]
			if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil then
				fn(handles[s], val1, val2, val3, val4)
			end
		end
	elseif reqCount == 5 then
		local v1, v2, v3, v4, v5 = rv[1], rv[2], rv[3], rv[4], rv[5]
		for i = 1, n do
			local s = slots[i]
			local val1, val2, val3, val4, val5 = v1[s], v2[s], v3[s], v4[s], v5[s]
			if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil and val5 ~= nil then
				fn(handles[s], val1, val2, val3, val4, val5)
			end
		end
	elseif reqCount == 6 then
		local v1, v2, v3, v4, v5, v6 = rv[1], rv[2], rv[3], rv[4], rv[5], rv[6]
		for i = 1, n do
			local s = slots[i]
			local val1, val2, val3, val4, val5, val6 = v1[s], v2[s], v3[s], v4[s], v5[s], v6[s]
			if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil and val5 ~= nil and val6 ~= nil then
				fn(handles[s], val1, val2, val3, val4, val5, val6)
			end
		end
	elseif reqCount == 7 then
		local v1, v2, v3, v4, v5, v6, v7 = rv[1], rv[2], rv[3], rv[4], rv[5], rv[6], rv[7]
		for i = 1, n do
			local s = slots[i]
			local val1, val2, val3, val4, val5, val6, val7 = v1[s], v2[s], v3[s], v4[s], v5[s], v6[s], v7[s]
			if
				val1 ~= nil
				and val2 ~= nil
				and val3 ~= nil
				and val4 ~= nil
				and val5 ~= nil
				and val6 ~= nil
				and val7 ~= nil
			then
				fn(handles[s], val1, val2, val3, val4, val5, val6, val7)
			end
		end
	elseif reqCount == 8 then
		local v1, v2, v3, v4, v5, v6, v7, v8 = rv[1], rv[2], rv[3], rv[4], rv[5], rv[6], rv[7], rv[8]
		for i = 1, n do
			local s = slots[i]
			local val1, val2, val3, val4, val5, val6, val7, val8 =
				v1[s], v2[s], v3[s], v4[s], v5[s], v6[s], v7[s], v8[s]
			if
				val1 ~= nil
				and val2 ~= nil
				and val3 ~= nil
				and val4 ~= nil
				and val5 ~= nil
				and val6 ~= nil
				and val7 ~= nil
				and val8 ~= nil
			then
				fn(handles[s], val1, val2, val3, val4, val5, val6, val7, val8)
			end
		end
	else -- Generic path
		local packed = table.create(reqCount + 1)
		for i = 1, n do
			local s = slots[i]
			local valid = true
			for j = 1, reqCount do
				local value = rv[j][s]
				if value == nil then
					valid = false
					break
				end
				packed[j + 1] = value
			end
			if valid then
				packed[1] = handles[s]
				fn(_unpack(packed, 1, reqCount + 1))
			end
		end
	end
end

function QueryProto:iter(): () -> ...any
	local slots = self._slots
	local handles = self._handles
	local n = #slots
	local reqCount = self._reqCount
	local rv = self._reqValues
	if reqCount == 1 then
		return makeIter1(handles, slots, n, rv[1])
	elseif reqCount == 2 then
		return makeIter2(handles, slots, n, rv[1], rv[2])
	elseif reqCount == 3 then
		return makeIter3(handles, slots, n, rv[1], rv[2], rv[3])
	elseif reqCount == 4 then
		return makeIter4(handles, slots, n, rv[1], rv[2], rv[3], rv[4])
	elseif reqCount == 5 then
		return makeIter5(handles, slots, n, rv[1], rv[2], rv[3], rv[4], rv[5])
	elseif reqCount == 6 then
		return makeIter6(handles, slots, n, rv[1], rv[2], rv[3], rv[4], rv[5], rv[6])
	elseif reqCount == 7 then
		return makeIter7(handles, slots, n, rv[1], rv[2], rv[3], rv[4], rv[5], rv[6], rv[7])
	elseif reqCount == 8 then
		return makeIter8(handles, slots, n, rv[1], rv[2], rv[3], rv[4], rv[5], rv[6], rv[7], rv[8])
	end

	-- Generic path
	local packed = table.create(reqCount + 1)
	local i = 0
	return function(): ...any
		while true do
			i += 1
			if i > n then
				return nil
			end
			local s = slots[i]
			if rv[1][s] ~= nil then
				packed[1] = handles[s]
				for j = 1, reqCount do
					packed[j + 1] = rv[j][s]
				end
				return _unpack(packed, 1, reqCount + 1)
			end
		end
	end
end

function QueryProto:snapshot()
	local reqCount = self._reqCount
	local cols = table.create(reqCount) :: { ValueTable }
	for i = 1, reqCount do
		cols[i] = {}
	end

	-- _exclIds gets a private copy so the snapshot can add its own exclusions.
	local snap = setmetatable({
		_worldHandles = self._handles,
		_worldStorages = self._storages,
		_reqStorages = self._reqStorages,
		_reqCount = reqCount,
		_exclIds = copyNumArray(self._exclIds),
		_exclCount = self._exclCount,
		_handles = {} :: { Entity },
		_columns = cols,
	}, SnapshotMeta) :: SnapshotInternal
	snap:_rebuild()
	return snap
end

-- ============================================================
-- Observer prototype
-- ============================================================
local ObserverProto = {}
local ObserverMeta = { __index = ObserverProto }

local function observerMarkSlot(pending: SlotList, pendingIndex: SlotIndex, slot: Slot)
	if pendingIndex[slot] ~= nil then
		return
	end
	local n = #pending + 1
	pending[n] = slot
	pendingIndex[slot] = n
end

local function observerUnmarkSlot(pending: SlotList, pendingIndex: SlotIndex, slot: Slot)
	local idx = pendingIndex[slot]
	if idx == nil then
		return
	end
	local last = #pending
	if idx ~= last then
		local moved = pending[last]
		pending[idx] = moved
		pendingIndex[moved] = idx
	end
	pending[last] = nil
	pendingIndex[slot] = nil
end

local function observerClear(obs: ObserverInternal)
	local pending = obs._pending
	local pendingIndex = obs._pendingIndex
	for i = #pending, 1, -1 do
		pendingIndex[pending[i]] = nil
		pending[i] = nil
	end
end

local function observerBeginDrain(obs: ObserverInternal, n: number)
	local pending = obs._pending
	local pendingIndex = obs._pendingIndex
	for i = 1, n do
		pendingIndex[pending[i]] = nil
	end
end

local function observerDropPrefix(obs: ObserverInternal, n: number)
	local pending = obs._pending
	local pendingIndex = obs._pendingIndex
	local total = #pending
	if n >= total then
		for i = total, 1, -1 do
			pendingIndex[pending[i]] = nil
			pending[i] = nil
		end
		return
	end
	local out = 0
	for i = n + 1, total do
		out += 1
		local slot = pending[i]
		pending[out] = slot
		pendingIndex[slot] = out
	end
	for i = total, out + 1, -1 do
		pending[i] = nil
	end
end

local function removeHooks(refs)
	for r = 1, #refs do
		local ref = refs[r]
		local arr = ref.arr
		local fn = ref.fn
		local arrN = #arr

		for i = arrN, 1, -1 do
			if arr[i] == fn then
				arr[i] = arr[arrN]
				arr[arrN] = nil
				break
			end
		end
	end
end

function ObserverProto:each(fn: (...unknown) -> ())
	if self._released then
		return
	end
	local pending = self._pending
	local rv = self._reqValues
	local handles = self._handles
	local reqCount = self._reqCount
	local n = #pending
	observerBeginDrain(self, n)

	if reqCount == 1 then
		local v1 = rv[1]
		for i = 1, n do
			local slot = pending[i]
			local val1 = v1[slot]
			if val1 ~= nil then
				fn(handles[slot], val1)
			end
		end
	elseif reqCount == 2 then
		local v1, v2 = rv[1], rv[2]
		for i = 1, n do
			local slot = pending[i]
			local val1 = v1[slot]
			local val2 = v2[slot]
			if val1 ~= nil and val2 ~= nil then
				fn(handles[slot], val1, val2)
			end
		end
	elseif reqCount == 3 then
		local v1, v2, v3 = rv[1], rv[2], rv[3]
		for i = 1, n do
			local slot = pending[i]
			local val1 = v1[slot]
			local val2 = v2[slot]
			local val3 = v3[slot]
			if val1 ~= nil and val2 ~= nil and val3 ~= nil then
				fn(handles[slot], val1, val2, val3)
			end
		end
	elseif reqCount == 4 then
		local v1, v2, v3, v4 = rv[1], rv[2], rv[3], rv[4]
		for i = 1, n do
			local slot = pending[i]
			local val1 = v1[slot]
			local val2 = v2[slot]
			local val3 = v3[slot]
			local val4 = v4[slot]
			if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil then
				fn(handles[slot], val1, val2, val3, val4)
			end
		end
	else
		local packed = table.create(reqCount + 1)
		for i = 1, n do
			local slot = pending[i]
			local ok = true
			for j = 1, reqCount do
				local value = rv[j][slot]
				if value == nil then
					ok = false
					break
				end
				packed[j + 1] = value
			end
			if ok then
				packed[1] = handles[slot]
				fn(_unpack(packed, 1, reqCount + 1))
			end
		end
	end
	observerDropPrefix(self, n)
end

function ObserverProto:iter(): () -> ...any
	local pending = self._pending
	local rv = self._reqValues
	local handles = self._handles
	local reqCount = self._reqCount
	local n = self._released and 0 or #pending
	local i = 0
	local done = false
	observerBeginDrain(self, n)

	local function finish()
		if not done then
			done = true
			observerDropPrefix(self, n)
		end
	end

	if reqCount == 1 then
		local v1 = rv[1]
		return function()
			while true do
				i += 1
				if i > n then
					finish()
					return nil
				end
				local slot = pending[i]
				local val1 = v1[slot]
				if val1 ~= nil then
					return handles[slot], val1
				end
			end
		end
	elseif reqCount == 2 then
		local v1, v2 = rv[1], rv[2]
		return function()
			while true do
				i += 1
				if i > n then
					finish()
					return nil
				end
				local slot = pending[i]
				local val1 = v1[slot]
				local val2 = v2[slot]
				if val1 ~= nil and val2 ~= nil then
					return handles[slot], val1, val2
				end
			end
		end
	elseif reqCount == 3 then
		local v1, v2, v3 = rv[1], rv[2], rv[3]
		return function()
			while true do
				i += 1
				if i > n then
					finish()
					return nil
				end
				local slot = pending[i]
				local val1 = v1[slot]
				local val2 = v2[slot]
				local val3 = v3[slot]
				if val1 ~= nil and val2 ~= nil and val3 ~= nil then
					return handles[slot], val1, val2, val3
				end
			end
		end
	elseif reqCount == 4 then
		local v1, v2, v3, v4 = rv[1], rv[2], rv[3], rv[4]
		return function()
			while true do
				i += 1
				if i > n then
					finish()
					return nil
				end
				local slot = pending[i]
				local val1 = v1[slot]
				local val2 = v2[slot]
				local val3 = v3[slot]
				local val4 = v4[slot]
				if val1 ~= nil and val2 ~= nil and val3 ~= nil and val4 ~= nil then
					return handles[slot], val1, val2, val3, val4
				end
			end
		end
	end
	local packed = table.create(reqCount + 1)
	return function()
		while true do
			i += 1
			if i > n then
				finish()
				return nil
			end
			local slot = pending[i]
			local ok = true
			for j = 1, reqCount do
				local value = rv[j][slot]
				if value == nil then
					ok = false
					break
				end
				packed[j + 1] = value
			end
			if ok then
				packed[1] = handles[slot]
				return _unpack(packed, 1, reqCount + 1)
			end
		end
	end
end

function ObserverProto:clear()
	observerClear(self)
end

function ObserverProto:size(): number
	return #(self :: ObserverInternal)._pending
end

function ObserverProto:release()
	if self._released then
		return
	end
	self._released = true
	removeHooks(self._addRefs)
	removeHooks(self._changeRefs)
	removeHooks(self._removeRefs)
	observerClear(self)
end

-- ============================================================
-- World factory
-- ============================================================
Plink.world = function(): World
	-- State
	local _nextId: ComponentId = 0
	local _storages = table.create(64) :: StorageMap
	local _hooks: HookMap = {}
	local _cNames: { [ComponentId]: string } = {}
	local _nextSlot: Slot = 0
	local _freeSlots: SlotList = {}
	local _gens: { [Slot]: Generation } = {}
	local _handles: HandleMap = {}
	local _compIds: ComponentIdMap = {}
	local _queries: { any } = {}
	local _dirty: { [Slot]: boolean } = {}
	local _dirtyList: SlotList = {}
	local _epoch = 0
	local _pendingStorages: StorageList = {}

	-- Factory helpers
	local function allocEntity(): (Entity, Slot)
		local freeCount = #_freeSlots
		local slot: Slot
		if freeCount > 0 then
			slot = _freeSlots[freeCount]
			_freeSlots[freeCount] = nil
		else
			_nextSlot += 1
			slot = _nextSlot
			_gens[slot] = 0
			_compIds[slot] = {}
		end
		local entity = encodeEntity(slot, _gens[slot])
		_handles[slot] = entity
		markDirty(_dirty, _dirtyList, slot)
		return entity, slot
	end

	--- Removes all components immediately, fires onRemove hooks, defers slot-list removal to sync()
	local function clearEntitySlot(slot: Slot)
		local ids = _compIds[slot]
		local idsN = #ids
		if idsN == 0 then
			return
		end
		local entity = _handles[slot]
		for ci = idsN, 1, -1 do
			local compId = ids[ci]
			local storage = _storages[compId]
			if storage == nil then
				continue
			end
			local oldValue = storage.values[slot]
			if oldValue == nil then
				continue
			end
			storage.values[slot] = nil -- Clear immediately

			-- Defer slot-list removal to sync() to protect active query iterators
			local p = storage.pending :: { [Slot]: true }
			if p == nil then
				p = {}
				storage.pending = p
			end
			if storage.pendingCount == 0 then
				_pendingStorages[#_pendingStorages + 1] = storage
			end
			p[slot] = true
			storage.pendingCount += 1

			-- ids[ci] is removed by setting it to the last element and shrinking
			-- We iterate backwards so this is safe in-place
			ids[ci] = ids[idsN]
			ids[idsN] = nil
			idsN -= 1
			local h = _hooks[compId]
			if h ~= nil then
				local cbs = h.onRemove
				if cbs ~= nil then
					for i = 1, #cbs do
						cbs[i](entity, oldValue)
					end
				end
			end
		end
		markDirty(_dirty, _dirtyList, slot)
	end

	-- Object
	local world = {} :: World
	function world:component(name: string?): ComponentId
		_nextId += 1
		if name ~= nil then
			_cNames[_nextId] = name
		end
		return _nextId
	end

	function world:entity(): Entity
		local e = allocEntity()
		return e
	end

	function world:spawn(components: { [ComponentId]: unknown }): Entity
		local entity, slot = allocEntity()
		for compId, value in components do
			if value ~= nil then
				local isNew = addComponentToSlot(_storages, _compIds, slot, compId, value, _epoch)
				if isNew then
					local h = _hooks[compId]
					if h ~= nil then
						local cbs = h.onAdd
						if cbs ~= nil then
							for i = 1, #cbs do
								cbs[i](entity, value)
							end
						end
					end
				end
			end
		end
		return entity
	end

	function world:destroy(entity: Entity)
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return
		end
		clearEntitySlot(slot)
		_handles[slot] = nil
		_gens[slot] += 1
		_freeSlots[#_freeSlots + 1] = slot
	end

	function world:clear(entity: Entity)
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return
		end
		clearEntitySlot(slot)
	end

	function world:alive(entity: Entity): boolean
		local slot = decodeSlot(entity)
		if slot < 1 then
			return false
		end
		return _handles[slot] == entity
	end

	function world:set(entity: Entity, compId: ComponentId, value: unknown)
		if value == nil then
			self:remove(entity, compId)
			return
		end
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return
		end

		local storage = _storages[compId]
		local oldValue = storage ~= nil and storage.values[slot] or nil
		if oldValue == nil then
			-- STRUCTURAL ADD (new, or re-add of a pending-removed slot)
			if storage == nil then
				storage = makeStorage()
				_storages[compId] = storage
			end
			storage.values[slot] = value
			local versions = storage.versions
			if versions ~= nil then
				versions[slot] = _epoch
			end

			-- Check if slot is pending removal (still in slot-list, just nil'd)
			local p = storage.pending
			if p ~= nil and p[slot] then
				p[slot] = nil -- cancel the deferred slot-list removal
				storage.pendingCount -= 1
			else
				-- New: extend set
				local n = #storage.slots + 1
				storage.slots[n] = slot
				storage.slotIndex[slot] = n
			end

			local ids = _compIds[slot]
			ids[#ids + 1] = compId
			local h = _hooks[compId]
			if h ~= nil then
				local cbs = h.onAdd
				if cbs ~= nil then
					for i = 1, #cbs do
						cbs[i](entity, value)
					end
				end
			end
			markDirty(_dirty, _dirtyList, slot)
		else
			-- VALUE UPDATE
			storage.values[slot] = value
			local versions = storage.versions
			if versions ~= nil then
				versions[slot] = _epoch
			end
			local h = _hooks[compId]
			if h ~= nil then
				local cbs = h.onChange
				if cbs ~= nil then
					for i = 1, #cbs do
						cbs[i](entity, value, oldValue)
					end
				end
			end
		end
	end

	function world:setSilent(entity: Entity, compId: ComponentId, value: unknown)
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return
		end
		if value == nil then
			-- Mirror world:remove but without hooks
			local storage = _storages[compId]
			if storage == nil then
				return
			end
			if storage.values[slot] == nil then
				return
			end
			storage.values[slot] = nil
			local p = storage.pending :: { [Slot]: true }
			if p == nil then
				p = {}
				storage.pending = p
			end
			if storage.pendingCount == 0 then
				_pendingStorages[#_pendingStorages + 1] = storage
			end
			p[slot] = true
			storage.pendingCount += 1
			local ids = _compIds[slot]
			local idsN = #ids
			for i = idsN, 1, -1 do
				if ids[i] == compId then
					ids[i] = ids[idsN]
					ids[idsN] = nil
					break
				end
			end
			markDirty(_dirty, _dirtyList, slot)
			return
		end
		local storage = getStorage(_storages, compId)
		local isNew = storage.values[slot] == nil
		storage.values[slot] = value
		if isNew then
			local p = storage.pending
			if p ~= nil and p[slot] then
				p[slot] = nil -- cancel pending removal
				storage.pendingCount -= 1
			else
				local n = #storage.slots + 1
				storage.slots[n] = slot
				storage.slotIndex[slot] = n
			end
			local ids = _compIds[slot]
			ids[#ids + 1] = compId
			markDirty(_dirty, _dirtyList, slot)
		end
	end

	function world:patch(entity: Entity, compId: ComponentId, fn: (unknown) -> unknown)
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return
		end
		local storage = _storages[compId]
		if storage == nil then
			return
		end
		local old = storage.values[slot]
		if old == nil then
			return
		end
		local new = fn(old)
		world:set(entity, compId, new)
	end

	function world:remove(entity: Entity, compId: ComponentId)
		local storage = _storages[compId]
		if storage == nil then
			return
		end
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return
		end
		local oldValue = storage.values[slot]
		if oldValue == nil then
			return
		end
		-- Clear immediately
		storage.values[slot] = nil
		-- Defer slot-list removal to sync() to protect active query iterators
		local p = storage.pending :: { [Slot]: true }
		if p == nil then
			p = {}
			storage.pending = p
		end
		if storage.pendingCount == 0 then
			_pendingStorages[#_pendingStorages + 1] = storage
		end
		p[slot] = true
		storage.pendingCount += 1

		-- Remove compId from _compIds[slot] immediately so a subsequent set
		-- for the same component on this entity is treated as a fresh add
		local ids = _compIds[slot]
		local idsN = #ids
		for i = idsN, 1, -1 do
			if ids[i] == compId then
				ids[i] = ids[idsN]
				ids[idsN] = nil
				break
			end
		end
		local h = _hooks[compId]
		if h ~= nil then
			local cbs = h.onRemove
			if cbs ~= nil then
				for i = 1, #cbs do
					cbs[i](entity, oldValue)
				end
			end
		end
		markDirty(_dirty, _dirtyList, slot)
	end

	function world:get(entity: Entity, compId: ComponentId): unknown
		local storage = _storages[compId]
		if storage == nil then
			return nil
		end
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return nil
		end
		return storage.values[slot]
	end

	function world:getAll(entity: Entity): { [ComponentId]: unknown }
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return {}
		end
		local ids = _compIds[slot]
		local out = {}
		for i = 1, #ids do
			local cid = ids[i]
			out[cid] = _storages[cid].values[slot]
		end
		return out
	end

	function world:has(entity: Entity, compId: ComponentId): boolean
		local storage = _storages[compId]
		if storage == nil then
			return false
		end
		local slot
		do -- inlined `decodeSlot`
			if entity < ENTITY_STRIDE then
				slot = entity
			else
				local gen = _floor(entity * INV_STRIDE)
				slot = entity - gen * ENTITY_STRIDE
			end
		end
		if slot < 1 or _handles[slot] ~= entity then
			return false
		end
		return storage.values[slot] ~= nil
	end

	function world:hasAny(entity: Entity, ...): boolean
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return false
		end
		for i = 1, select("#", ...) do
			local s = _storages[select(i, ...)]
			if s ~= nil and s.values[slot] ~= nil then
				return true
			end
		end
		return false
	end

	function world:hasAll(entity: Entity, ...: ComponentId): boolean
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return false
		end
		for i = 1, select("#", ...) do
			local s = _storages[select(i, ...)]
			if s == nil or s.values[slot] == nil then
				return false
			end
		end
		return true
	end

	function world:count(compId: ComponentId): number
		local storage = _storages[compId]
		if storage == nil then
			return 0
		end
		return #storage.slots - storage.pendingCount
	end

	function world:each(compId: ComponentId, fn: OnAddCallback)
		local storage = _storages[compId]
		if storage == nil then
			return
		end
		local slots = storage.slots
		local values = storage.values
		local handles = _handles
		local i = 1
		local stop = #slots
		while i <= stop do
			local slot = slots[i]
			local value = values[slot]
			if value ~= nil then -- skip slots pending removal
				fn(handles[slot], value)
			end
			-- If fn removed the current slot (swap-remove), slots[i] now holds
			-- a different slot. Do not advance i in that case.
			if slots[i] == slot then
				i += 1
			end
		end
	end

	-- Slot-major order: all queries for one dirty slot are updated before moving
	-- to the next slot.
	function world:sync()
		-- Flush pending removals for storages that have any
		local pendingN = #_pendingStorages
		for i = pendingN, 1, -1 do
			local storage = _pendingStorages[i]
			_pendingStorages[i] = nil
			local p = storage.pending
			if p ~= nil then
				for slot in p do
					-- storage.values[slot] = nil -- already cleared by world:remove
					local idx = storage.slotIndex[slot]
					if idx ~= nil then
						local last = #storage.slots
						if idx ~= last then
							local moved = storage.slots[last]
							storage.slots[idx] = moved
							storage.slotIndex[moved] = idx
						end
						storage.slots[last] = nil
						storage.slotIndex[slot] = nil
					end
				end
				table.clear(p)
			end
			storage.pendingCount = 0
		end

		-- Dirty-slot -> queryRefresh
		local nDirty = #_dirtyList
		local nQueries = #_queries
		for i = 1, nDirty do
			local slot = _dirtyList[i]
			for j = 1, nQueries do
				local q = _queries[j]
				queryRefresh(
					q._slots,
					q._slotIndex,
					_handles,
					_storages,
					q._reqIds,
					q._reqCount,
					q._reqValues,
					q._exclIds,
					q._exclCount,
					slot
				)
			end
		end
		table.clear(_dirtyList)
		table.clear(_dirty)
		_epoch += 1
	end

	function world:query(...): Query
		local reqCount = select("#", ...)
		if reqCount < 1 then
			error("world:query requires at least one ComponentId", 2)
		end

		local reqIds = table.create(reqCount) :: ComponentIdList
		for i = 1, reqCount do
			reqIds[i] = select(i, ...)
		end

		local reqValues = buildReqValues(_storages, reqIds, reqCount)
		local reqStorages = buildReqStorages(_storages, reqIds, reqCount)
		local qSlots: SlotList = {}
		local qSlotIndex: SlotIndex = {}
		local q = setmetatable({
			_reqIds = reqIds,
			_exclIds = {} :: ComponentIdList,
			_reqCount = reqCount,
			_exclCount = 0,
			_reqValues = reqValues,
			_reqStorages = reqStorages,
			_handles = _handles,
			_storages = _storages,
			_worldQueries = _queries,
			_slots = qSlots,
			_slotIndex = qSlotIndex,
			_released = false,
		}, QueryMeta)
		_queries[#_queries + 1] = q
		-- Initial population
		collectMatchingSlots(_storages, reqIds, {} :: ComponentIdList, reqCount, 0, qSlots)
		for i = 1, #qSlots do
			qSlotIndex[qSlots[i]] = i
		end
		return q :: Query
	end

	function world:observer(...): Observer
		local reqCount = select("#", ...)
		if reqCount < 1 then
			error("world:observer requires at least one ComponentId", 2)
		end

		local reqIds = table.create(reqCount) :: ComponentIdList
		for i = 1, reqCount do
			reqIds[i] = select(i, ...)
		end
		local reqValues = buildReqValues(_storages, reqIds, reqCount)
		local pending: SlotList = {}
		local pendingIndex: SlotIndex = {}

		local function onAddMarkHook(entity: Entity, _value: unknown)
			observerMarkSlot(pending, pendingIndex, decodeSlot(entity))
		end

		local function onChangeMarkHook(entity: Entity, _new: unknown, _old: unknown)
			observerMarkSlot(pending, pendingIndex, decodeSlot(entity))
		end

		local function onRemoveHook(entity: Entity, _old: unknown)
			observerUnmarkSlot(pending, pendingIndex, decodeSlot(entity))
		end

		local addRefs = table.create(reqCount) :: { HookRef<OnAddCallback> }
		local changeRefs = table.create(reqCount) :: { HookRef<OnChangeCallback> }
		local removeRefs = table.create(reqCount) :: { HookRef<OnRemoveCallback> }
		for i = 1, reqCount do
			local compId = reqIds[i]
			local h = _hooks[compId]
			if h == nil then
				h = {} :: HookEntry
				_hooks[compId] = h
			end

			local addArr = h.onAdd
			if addArr == nil then
				addArr = {} :: { OnAddCallback }
				h.onAdd = addArr
			end
			addArr[#addArr + 1] = onAddMarkHook
			addRefs[#addRefs + 1] = {
				arr = addArr,
				fn = onAddMarkHook,
			}

			local changeArr = h.onChange
			if changeArr == nil then
				changeArr = {} :: { OnChangeCallback }
				h.onChange = changeArr
			end
			changeArr[#changeArr + 1] = onChangeMarkHook
			changeRefs[#changeRefs + 1] = {
				arr = changeArr,
				fn = onChangeMarkHook,
			}

			local removeArr = h.onRemove
			if removeArr == nil then
				removeArr = {} :: { OnRemoveCallback }
				h.onRemove = removeArr
			end
			removeArr[#removeArr + 1] = onRemoveHook
			removeRefs[#removeRefs + 1] = {
				arr = removeArr,
				fn = onRemoveHook,
			}
		end

		return setmetatable({
			_reqIds = reqIds,
			_reqCount = reqCount,
			_reqValues = reqValues,
			_handles = _handles,
			_pending = pending,
			_pendingIndex = pendingIndex,
			_addRefs = addRefs,
			_changeRefs = changeRefs,
			_removeRefs = removeRefs,
			_released = false,
		}, ObserverMeta) :: Observer
	end

	function world:snapshot(...): Snapshot
		local reqCount = select("#", ...)
		if reqCount < 1 then
			error("world:snapshot requires at least one ComponentId", 2)
		end

		local reqIds = table.create(reqCount) :: ComponentIdList
		for i = 1, reqCount do
			reqIds[i] = select(i, ...)
		end
		local reqStorages = buildReqStorages(_storages, reqIds, reqCount)
		local cols = table.create(reqCount) :: { ValueTable }
		for i = 1, reqCount do
			cols[i] = {}
		end
		local snap = setmetatable({
			_worldHandles = _handles,
			_worldStorages = _storages,
			_reqStorages = reqStorages,
			_reqCount = reqCount,
			_exclIds = {} :: ComponentIdList,
			_exclCount = 0,
			_handles = {} :: { Entity },
			_columns = cols,
		}, SnapshotMeta) :: SnapshotInternal
		snap:_rebuild()
		return snap
	end

	function world:trackChanges(...)
		for i = 1, select("#", ...) do
			local storage = getStorage(_storages, select(i, ...))
			if storage.versions == nil then
				storage.versions = {}
			end
		end
	end

	function world:changed(entity: Entity, compId: ComponentId): boolean
		local storage = _storages[compId]
		if storage == nil then
			return false
		end
		local slot = decodeSlot(entity)
		if slot < 1 or _handles[slot] ~= entity then
			return false
		end
		if storage.values[slot] == nil then
			return false
		end
		local versions = storage.versions
		if versions == nil then
			return false
		end
		local ver = versions[slot]
		return ver ~= nil and ver >= (_epoch - 1)
	end

	function world:orphans(fn: (entity: Entity) -> ())
		for slot, entity in _handles do
			if #_compIds[slot] == 0 then
				fn(entity)
			end
		end
	end

	function world:onAdd(compId: ComponentId, fn: OnAddCallback)
		local h = _hooks[compId]
		if h == nil then
			h = makeHookEntry()
			_hooks[compId] = h
		end
		h.onAdd[#h.onAdd + 1] = fn
	end

	function world:onChange(compId: ComponentId, fn: OnChangeCallback)
		local h = _hooks[compId]
		if h == nil then
			h = makeHookEntry()
			_hooks[compId] = h
		end
		h.onChange[#h.onChange + 1] = fn
	end

	function world:onRemove(compId: ComponentId, fn: OnRemoveCallback)
		local h = _hooks[compId]
		if h == nil then
			h = makeHookEntry()
			_hooks[compId] = h
		end
		h.onRemove[#h.onRemove + 1] = fn
	end
	return world
end

return Plink
