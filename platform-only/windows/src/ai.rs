use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::fmt;
use std::time::Instant;

pub const CLOUD_L2_FIELD_SCOPE: &str =
    "cloud-l2-v1:composition.keys,composition.candidates,context";
pub const CLOUD_L3_AUTO_SCOPE: &str = "cloud-l3-auto-v1:produced-sentence";
pub const CLOUD_REWRITE_SCOPE: &str = "cloud-rewrite-v1:produced-text";
const DEFAULT_CLOUD_ENDPOINT: &str = "https://api.deepseek.com";
const DEFAULT_CLOUD_MODEL: &str = "deepseek-flash";
const DEFAULT_LOCAL_ENDPOINT: &str = "http://127.0.0.1:1234/v1/chat/completions";
const DEFAULT_LOCAL_MODEL: &str = "local-model";
use crate::endpoint::{LocalEndpoint, MAX_ENDPOINT_BYTES};
const MAX_MODEL_BYTES: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ProviderPreference {
    Local,
    Cloud,
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AiResponseSpeed {
    #[default]
    Fast,
    Balanced,
    Deep,
}

#[derive(Clone, PartialEq, Eq)]
pub struct AiPreferences {
    pub master_enabled: bool,
    pub l2_enabled: bool,
    pub l3_auto_consent: bool,
    pub provider: ProviderPreference,
    pub replacement_slots: u8,
    pub local_endpoint: String,
    pub local_model: String,
    pub cloud_endpoint: String,
    pub cloud_model: String,
    pub response_speed: AiResponseSpeed,
    pub cloud_consent: Option<CloudConsentRecord>,
    cloud_api_key: Option<String>,
}

impl fmt::Debug for AiPreferences {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("AiPreferences")
            .field("master_enabled", &self.master_enabled)
            .field("l2_enabled", &self.l2_enabled)
            .field("l3_auto_consent", &self.l3_auto_consent)
            .field("provider", &self.provider)
            .field("replacement_slots", &self.replacement_slots)
            .field("local_model", &self.local_model)
            .field("cloud_origin", &cloud_origin(&self.cloud_endpoint))
            .field("cloud_model", &self.cloud_model)
            .field("response_speed", &self.response_speed)
            .field("has_cloud_key", &self.has_cloud_key())
            .field("has_cloud_consent", &self.cloud_consent.is_some())
            .finish()
    }
}

impl Default for AiPreferences {
    fn default() -> Self {
        Self {
            master_enabled: false,
            l2_enabled: false,
            l3_auto_consent: false,
            provider: ProviderPreference::Local,
            replacement_slots: 2,
            local_endpoint: DEFAULT_LOCAL_ENDPOINT.to_owned(),
            local_model: DEFAULT_LOCAL_MODEL.to_owned(),
            cloud_endpoint: DEFAULT_CLOUD_ENDPOINT.to_owned(),
            cloud_model: DEFAULT_CLOUD_MODEL.to_owned(),
            response_speed: AiResponseSpeed::default(),
            cloud_consent: None,
            cloud_api_key: None,
        }
    }
}

impl AiPreferences {
    fn migrate_deepseek_model(&mut self) {
        if self.cloud_model == "deepseek-chat"
            && cloud_origin(&self.cloud_endpoint).as_deref() == Some("https://api.deepseek.com")
        {
            self.cloud_model = DEFAULT_CLOUD_MODEL.to_owned();
        }
    }

    pub fn from_json(value: &Value) -> Result<Self, AiConfigError> {
        let object = value.as_object().ok_or(AiConfigError::InvalidShape)?;
        let mut result = Self::default();
        result.master_enabled = optional_bool(object, "ai_master_enabled", false)?;
        result.l2_enabled = optional_bool(object, "l2_enabled", false)?;
        result.l3_auto_consent = optional_bool(object, "l3_auto_consent", false)?;
        if let Some(value) = object.get("provider") {
            result.provider = serde_json::from_value(value.clone())
                .map_err(|_| AiConfigError::InvalidProvider)?;
        }
        if let Some(value) = object.get("l2_replacement_slots") {
            let slots = value.as_u64().ok_or(AiConfigError::InvalidSlots)?;
            result.replacement_slots =
                u8::try_from(slots).map_err(|_| AiConfigError::InvalidSlots)?;
            if !matches!(result.replacement_slots, 1 | 2) {
                return Err(AiConfigError::InvalidSlots);
            }
        }
        result.local_endpoint = optional_string(object, "localEndpoint", &result.local_endpoint)?;
        result.local_model = optional_string(object, "localModel", &result.local_model)?;
        result.cloud_endpoint = optional_string(object, "cloudEndpoint", &result.cloud_endpoint)?;
        result.cloud_model = optional_string(object, "cloudModel", &result.cloud_model)?;
        result.migrate_deepseek_model();
        if let Some(value) = object
            .get("ai_response_speed")
            .filter(|value| !value.is_null())
        {
            result.response_speed = serde_json::from_value(value.clone())
                .map_err(|_| AiConfigError::InvalidResponseSpeed)?;
        }
        result.cloud_api_key = optional_secret(object, "cloudApiKey")?.filter(|_| {
            let Some(target) = cloud_completion_endpoint(&result.cloud_endpoint) else {
                return false;
            };
            match object.get("cloudKeyTarget") {
                Some(value) => value.as_str() == Some(target.as_str()),
                None => legacy_cloud_target(&result.cloud_endpoint).as_deref() == Some(&target),
            }
        });
        result.cloud_consent = object
            .get("l2Consent")
            .filter(|value| !value.is_null())
            .map(|value| {
                serde_json::from_value::<CloudConsentRecord>(value.clone())
                    .map_err(|_| AiConfigError::InvalidConsent)
            })
            .transpose()?
            // Prove the legacy path once, before any edit can change its spelling.
            .and_then(|mut consent| {
                if consent.target.is_none() {
                    if !consent.matches_endpoint(&result.cloud_endpoint) {
                        return None;
                    }
                    consent.target = cloud_completion_endpoint(&result.cloud_endpoint);
                }
                Some(consent)
            });
        result.validate()?;
        Ok(result)
    }

    pub fn validate(&self) -> Result<(), AiConfigError> {
        validate_local_endpoint(&self.local_endpoint)
            .map_err(|_| AiConfigError::InvalidLocalEndpoint)?;
        validate_cloud_endpoint(&self.cloud_endpoint)
            .map_err(|_| AiConfigError::InvalidCloudEndpoint)?;
        if !valid_model(&self.local_model) {
            return Err(AiConfigError::InvalidLocalModel);
        }
        if !valid_model(&self.cloud_model) {
            return Err(AiConfigError::InvalidCloudModel);
        }
        if self
            .cloud_api_key
            .as_ref()
            .is_some_and(|key| !key.is_empty() && !valid_cloud_key(key))
        {
            return Err(AiConfigError::InvalidSecret);
        }
        if !matches!(self.replacement_slots, 1 | 2) {
            return Err(AiConfigError::InvalidSlots);
        }
        Ok(())
    }

    pub fn has_cloud_key(&self) -> bool {
        self.cloud_api_key
            .as_ref()
            .is_some_and(|value| !value.is_empty())
    }

    pub(crate) fn cloud_send_ready(&self) -> bool {
        self.master_enabled
            && self.l2_enabled
            && self.provider == ProviderPreference::Cloud
            && self.cloud_key().is_some()
            && self.cloud_consent.as_ref().is_some_and(|consent| {
                consent.granted
                    && consent.policy_revision != 0
                    && consent.matches_endpoint(&self.cloud_endpoint)
                    && consent.field_scope == CLOUD_L2_FIELD_SCOPE
            })
    }

    pub(crate) fn cloud_l3_grant_revision(&self) -> Option<u64> {
        self.cloud_consent
            .as_ref()
            .filter(|consent| {
                consent.granted
                    && consent.policy_revision != 0
                    && consent.matches_endpoint(&self.cloud_endpoint)
                    && consent.field_scope == CLOUD_L3_AUTO_SCOPE
            })
            .map(|consent| consent.policy_revision)
    }

    pub(crate) fn cloud_key(&self) -> Option<&str> {
        self.cloud_api_key
            .as_deref()
            .filter(|key| valid_cloud_key(key))
    }

    pub fn view(&self) -> AiPreferencesView {
        AiPreferencesView {
            master_enabled: self.master_enabled,
            l2_enabled: self.l2_enabled,
            l3_auto_consent: self.l3_auto_consent,
            provider: self.provider,
            replacement_slots: self.replacement_slots,
            local_endpoint: self.local_endpoint.clone(),
            local_model: self.local_model.clone(),
            cloud_endpoint: self.cloud_endpoint.clone(),
            cloud_model: self.cloud_model.clone(),
            response_speed: self.response_speed,
            has_cloud_key: self.has_cloud_key(),
            cloud_consent: self.cloud_consent.clone(),
        }
    }

    pub(crate) fn admit(
        &self,
        request: &AdmissionRequest,
        current: &AdmissionIdentity,
    ) -> Result<AdmissionPermit, DenialReason> {
        if !self.master_enabled || !self.l2_enabled {
            return Err(DenialReason::MasterDisabled);
        }
        if Instant::now() >= request.deadline {
            return Err(DenialReason::Expired);
        }
        if request.privacy != PrivacyFact::KnownNonSensitive {
            return Err(DenialReason::PrivacyUnknownOrSensitive);
        }
        if request.field_scope != CLOUD_L2_FIELD_SCOPE {
            return Err(DenialReason::WrongFieldScope);
        }
        if request.config_revision != current.config_revision
            || request.host_epoch != current.host_epoch
            || request.output_epoch != current.output_epoch
        {
            return Err(DenialReason::StaleIdentity);
        }
        if self.provider == ProviderPreference::Cloud {
            if self.cloud_key().is_none() {
                return Err(DenialReason::ProviderUnavailable);
            }
            let origin = cloud_origin(&self.cloud_endpoint).ok_or(DenialReason::InvalidEndpoint)?;
            if request.origin != origin {
                return Err(DenialReason::WrongOrigin);
            }
            if !self.cloud_consent.as_ref().is_some_and(|consent| {
                consent.granted
                    && consent.policy_revision != 0
                    && consent.matches_endpoint(&self.cloud_endpoint)
                    && consent.field_scope == CLOUD_L2_FIELD_SCOPE
            }) {
                return Err(DenialReason::ConsentRequired);
            }
            #[cfg(not(windows))]
            return Err(DenialReason::ProviderUnavailable);
        } else {
            if !current.local_transport_available {
                return Err(DenialReason::ProviderUnavailable);
            }
            if validate_local_endpoint(&self.local_endpoint).is_err() {
                return Err(DenialReason::InvalidEndpoint);
            }
            if request.origin != local_origin(&self.local_endpoint) {
                return Err(DenialReason::WrongOrigin);
            }
        }
        Ok(AdmissionPermit {
            config_revision: current.config_revision,
            host_epoch: current.host_epoch,
            output_epoch: current.output_epoch,
            cloud_consent_revision: if self.provider == ProviderPreference::Cloud {
                self.cloud_consent
                    .as_ref()
                    .map(|consent| consent.policy_revision)
            } else {
                None
            },
        })
    }

    pub(crate) fn set_cloud_key(&mut self, action: SecretUpdate) {
        match action {
            SecretUpdate::Keep => {}
            SecretUpdate::Replace(value) => self.cloud_api_key = Some(value),
            SecretUpdate::Clear => self.cloud_api_key = None,
        }
    }

    pub(crate) fn merge_into_json(&self, object: &mut Map<String, Value>) {
        object.insert(
            "ai_master_enabled".to_owned(),
            Value::Bool(self.master_enabled),
        );
        object.insert("l2_enabled".to_owned(), Value::Bool(self.l2_enabled));
        object.insert(
            "l3_auto_consent".to_owned(),
            Value::Bool(self.l3_auto_consent),
        );
        object.insert(
            "provider".to_owned(),
            serde_json::to_value(self.provider).expect("provider serializes"),
        );
        object.insert(
            "l2_replacement_slots".to_owned(),
            Value::from(self.replacement_slots),
        );
        object.insert(
            "localEndpoint".to_owned(),
            Value::String(self.local_endpoint.clone()),
        );
        object.insert(
            "localModel".to_owned(),
            Value::String(self.local_model.clone()),
        );
        object.insert(
            "cloudEndpoint".to_owned(),
            Value::String(self.cloud_endpoint.clone()),
        );
        object.insert(
            "cloudModel".to_owned(),
            Value::String(self.cloud_model.clone()),
        );
        object.insert(
            "ai_response_speed".to_owned(),
            serde_json::to_value(self.response_speed).expect("response speed serializes"),
        );
        object.insert(
            "cloudKeyTarget".to_owned(),
            self.cloud_api_key
                .as_ref()
                .and_then(|_| cloud_completion_endpoint(&self.cloud_endpoint))
                .map(Value::String)
                .unwrap_or(Value::Null),
        );
        object.insert(
            "cloudApiKey".to_owned(),
            self.cloud_api_key
                .clone()
                .map(Value::String)
                .unwrap_or(Value::Null),
        );
        object.insert(
            "l2Consent".to_owned(),
            self.cloud_consent
                .as_ref()
                .map(|v| serde_json::to_value(v).expect("consent serializes"))
                .unwrap_or(Value::Null),
        );
    }

    pub(crate) fn is_owned_key(key: &str) -> bool {
        matches!(
            key,
            "ai_master_enabled"
                | "l2_enabled"
                | "l3_auto_consent"
                | "provider"
                | "l2_replacement_slots"
                | "localEndpoint"
                | "localModel"
                | "cloudEndpoint"
                | "cloudModel"
                | "ai_response_speed"
                | "cloudKeyTarget"
                | "cloudApiKey"
                | "l2Consent"
        )
    }
}

pub trait AiRequestCancellation: Send + Sync {
    fn cancel(&self) -> Result<(), String>;
    fn wait_for_completion(&self) -> Result<(), String>;
}

#[derive(Clone, PartialEq, Eq, Serialize)]
pub struct AiPreferencesView {
    pub master_enabled: bool,
    pub l2_enabled: bool,
    pub l3_auto_consent: bool,
    pub provider: ProviderPreference,
    pub replacement_slots: u8,
    pub local_endpoint: String,
    pub local_model: String,
    pub cloud_endpoint: String,
    pub cloud_model: String,
    pub response_speed: AiResponseSpeed,
    pub has_cloud_key: bool,
    pub cloud_consent: Option<CloudConsentRecord>,
}

impl std::fmt::Debug for AiPreferencesView {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AiPreferencesView")
            .field("cloud_origin", &cloud_origin(&self.cloud_endpoint))
            .finish_non_exhaustive()
    }
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudConsentRecord {
    pub origin: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target: Option<String>,
    pub policy_revision: u64,
    pub field_scope: String,
    pub granted: bool,
}

impl std::fmt::Debug for CloudConsentRecord {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CloudConsentRecord")
            .field("cloud_origin", &cloud_origin(&self.origin))
            .finish_non_exhaustive()
    }
}

impl CloudConsentRecord {
    pub fn matches_endpoint(&self, endpoint: &str) -> bool {
        let Some(target) = cloud_completion_endpoint(endpoint) else {
            return false;
        };
        cloud_origin(endpoint).as_deref() == Some(&self.origin)
            && match &self.target {
                Some(saved) => *saved == target,
                None => {
                    legacy_cloud_target(endpoint).as_deref() == Some(&target)
                        && (target == format!("{}/v1/chat/completions", self.origin)
                            || target == format!("{}/chat/completions", self.origin))
                }
            }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub enum SecretUpdate {
    Keep,
    Replace(String),
    Clear,
}

impl fmt::Debug for SecretUpdate {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Keep => formatter.write_str("Keep"),
            Self::Replace(_) => formatter.write_str("Replace([redacted])"),
            Self::Clear => formatter.write_str("Clear"),
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct AiSettingsUpdate {
    pub master_enabled: bool,
    pub l2_enabled: bool,
    pub l3_auto_consent: bool,
    pub provider: ProviderPreference,
    pub replacement_slots: u8,
    pub local_endpoint: String,
    pub local_model: String,
    pub cloud_endpoint: String,
    pub cloud_model: String,
    pub response_speed: AiResponseSpeed,
    pub cloud_consent: Option<CloudConsentRecord>,
    pub cloud_key: SecretUpdate,
}

impl std::fmt::Debug for AiSettingsUpdate {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AiSettingsUpdate")
            .field("cloud_origin", &cloud_origin(&self.cloud_endpoint))
            .finish_non_exhaustive()
    }
}

impl AiSettingsUpdate {
    pub fn apply(self, preferences: &mut AiPreferences) -> Result<(), AiConfigError> {
        preferences.master_enabled = self.master_enabled;
        preferences.l2_enabled = self.l2_enabled;
        preferences.l3_auto_consent = self.l3_auto_consent;
        preferences.provider = self.provider;
        preferences.replacement_slots = self.replacement_slots;
        preferences.local_endpoint = self.local_endpoint.trim().to_owned();
        preferences.local_model = self.local_model.trim().to_owned();
        let target_changed = cloud_completion_endpoint(&preferences.cloud_endpoint)
            != cloud_completion_endpoint(&self.cloud_endpoint);
        preferences.cloud_endpoint = self.cloud_endpoint.trim_matches(' ').to_owned();
        preferences.cloud_model = self.cloud_model.trim().to_owned();
        preferences.migrate_deepseek_model();
        preferences.response_speed = self.response_speed;
        preferences.cloud_consent = if target_changed {
            None
        } else {
            self.cloud_consent
        };
        let cloud_key = match self.cloud_key {
            SecretUpdate::Replace(value) => {
                let key = value.trim_matches(|c: char| c.is_ascii_whitespace());
                if !valid_cloud_key(key) {
                    return Err(AiConfigError::InvalidSecret);
                }
                SecretUpdate::Replace(key.to_owned())
            }
            SecretUpdate::Keep if target_changed => SecretUpdate::Clear,
            action => action,
        };
        preferences.set_cloud_key(cloud_key);
        preferences.validate()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AiConfigError {
    InvalidShape,
    InvalidProvider,
    InvalidResponseSpeed,
    InvalidSlots,
    InvalidEndpoint,
    InvalidLocalEndpoint,
    InvalidCloudEndpoint,
    InvalidLocalModel,
    InvalidCloudModel,
    InvalidSecret,
    InvalidConsent,
}

impl AiConfigError {
    pub(crate) fn settings_message(&self) -> &'static str {
        match self {
            Self::InvalidLocalEndpoint => {
                "本地 URL 无效；请使用回环地址，例如 http://127.0.0.1:1234/v1/chat/completions。"
            }
            Self::InvalidCloudEndpoint => {
                "云端 URL 无效，请使用 HTTPS 或回环 IP，密钥请填入 Key 栏。"
            }
            Self::InvalidLocalModel => "本地模型名称无效；请填写服务提供的模型 ID。",
            Self::InvalidCloudModel => "云端模型名称无效；请填写服务提供的模型 ID。",
            Self::InvalidSecret => {
                "API 密钥格式无效；请粘贴原始密钥，不要加 Bearer 前缀或在密钥中插入空格。"
            }
            Self::InvalidSlots => "AI 替换槽位只能设为 1 或 2。",
            Self::InvalidResponseSpeed => "AI 响应速度无效。",
            _ => "AI 设置无效。",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PrivacyFact {
    KnownNonSensitive,
    Sensitive,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdmissionRequest {
    pub origin: String,
    pub field_scope: String,
    pub privacy: PrivacyFact,
    pub config_revision: u64,
    pub host_epoch: u64,
    pub output_epoch: u64,
    pub deadline: Instant,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct AdmissionIdentity {
    pub config_revision: u64,
    pub host_epoch: u64,
    pub output_epoch: u64,
    pub local_transport_available: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdmissionPermit {
    config_revision: u64,
    host_epoch: u64,
    output_epoch: u64,
    cloud_consent_revision: Option<u64>,
}

impl AdmissionPermit {
    pub fn identity(&self) -> (u64, u64, u64) {
        (self.config_revision, self.host_epoch, self.output_epoch)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DenialReason {
    AdmissionClosed,
    MasterDisabled,
    Expired,
    PrivacyUnknownOrSensitive,
    WrongFieldScope,
    StaleIdentity,
    ProviderUnavailable,
    InvalidEndpoint,
    WrongOrigin,
    ConsentRequired,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct L3AutomaticAdmissionRequest {
    pub provider_scope: String,
    pub config_revision: u64,
    pub host_epoch: u64,
    pub output_epoch: u64,
    pub deadline: Instant,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum L3AutomaticDenialReason {
    AdmissionClosed,
    MasterDisabled,
    ConsentRequired,
    WrongProviderScope,
    Expired,
    StaleIdentity,
    ProviderUnavailable,
    InvalidEndpoint,
    CloudGrantRequired,
    NoEligibleProof,
    ReadbackMismatch,
}

fn optional_bool(
    object: &Map<String, Value>,
    key: &str,
    default: bool,
) -> Result<bool, AiConfigError> {
    object.get(key).map_or(Ok(default), |value| {
        value.as_bool().ok_or(AiConfigError::InvalidShape)
    })
}

fn optional_string(
    object: &Map<String, Value>,
    key: &str,
    default: &str,
) -> Result<String, AiConfigError> {
    object.get(key).map_or_else(
        || Ok(default.to_owned()),
        |value| {
            value
                .as_str()
                .map(str::to_owned)
                .ok_or(AiConfigError::InvalidShape)
        },
    )
}

fn optional_secret(
    object: &Map<String, Value>,
    key: &str,
) -> Result<Option<String>, AiConfigError> {
    object.get(key).map_or(Ok(None), |value| {
        if value.is_null() {
            Ok(None)
        } else {
            value
                .as_str()
                .map(|s| Some(s.to_owned()))
                .ok_or(AiConfigError::InvalidSecret)
        }
    })
}

pub(crate) fn valid_model(model: &str) -> bool {
    !model.is_empty() && model.len() <= MAX_MODEL_BYTES && !model.chars().any(char::is_control)
}

// Old Windows builds expanded only the root and paths ending in /v1.
fn legacy_cloud_target(endpoint: &str) -> Option<String> {
    if endpoint
        .chars()
        .any(|c| c.is_whitespace() || c.is_control())
    {
        return None;
    }
    let address = endpoint.strip_prefix("https://")?;
    if address.contains(['?', '@']) {
        return None;
    }
    let origin = cloud_origin(endpoint)?;
    let path = address.find('/').map_or("", |index| &address[index..]);
    Some(match path.trim_end_matches('/') {
        "" if path.len() <= 1 => format!("{origin}/v1/chat/completions"),
        base if base.ends_with("/v1") => format!("{origin}{base}/chat/completions"),
        _ => format!("{origin}{path}"),
    })
}

#[cfg(any(windows, test))]
#[derive(PartialEq, Eq)]
pub(crate) enum CloudPreset {
    DeepSeek,
    MiniMax,
}

#[cfg(any(windows, test))]
impl AiPreferences {
    pub(crate) fn cloud_preset(&self) -> Option<CloudPreset> {
        match LocalEndpoint::parse_cloud(&self.cloud_endpoint).ok()?.host.as_str() {
            "api.deepseek.com" => Some(CloudPreset::DeepSeek),
            "api.minimaxi.com" => Some(CloudPreset::MiniMax),
            _ => None,
        }
    }

    pub(crate) fn cloud_body(&self, messages: Value, tokens: usize) -> Value {
        let mut body = serde_json::json!({"model":self.cloud_model,"messages":messages,"stream":false});
        if self.cloud_preset().is_some() {
            body["temperature"] = Value::from(0);
            body["max_tokens"] = Value::from(tokens);
        }
        body
    }
}

#[cfg(any(windows, test))]
pub(crate) fn unwrap_json_fence(content: &str) -> &str {
    let text = content.trim();
    let Some((first, rest)) = text.split_once('\n') else { return content };
    if !matches!(first.strip_suffix('\r').unwrap_or(first), "```" | "```json")
        || text.contains(['\u{b}', '\u{c}', '\u{85}', '\u{2028}', '\u{2029}'])
        || text.split_inclusive('\n').any(|line| line.strip_suffix("\r\n").unwrap_or(line).contains('\r'))
    {
        return content;
    }
    rest.strip_suffix("\n```").map(str::trim).unwrap_or(content)
}

pub fn cloud_completion_endpoint(endpoint: &str) -> Option<String> {
    let address = LocalEndpoint::parse_cloud(endpoint).ok()?;
    Some(address.origin() + &address.path)
}

pub fn cloud_models_endpoint(endpoint: &str) -> Option<String> {
    let address = LocalEndpoint::parse_cloud(endpoint).ok()?;
    let (path, query) = address
        .path
        .split_at(address.path.find('?').unwrap_or(address.path.len()));
    Some(format!(
        "{}{}/models{}",
        address.origin(),
        path.strip_suffix("/chat/completions")?,
        query
    ))
}

pub(crate) fn validate_local_endpoint(endpoint: &str) -> Result<(), AiConfigError> {
    if endpoint.len() > MAX_ENDPOINT_BYTES
        || endpoint.chars().any(char::is_control)
        || endpoint.contains('@')
        || endpoint.contains('#')
        || endpoint.contains('?')
    {
        return Err(AiConfigError::InvalidEndpoint);
    }
    let rest = endpoint
        .strip_prefix("http://")
        .ok_or(AiConfigError::InvalidEndpoint)?;
    let (authority, path) = rest.split_once('/').ok_or(AiConfigError::InvalidEndpoint)?;
    if path != "v1/chat/completions" {
        return Err(AiConfigError::InvalidEndpoint);
    }
    let address = authority
        .parse::<std::net::SocketAddr>()
        .map_err(|_| AiConfigError::InvalidEndpoint)?;
    if !matches!(address.ip(), std::net::IpAddr::V4(ip) if ip.is_loopback() && ip.octets() == [127, 0, 0, 1])
        && !matches!(address.ip(), std::net::IpAddr::V6(ip) if ip.is_loopback())
    {
        return Err(AiConfigError::InvalidEndpoint);
    }
    Ok(())
}

pub(crate) fn valid_cloud_key(key: &str) -> bool {
    !key.is_empty() && key.len() <= 4096 && key.bytes().all(|byte| (0x21..=0x7e).contains(&byte))
}

pub fn cloud_origin(endpoint: &str) -> Option<String> {
    Some(LocalEndpoint::parse_cloud(endpoint).ok()?.origin())
}

pub(crate) fn validate_cloud_endpoint(endpoint: &str) -> Result<(), AiConfigError> {
    LocalEndpoint::parse_cloud(endpoint)
        .map(|_| ())
        .map_err(|_| AiConfigError::InvalidEndpoint)
}

fn local_origin(endpoint: &str) -> String {
    let authority = endpoint
        .strip_prefix("http://")
        .unwrap_or_default()
        .split('/')
        .next()
        .unwrap_or_default();
    format!("http://{authority}")
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn fence_line_breaks_are_limited_to_lf_and_crlf() {
        for separator in ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}", "\r\r\n"] {
            for tag in ["```json", "```"] {
                let text = format!("{tag}{separator}{{}}{separator}```");
                let expected = if matches!(separator, "\n" | "\r\n") { "{}" } else { &text };
                assert_eq!(unwrap_json_fence(&text), expected);
            }
        }
    }

    #[test]
    fn chat_parameters_and_fences_are_scoped_to_cloud() {
        let mut prefs = AiPreferences::default();
        let messages = serde_json::json!([{"role":"user","content":"hello"}]);
        for model in ["deepseek-chat", "minimax-text-01", "o3", "reasoning"] {
            prefs.cloud_endpoint = "https://api.deepseek.com.example/v1".into();
            prefs.cloud_model = model.into();
            assert_eq!(prefs.cloud_body(messages.clone(), 1024), serde_json::json!({"model":model,"messages":messages,"stream":false}));
        }
        for host in ["API.MINIMAXI.COM", "api.deepseek.com"] {
            prefs.cloud_endpoint = format!("https://{host}:8443/team");
            assert_eq!(prefs.cloud_body(messages.clone(), 1024), serde_json::json!({"model":"reasoning","messages":messages,"stream":false,"temperature":0,"max_tokens":1024}));
        }
        for text in ["```json\n{}\n```", "```\n{}\n```"] {
            assert_eq!(unwrap_json_fence(text), "{}");
        }
        for text in ["说明\n```json\n{}\n```", "```json\n{}\n```\n说明", "```json\n```json\n{}\n```\n```", "```json\n{}"] {
            assert!(serde_json::from_str::<Value>(unwrap_json_fence(text)).is_err());
        }
    }

    #[test]
    fn default_and_retired_official_deepseek_model_use_flash() {
        assert_eq!(AiPreferences::default().cloud_model, "deepseek-flash");
        for (endpoint, model, expected) in [
            (DEFAULT_CLOUD_ENDPOINT, "deepseek-chat", "deepseek-flash"),
            (DEFAULT_CLOUD_ENDPOINT, "deepseek-v4-pro", "deepseek-v4-pro"),
            (
                "https://api.example.com/v1/chat/completions",
                "deepseek-chat",
                "deepseek-chat",
            ),
        ] {
            let prefs = AiPreferences::from_json(&serde_json::json!({
                "cloudEndpoint": endpoint,
                "cloudModel": model,
            }))
            .unwrap();
            assert_eq!(prefs.cloud_model, expected);
            assert!(!prefs.cloud_send_ready());
        }
    }

    #[test]
    fn cloud_key_binding_vectors() {
        let rows: Vec<Value> =
            serde_json::from_str(include_str!("../../../testdata/cloud-key-bindings.json"))
                .unwrap();
        for row in rows {
            let prefs = AiPreferences::from_json(&row["config"]).unwrap();
            assert_eq!(prefs.has_cloud_key(), row["usable"].as_bool().unwrap());
            assert_eq!(prefs.cloud_model, "example");
        }
    }

    #[test]
    fn cloud_key_migration_checks_original_authority() {
        for (endpoint, usable) in [
            (" https://example.org", false),
            ("https://example.org ", false),
            ("HTTPS://example.org", false),
            ("https://EXAMPLE.org:443", true),
        ] {
            let source = serde_json::json!({"cloudEndpoint":endpoint,"cloudApiKey":"fixture"});
            assert_eq!(
                AiPreferences::from_json(&source).unwrap().has_cloud_key(),
                usable
            );
        }
    }

    #[test]
    fn cloud_key_migration_requires_the_same_request_target() {
        for (suffix, valid) in [
            ("", true),
            ("/", true),
            ("/v1/", true),
            ("/team/v1", true),
            ("/team/chat/completions", true),
            ("/team", false),
            ("/team/", false),
            ("/team/chat/completions/", false),
            ("/team?v=1", false),
        ] {
            let input = format!("https://example.org{suffix}");
            let mut source = serde_json::json!({"cloudEndpoint":input, "cloudApiKey":"fixture"});
            let preferences = AiPreferences::from_json(&source).unwrap();
            assert_eq!(preferences.has_cloud_key(), valid, "{suffix}");
            assert_eq!(source["cloudApiKey"], "fixture");
            let mut saved = source.as_object().unwrap().clone();
            preferences.merge_into_json(&mut saved);
            assert_eq!(saved["cloudApiKey"].is_string(), valid);
            assert_eq!(
                saved.get("cloudKeyTarget").and_then(Value::as_str),
                cloud_completion_endpoint(&input)
                    .as_deref()
                    .filter(|_| valid)
            );
            source["cloudKeyTarget"] =
                Value::String("https://example.org/other/chat/completions".into());
            assert!(!AiPreferences::from_json(&source).unwrap().has_cloud_key());
            source["cloudKeyTarget"] = Value::Null;
            assert!(!AiPreferences::from_json(&source).unwrap().has_cloud_key());
        }
    }

    #[test]
    fn cloud_diagnostics_hide_paths_queries_and_secrets() {
        let endpoint = "https://example.org/private-route?q=private-query";
        let mut prefs = AiPreferences::default();
        let update = AiSettingsUpdate {
            master_enabled: true,
            l2_enabled: true,
            l3_auto_consent: false,
            provider: ProviderPreference::Cloud,
            replacement_slots: prefs.replacement_slots,
            local_endpoint: prefs.local_endpoint.clone(),
            local_model: prefs.local_model.clone(),
            cloud_endpoint: endpoint.into(),
            cloud_model: "test".into(),
            response_speed: AiResponseSpeed::Fast,
            cloud_consent: None,
            cloud_key: SecretUpdate::Replace("private-secret".into()),
        };
        let diagnostic = format!("{update:?}");
        update.apply(&mut prefs).unwrap();
        let consent = CloudConsentRecord {
            origin: "https://example.org".into(),
            target: cloud_completion_endpoint(endpoint),
            policy_revision: 1,
            field_scope: "scope".into(),
            granted: true,
        };
        prefs.cloud_consent = Some(consent.clone());
        for text in [
            diagnostic,
            format!("{prefs:?}"),
            format!("{:?}", prefs.view()),
            format!("{consent:?}"),
        ] {
            assert!(!text.contains("private-"));
        }
    }

    #[test]
    fn save_and_reload_preserve_cloud_url_entered_by_user() {
        for input in [
            "https://api.deepseek.com",
            " https://api.deepseek.com/ ",
            "https://api.deepseek.com/v1/",
            "https://api.example.com/api/v1",
            "https://api.deepseek.com/v1/chat/completions",
            "https://api.example.com/custom/chat/completions",
        ] {
            let mut preferences = AiPreferences::default();
            AiSettingsUpdate {
                master_enabled: true,
                l2_enabled: true,
                l3_auto_consent: false,
                provider: ProviderPreference::Cloud,
                replacement_slots: preferences.replacement_slots,
                local_endpoint: preferences.local_endpoint.clone(),
                local_model: preferences.local_model.clone(),
                cloud_endpoint: input.into(),
                cloud_model: "  example-chat  ".into(),
                response_speed: AiResponseSpeed::Fast,
                cloud_consent: None,
                cloud_key: SecretUpdate::Replace(" synthetic-canary\r\n".into()),
            }
            .apply(&mut preferences)
            .unwrap();
            assert_eq!(preferences.cloud_endpoint, input.trim());
            let mut saved = Map::new();
            preferences.merge_into_json(&mut saved);
            assert_eq!(
                saved["cloudKeyTarget"].as_str(),
                cloud_completion_endpoint(input).as_deref()
            );
            let reloaded = AiPreferences::from_json(&Value::Object(saved)).unwrap();
            assert!(reloaded.has_cloud_key());
            assert_eq!(reloaded.cloud_endpoint, input.trim());
            assert_eq!(preferences.cloud_model, "example-chat");
            assert!(preferences.cloud_key() == Some("synthetic-canary"));
            assert!(!preferences.cloud_send_ready());
        }
    }

    #[test]
    fn cloud_grant_admits_only_current_safe_origin_scope_and_nonzero_revision() {
        let preferences = AiPreferences::from_json(&serde_json::json!({
            "ai_master_enabled": true, "l2_enabled": true, "provider": "cloud",
            "cloudApiKey": "synthetic-cloud-canary",
            "l2Consent": {"origin":"https://api.deepseek.com", "policyRevision": 7,
                "fieldScope": CLOUD_L2_FIELD_SCOPE, "granted": true}
        }))
        .unwrap();
        let current = AdmissionIdentity {
            local_transport_available: true,
            ..Default::default()
        };
        let request = AdmissionRequest {
            origin: "https://api.deepseek.com".into(),
            field_scope: CLOUD_L2_FIELD_SCOPE.into(),
            privacy: PrivacyFact::KnownNonSensitive,
            config_revision: 0,
            host_epoch: 0,
            output_epoch: 0,
            deadline: Instant::now() + Duration::from_secs(5),
        };
        let admission = preferences.admit(&request, &current);
        #[cfg(windows)]
        assert!(admission.is_ok());
        #[cfg(not(windows))]
        assert_eq!(admission, Err(DenialReason::ProviderUnavailable));
        for mutation in 0..5 {
            let mut invalid = preferences.clone();
            let consent = invalid.cloud_consent.as_mut().unwrap();
            match mutation {
                0 => consent.granted = false,
                1 => consent.policy_revision = 0,
                2 => consent.origin = "https://other.example".into(),
                3 => consent.field_scope = "other".into(),
                _ => invalid.cloud_api_key = None,
            }
            let expected = if invalid.cloud_api_key.is_none() {
                DenialReason::ProviderUnavailable
            } else {
                DenialReason::ConsentRequired
            };
            assert_eq!(invalid.admit(&request, &current), Err(expected));
        }
    }

    #[test]
    fn cloud_validation_refuses_authority_and_header_injection() {
        for endpoint in [
            "https://bad\\host/v1/chat/completions",
            "https://bad%2fhost/x",
            "https://host:+443/x",
            "https://host:0/x",
            "https://api.deepseek.com/\r\n",
            "https://[::gg]/x",
        ] {
            assert!(validate_cloud_endpoint(endpoint).is_err(), "{endpoint}");
        }
        for secret in ["bad\r\nInjected: value", "bad\0key", "bad\tkey"] {
            assert!(AiPreferences::from_json(&serde_json::json!({"cloudApiKey":secret})).is_err());
        }
    }

    #[test]
    fn preferences_default_off_without_a_stored_secret_or_send_grant() {
        let preferences = AiPreferences::default();
        assert!(!preferences.master_enabled);
        assert!(!preferences.l2_enabled);
        assert!(!preferences.l3_auto_consent);
        assert_eq!(preferences.provider, ProviderPreference::Local);
        assert_eq!(preferences.replacement_slots, 2);
        assert!(!preferences.has_cloud_key());
        assert!(preferences.cloud_consent.is_none());
    }

    #[test]
    fn redacted_view_and_debug_never_expose_the_saved_key() {
        let preferences = AiPreferences::from_json(&serde_json::json!({
            "cloudApiKey": "fixture-marker-secret",
            "ai_master_enabled": true
        }))
        .unwrap();
        let view = preferences.view();
        assert!(view.has_cloud_key);
        assert!(!format!("{preferences:?}").contains("fixture-marker-secret"));
        assert!(!format!("{view:?}").contains("fixture-marker-secret"));
        assert!(!serde_json::to_string(&view)
            .unwrap()
            .contains("fixture-marker-secret"));
    }

    #[test]
    fn admission_requires_current_identity_and_known_safe_privacy() {
        let mut preferences = AiPreferences::default();
        preferences.master_enabled = true;
        preferences.l2_enabled = true;
        let current = AdmissionIdentity {
            config_revision: 4,
            host_epoch: 5,
            output_epoch: 6,
            local_transport_available: true,
        };
        let request = AdmissionRequest {
            origin: "http://127.0.0.1:1234".to_owned(),
            field_scope: CLOUD_L2_FIELD_SCOPE.to_owned(),
            privacy: PrivacyFact::KnownNonSensitive,
            config_revision: 4,
            host_epoch: 5,
            output_epoch: 6,
            deadline: Instant::now() + Duration::from_secs(5),
        };
        assert!(preferences.admit(&request, &current).is_ok());
        let mut wrong_origin = request.clone();
        wrong_origin.origin = "http://127.0.0.1:1235".to_owned();
        assert_eq!(
            preferences.admit(&wrong_origin, &current),
            Err(DenialReason::WrongOrigin)
        );
        let mut wrong_scope = request.clone();
        wrong_scope.field_scope = "other".to_owned();
        assert_eq!(
            preferences.admit(&wrong_scope, &current),
            Err(DenialReason::WrongFieldScope)
        );
        let mut stale = request.clone();
        stale.config_revision = 3;
        assert_eq!(
            preferences.admit(&stale, &current),
            Err(DenialReason::StaleIdentity)
        );
        let mut expired = request.clone();
        expired.deadline = Instant::now();
        assert_eq!(
            preferences.admit(&expired, &current),
            Err(DenialReason::Expired)
        );
        let mut sensitive = request.clone();
        sensitive.privacy = PrivacyFact::Sensitive;
        assert_eq!(
            preferences.admit(&sensitive, &current),
            Err(DenialReason::PrivacyUnknownOrSensitive)
        );
        let mut invalid_endpoint = preferences.clone();
        invalid_endpoint.local_endpoint = "http://localhost:1234/v1/chat/completions".to_owned();
        assert_eq!(
            invalid_endpoint.admit(&request, &current),
            Err(DenialReason::InvalidEndpoint)
        );
        let mut unknown_privacy = request.clone();
        unknown_privacy.privacy = PrivacyFact::Unknown;
        assert_eq!(
            preferences.admit(&unknown_privacy, &current),
            Err(DenialReason::PrivacyUnknownOrSensitive)
        );
        preferences.provider = ProviderPreference::Cloud;
        assert_eq!(
            preferences.admit(&request, &current),
            Err(DenialReason::ProviderUnavailable)
        );
    }

    #[test]
    fn cloud_endpoint_vectors() {
        for (index, row) in include_str!("../../../testdata/cloud-endpoints.tsv")
            .lines()
            .enumerate()
        {
            let (raw, expected) = row.split_once('\t').unwrap();
            let actual = cloud_completion_endpoint(raw);
            assert!(
                cloud_models_endpoint(raw)
                    == (expected != "-").then(|| expected.replace("/chat/completions", "/models")),
                "models vector {index}"
            );
            assert!(
                actual.as_deref() == (expected != "-").then_some(expected),
                "vector {index}"
            );
        }
    }

    #[test]
    fn cloud_endpoint_edits_revoke_grants_even_with_a_retyped_key() {
        let initial = AiPreferences::from_json(&serde_json::json!({
            "ai_master_enabled": true, "l2_enabled": true, "provider": "cloud",
            "cloudApiKey": "synthetic", "l2Consent": {"origin": DEFAULT_CLOUD_ENDPOINT,
            "target": cloud_completion_endpoint(DEFAULT_CLOUD_ENDPOINT),
            "policyRevision": 1, "fieldScope": CLOUD_L2_FIELD_SCOPE, "granted": true}
        }))
        .unwrap();
        assert!(initial.cloud_send_ready());
        assert!(initial.cloud_l3_grant_revision().is_none());
        for suffix in ["/v1", ":8443", "/team", "?version=2"] {
            for replace in [false, true] {
                let mut settings = initial.clone();
                AiSettingsUpdate {
                    master_enabled: true,
                    l2_enabled: true,
                    l3_auto_consent: false,
                    provider: ProviderPreference::Cloud,
                    replacement_slots: settings.replacement_slots,
                    local_endpoint: settings.local_endpoint.clone(),
                    local_model: settings.local_model.clone(),
                    cloud_endpoint: format!("{DEFAULT_CLOUD_ENDPOINT}{suffix}"),
                    cloud_model: "other-model".into(),
                    response_speed: AiResponseSpeed::Fast,
                    cloud_consent: settings.cloud_consent.clone(),
                    cloud_key: if replace {
                        SecretUpdate::Replace("synthetic".into())
                    } else {
                        SecretUpdate::Keep
                    },
                }
                .apply(&mut settings)
                .unwrap();
                let equivalent = suffix == "/v1";
                assert_eq!(settings.has_cloud_key(), equivalent || replace);
                assert_eq!(settings.cloud_consent.is_some(), equivalent);
                assert_eq!(settings.cloud_send_ready(), equivalent);
                let mut saved = Map::new();
                settings.merge_into_json(&mut saved);
                let saved = AiPreferences::from_json(&Value::Object(saved)).unwrap();
                assert_eq!(saved.cloud_send_ready(), equivalent);
                assert_eq!(saved.has_cloud_key(), equivalent || replace);
            }
        }
    }

    #[test]
    fn legacy_consent_cannot_revive_after_rekey_and_reload() {
        let origin = "https://example.org";
        let target = format!("{origin}/v1/chat/completions");
        for (suffix, equivalent) in [
            ("", true),
            ("/v1/", true),
            ("/v1/chat/completions", true),
            ("/v1/chat/completions/", false),
            ("/v1/chat/completions//", false),
        ] {
            let mut saved = serde_json::json!({
                "ai_master_enabled": true, "l2_enabled": true, "provider": "cloud",
                "cloudEndpoint": format!("{origin}{suffix}"), "cloudApiKey": "synthetic",
                "l2Consent": {"origin": origin, "policyRevision": 1,
                    "fieldScope": CLOUD_L2_FIELD_SCOPE, "granted": true}
            });
            let mut settings = AiPreferences::from_json(&saved).unwrap();
            assert_eq!(settings.cloud_send_ready(), equivalent, "{suffix}");
            for endpoint in [settings.cloud_endpoint.clone(), target.clone()] {
                AiSettingsUpdate {
                    master_enabled: true,
                    l2_enabled: true,
                    l3_auto_consent: false,
                    provider: ProviderPreference::Cloud,
                    replacement_slots: settings.replacement_slots,
                    local_endpoint: settings.local_endpoint.clone(),
                    local_model: settings.local_model.clone(),
                    cloud_endpoint: endpoint,
                    cloud_model: settings.cloud_model.clone(),
                    response_speed: settings.response_speed,
                    cloud_consent: settings.cloud_consent.clone(),
                    cloud_key: SecretUpdate::Replace("replacement".into()),
                }
                .apply(&mut settings)
                .unwrap();
                settings.merge_into_json(saved.as_object_mut().unwrap());
                settings = AiPreferences::from_json(&saved).unwrap();
                assert!(settings.has_cloud_key());
                assert_eq!(settings.cloud_send_ready(), equivalent, "{suffix}");
                assert_eq!(settings.cloud_consent.is_some(), equivalent, "{suffix}");
            }
            saved["l2Consent"] = serde_json::json!({
                "origin": origin, "target": target, "policyRevision": 2,
                "fieldScope": CLOUD_L2_FIELD_SCOPE, "granted": true
            });
            assert!(AiPreferences::from_json(&saved).unwrap().cloud_send_ready());
        }
    }

    #[test]
    fn equivalent_legacy_consent_survives_rewriting_the_endpoint() {
        let origin = "https://example.org";
        let target = format!("{origin}/v1/chat/completions");
        for cloud_key in [SecretUpdate::Keep, SecretUpdate::Replace("new".into())] {
            let mut saved = serde_json::json!({
                "ai_master_enabled": true, "l2_enabled": true, "provider": "cloud",
                "cloudEndpoint": format!("{origin}/v1"), "cloudApiKey": "synthetic",
                "l2Consent": {"origin": origin, "policyRevision": 1,
                    "fieldScope": CLOUD_L2_FIELD_SCOPE, "granted": true}
            });
            let mut settings = AiPreferences::from_json(&saved).unwrap();
            assert!(settings.cloud_send_ready());
            AiSettingsUpdate {
                master_enabled: true,
                l2_enabled: true,
                l3_auto_consent: false,
                provider: ProviderPreference::Cloud,
                replacement_slots: settings.replacement_slots,
                local_endpoint: settings.local_endpoint.clone(),
                local_model: settings.local_model.clone(),
                cloud_endpoint: format!("{target}/"),
                cloud_model: settings.cloud_model.clone(),
                response_speed: settings.response_speed,
                cloud_consent: settings.cloud_consent.clone(),
                cloud_key,
            }
            .apply(&mut settings)
            .unwrap();
            assert!(settings.cloud_send_ready());
            settings.merge_into_json(saved.as_object_mut().unwrap());
            assert_eq!(saved["l2Consent"]["target"], target);
            assert!(AiPreferences::from_json(&saved).unwrap().cloud_send_ready());
        }
    }

    #[test]
    fn cloud_endpoint_change_invalidates_legacy_grant() {
        let mut settings = AiPreferences::from_json(&serde_json::json!({
            "ai_master_enabled": true, "l2_enabled": true, "provider": "cloud",
            "cloudApiKey": "synthetic", "l2Consent": {"origin": DEFAULT_CLOUD_ENDPOINT,
            "policyRevision": 1, "fieldScope": CLOUD_L2_FIELD_SCOPE, "granted": true}
        }))
        .unwrap();
        assert!(settings.cloud_send_ready());
        settings.cloud_endpoint = format!("{DEFAULT_CLOUD_ENDPOINT}/team/v1");
        assert!(!settings.cloud_send_ready());
    }
}
