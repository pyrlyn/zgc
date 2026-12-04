const options = @import("gc_options");
pub const leakcheck = options.leakcheck;
pub const pool = options.pool;
pub const plain_malloc = options.plain_malloc;
// Preserve the default for external gc_options modules created before this option.
pub const perceus_generations = if (@hasDecl(options, "perceus_generations")) options.perceus_generations else true;
