//! Shared dictionary loading for querying, evaluation, and teaching.
use std::path::Path;

use engine::{Base, Dictionary};

pub fn open(dict: &Path, domain: Option<&Path>) -> Result<Base, Box<dyn std::error::Error>> {
    let mut base = Base::open(dict)?;
    if let Some(path) = domain {
        base = base.with_domain(Dictionary::open(path)?);
    }
    Ok(base)
}
