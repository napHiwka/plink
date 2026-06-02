# Plink

Plink is a sparse-set ECS library. It is not yet recommended for production use because it has not been thoroughly tested and its API contract may still change.

<br>
<p align="center">
  <img src="./assets/plink.jpg"/>
</p>
<br>

## Anatomy

Entities are encoded as integers that combine a slot index with a generation counter.

Each component type owns its own sparse set. This sparse set provides a dense slot array for iteration and a reverse index for membership lookup. Component values are stored directly in a per-component value table, so reads always see a consistent value for the current entity state.

When a component is added or removed, the entity is marked dirty instead of updating query membership immediately. This means any query that is currently being iterated continues to see a stable snapshot, even if structural changes happen during iteration.

Calling `sync()` applies all pending removals and replays the dirty list against every registered query.

It is important to understand the distinction between structural changes and query visibility. Adding or removing entities or components takes effect immediately in storage, and component values are updated right away. However, those changes do not appear in query iterators until `sync()` is called.
