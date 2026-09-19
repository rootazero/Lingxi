pub mod pack;
pub mod query;

pub type CommandResult = Result<(), Box<dyn std::error::Error>>;
