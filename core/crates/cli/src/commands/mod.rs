pub mod base;
pub mod bench_learning;
pub mod context_eval;
pub mod eval;
pub mod query;
pub mod synth;

pub type CommandResult = Result<(), Box<dyn std::error::Error>>;

pub mod wubi;
