//! Rewriting the names of an expression: parameters renamed (`rename`).

const std = @import("std");
const tree = @import("tree");
const Allocator = std.mem.Allocator;

/// `text` with each word `renames` names written as its new name, where the
/// word is a parameter: not the name of a call, and not a node or a branch
/// inside a probe (`v()`, `i()`, `vdb()`, `id()`: `argSpace`). `hit` gets
/// each word renamed. The same slice when there is none.
pub fn rename(
    arena: Allocator,
    text: []const u8,
    renames: anytype,
    hit: *std.ArrayList([]const u8),
) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    var it: tree.Names = .{ .text = text };
    while (it.next()) |n| {
        std.debug.assert(copied <= n.from);
        // A mark goes with the name it marked: the new one is no variable's.
        const to = renames.get(n.word) orelse continue;
        try out.appendSlice(arena, text[copied..n.from]);
        try out.appendSlice(arena, to);
        try hit.append(arena, n.word);
        copied = n.to;
    }
    if (copied == 0) return text;
    try out.appendSlice(arena, text[copied..]);
    return out.items;
}
