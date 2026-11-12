use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;

fn default_version() -> u32 {
    1
}

fn default_input_scheme() -> String {
    "quanpin".to_owned()
}

fn default_true() -> bool {
    true
}

fn default_page_size() -> u8 {
    8
}

fn default_candidate_orientation() -> String {
    "horizontal".to_owned()
}

fn default_candidate_horizontal_width() -> u32 {
    398
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct DesktopConfig {
    #[serde(default = "default_version")]
    pub version: u32,
    #[serde(rename = "inputScheme", default = "default_input_scheme")]
    pub input_scheme: String,
    #[serde(rename = "jianpinEnabled", default = "default_true")]
    pub jianpin_enabled: bool,
    #[serde(default = "default_page_size")]
    pub page_size: u8,
    pub learning_paused: bool,
    #[serde(rename = "showPinyinInCandidates")]
    pub show_pinyin_in_candidates: bool,
    #[serde(
        rename = "candidateOrientation",
        default = "default_candidate_orientation"
    )]
    pub candidate_orientation: String,
    #[serde(
        rename = "candidateHorizontalWidth",
        default = "default_candidate_horizontal_width"
    )]
    pub candidate_horizontal_width: u32,
    #[serde(flatten)]
    pub fuzzy: FuzzyConfig,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

impl Default for DesktopConfig {
    fn default() -> Self {
        Self {
            version: default_version(),
            input_scheme: default_input_scheme(),
            jianpin_enabled: true,
            page_size: default_page_size(),
            learning_paused: false,
            show_pinyin_in_candidates: false,
            candidate_orientation: default_candidate_orientation(),
            candidate_horizontal_width: default_candidate_horizontal_width(),
            fuzzy: FuzzyConfig::default(),
            extra: BTreeMap::new(),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct FuzzyConfig {
    pub fuzzy_z_zh: bool,
    pub fuzzy_c_ch: bool,
    pub fuzzy_s_sh: bool,
    pub fuzzy_n_l: bool,
    pub fuzzy_f_h: bool,
    pub fuzzy_r_l: bool,
    pub fuzzy_an_ang: bool,
    pub fuzzy_en_eng: bool,
    pub fuzzy_in_ing: bool,
    pub fuzzy_ian_iang: bool,
    pub fuzzy_uan_uang: bool,
}
