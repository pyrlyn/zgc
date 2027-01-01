const options = @import("gc_options");
pub const leakcheck = options.leakcheck;
pub const pool = options.pool;
pub const plain_malloc = options.plain_malloc;
// Preserve the default for external gc_options modules created before this option.
pub const perceus_generations = if (@hasDecl(options, "perceus_generations")) options.perceus_generations else true;

// Existing embedders need not add this option to their gc_options module.
pub const epoch_spindle = if (@hasDecl(options, "epoch_spindle")) options.epoch_spindle else false;
