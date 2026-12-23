# Snapshots for the profile page

One made-up reader, from the day of installing to the fourth week, in the shapes of [contracts-profile.md](../../../docs/contracts-profile.md). `build.lua` works the sums out from one list of sittings.

Each file returns `{ snap, parts, live, kept, screens }`: what `story.screens` is given, and what it must give back as `{ id, key of the headline, keys of the sentences }`. `samples.lua` holds values for every wording.

| File | Moment |
|---|---|
| `day0`, `day1`, `day3` | Before any reading, after the first evening, after three |
| `week1`, `week2`, `week4` | Day 8, 15 and 29 |
| `quiet` | A week with next to nothing |
| `done` | A book was finished today |
| `full` | Like `week4`, on the day the type is new |
