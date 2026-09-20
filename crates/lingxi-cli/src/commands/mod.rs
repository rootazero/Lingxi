pub mod eval;
pub mod query;

pub type CommandResult = Result<(), Box<dyn std::error::Error>>;
