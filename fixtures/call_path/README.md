# Call Path Fixture

Stdio fixture for [Plan 032](../../docs/plans/032_bounded_call_paths_for_impact_analysis.md),
read by `tests/mcp_call_path_test.zig`.

- `units/` is the root. `start.zig:begin` reaches `finish.zig:arrive` in two
  calls through `middle.zig:relay`, and in three through `detour.zig:wander`
  and its local `stroll`. Every cross-file call goes through a local
  `@import` alias. `arrive` makes one unresolved call, `vanish()`, and nothing
  calls `finish.zig:elsewhere`.
- `edits/middle_without_call.zig` replaces `middle.zig` to break the shorter
  route, leaving the three-call route.
- `restart/before` and `restart/after` hold one file each, with different
  definition names in the same positions, so two server processes reach the
  same revision and the same ids for a different pair.
