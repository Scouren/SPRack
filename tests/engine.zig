//! The engine's tests, by what they are about (`tests/engine/`).

test {
    _ = @import("engine/cases.zig");
    _ = @import("engine/results.zig");
    _ = @import("engine/robustness.zig");
    _ = @import("engine/json.zig");
    _ = @import("engine/hdl.zig");
    _ = @import("engine/topology.zig");
    _ = @import("engine/statistics.zig");
    _ = @import("engine/sources.zig");
    _ = @import("engine/expressions.zig");
    _ = @import("engine/models.zig");
    _ = @import("engine/options.zig");
    _ = @import("engine/analyses.zig");
    _ = @import("engine/structure.zig");
    _ = @import("engine/grammar.zig");
    _ = @import("engine/devices.zig");
    _ = @import("engine/scripts.zig");
}
