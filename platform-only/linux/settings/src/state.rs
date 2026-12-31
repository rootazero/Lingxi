use crate::config::{Config, INVALID_TRIGGER, Tree, valid_trigger};
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Default)]
pub enum Phase {
    #[default]
    Ready,
    Reading,
    Saving,
    Saved,
    Failed(String),
    Unconfirmed(String),
}

#[derive(Clone, Debug, PartialEq, Default)]
pub struct Settings {
    pub latest: Config,
    // Per-field baseline at the first local edit, and the user's draft.
    edits: BTreeMap<String, (String, String)>,
    pub phase: Phase,
}

impl Settings {
    pub fn busy(&self) -> bool {
        matches!(self.phase, Phase::Reading | Phase::Saving)
    }
    pub fn modified(&self) -> bool {
        !self.edits.is_empty()
    }
    pub fn value(&self, key: &str) -> String {
        self.edits
            .get(key)
            .map(|(_, value)| value.clone())
            .or_else(|| self.latest.fields.get(key).map(|f| f.value.clone()))
            .unwrap_or_default()
    }
    pub fn edit(&mut self, key: &str, value: &str) {
        if self.locked() {
            return;
        }
        let Some(field) = self.latest.fields.get(key).filter(|field| field.editable()) else {
            return;
        };
        if value == field.value {
            self.edits.remove(key);
        } else {
            self.edits
                .entry(key.to_string())
                .or_insert_with(|| (field.value.clone(), String::new()))
                .1 = value.to_owned();
        }
        self.phase = Phase::Ready;
    }
    pub fn cancel(&mut self) {
        if !self.busy() {
            self.edits.clear();
            self.phase = Phase::Ready;
        }
    }
    pub fn read(&mut self, config: Config) {
        self.latest = config;
        self.edits.retain(|key, (_, value)| {
            !self
                .latest
                .fields
                .get(key)
                .is_some_and(|f| f.value == *value)
        });
        self.phase = Phase::Ready;
    }
    pub fn plan(&self) -> Result<Tree, String> {
        let mut values = self.latest.values.clone();
        for (key, (before, value)) in &self.edits {
            let field = self
                .latest
                .fields
                .get(key)
                .filter(|field| field.editable())
                .ok_or("配置说明已变化，请取消修改并重新读取")?;
            if field.value != *before {
                return Err(format!(
                    "{}已被其他程序修改，请取消修改并重新读取",
                    field.label
                ));
            }
            values.insert(key.clone(), field.encode(value)?);
        }
        if self.value("AuxiliaryEnabled") == "True"
            && !valid_trigger(&self.value("AuxiliaryTrigger"))
        {
            return Err(INVALID_TRIGGER.into());
        }
        Ok(values)
    }

    pub fn confirm(&mut self, expected: &Tree, result: Result<Config, String>) {
        match result {
            Ok(actual) if actual.matches(expected) => {
                self.read(actual);
                self.edits.clear();
                self.phase = Phase::Saved;
            }
            Ok(_) => {
                self.phase = Phase::Unconfirmed("回读结果不一致，未确认保存，请重新读取".into())
            }
            Err(reason) => {
                self.phase = Phase::Unconfirmed(format!("未确认保存，请重新读取：{reason}"))
            }
        }
    }

    pub fn locked(&self) -> bool {
        self.busy() || matches!(self.phase, Phase::Unconfirmed(_))
    }
    pub fn can_save(&self) -> bool {
        !self.locked() && self.modified() && self.plan().is_ok()
    }
}
