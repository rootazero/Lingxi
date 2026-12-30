//! Explicit settings checks carry neither input text nor feature consent.
use crate::ai::{cloud_completion_endpoint, valid_cloud_key, AiPreferences, SecretUpdate};
use serde_json::{json, Value};

const MANUAL: &str = "无法获取模型列表，请直接手填模型 ID。";
const KEY: &str = "请核对当前地址的密钥及访问权限。";
const NETWORK: &str = "请求失败，请检查网络和服务地址。";
const TIMEOUT: &str = "请求超时，请检查网络后重试。";

fn check_key<'a>(
    saved: &'a AiPreferences,
    address: &str,
    update: &'a SecretUpdate,
) -> Result<&'a str, &'static str> {
    let target = cloud_completion_endpoint(address).ok_or("请检查服务地址。")?;
    match update {
        SecretUpdate::Replace(key) if valid_cloud_key(key.trim()) => Ok(key.trim()),
        SecretUpdate::Keep
            if cloud_completion_endpoint(&saved.cloud_endpoint).as_ref() == Some(&target) =>
        {
            saved.cloud_key().ok_or(KEY)
        }
        _ => Err(KEY),
    }
}

fn connection_body(model: &str) -> Result<Vec<u8>, &'static str> {
    let model = model.trim();
    if !crate::ai::valid_model(model) {
        return Err("请核对模型 ID。");
    }
    Ok(
        json!({"model":model,"stream":false,"messages":[{"role":"user","content":"Reply OK"}]})
            .to_string()
            .into_bytes(),
    )
}

fn decode(models: bool, status: u32, body: &[u8]) -> Result<Vec<String>, &'static str> {
    match status {
        200..=299 => (),
        401 | 403 => return Err(KEY),
        404 if models => return Err(MANUAL),
        404 => return Err("未找到聊天接口或模型，请核对地址和模型 ID。"),
        408 | 504 => return Err(TIMEOUT),
        429 => return Err("请求过于频繁，请稍后再试。"),
        _ => return Err(NETWORK),
    }
    let root = serde_json::from_slice::<Value>(body).unwrap_or_default();
    if models {
        root["data"]
            .as_array()
            .filter(|items| !items.is_empty())
            .ok_or(MANUAL)?
            .iter()
            .map(|item| {
                item["id"]
                    .as_str()
                    .map(str::trim)
                    .filter(|id| crate::ai::valid_model(id))
                    .map(str::to_owned)
                    .ok_or(MANUAL)
            })
            .collect()
    } else if root["choices"][0]["message"]["content"]
        .as_str()
        .is_some_and(|text| !text.trim().is_empty())
    {
        Ok(Vec::new())
    } else {
        Err("响应格式不符，请确认支持 Chat Completions。")
    }
}

#[cfg(windows)]
pub struct CloudCheck {
    request: crate::transport::AsyncRequest,
    models: bool,
}

#[cfg(windows)]
impl CloudCheck {
    pub(crate) fn start(
        saved: &AiPreferences,
        address: &str,
        model: &str,
        key: &SecretUpdate,
        models: bool,
    ) -> Result<Self, &'static str> {
        let key = check_key(saved, address, key)?;
        let request = if models {
            crate::transport::start_cloud_models(address, key)
        } else {
            crate::transport::start_cloud_post(address, &connection_body(model)?, key)
        }
        .map_err(|_| NETWORK)?;
        Ok(Self { request, models })
    }

    pub fn cancellation_handle(&self) -> crate::transport::AsyncCancellation {
        self.request.cancellation_handle()
    }

    pub fn wait(self) -> Result<Vec<String>, &'static str> {
        use crate::transport::TransportError;
        let response = self.request.wait().map_err(|error| match error {
            TransportError::Cancelled => "检查已取消。",
            TransportError::WinHttp(_, 12002) => TIMEOUT,
            TransportError::ResponseBodyTooLarge | TransportError::ResponseHeadersTooLarge => {
                "响应过长，请检查服务设置。"
            }
            _ => NETWORK,
        })?;
        decode(self.models, response.status_code, &response.body)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cloud_check_keeps_the_saved_key_bound_and_never_changes_consent() {
        let saved = AiPreferences::from_json(
            &json!({"cloudEndpoint":"https://example.org/v1", "cloudApiKey":"fixture"}),
        )
        .unwrap();
        let original = saved.clone();
        let other = "https://example.org/other";
        assert!(check_key(&saved, other, &SecretUpdate::Keep).is_err());
        assert!(check_key(&saved, other, &SecretUpdate::Replace("draft".into())).is_ok());
        assert!(check_key(&saved, &saved.cloud_endpoint, &SecretUpdate::Keep).is_ok());
        assert_eq!(saved, original);
        let body: Value =
            serde_json::from_slice(&connection_body(" deepseek-chat ").unwrap()).unwrap();
        assert_eq!(
            body,
            json!({"model":"deepseek-chat", "stream":false, "messages":[{"role":"user", "content":"Reply OK"}]})
        );
    }

    #[test]
    fn cloud_check_distinguishes_missing_list_from_chat_errors() {
        for data in [br#"{"data":[]}"#.as_slice(), b"bad", br#"{"data":[{}]}"#] {
            assert_eq!(decode(true, 200, data), Err(MANUAL));
        }
        assert_eq!(decode(true, 404, b""), Err(MANUAL));
        assert_eq!(
            decode(true, 200, br#"{"data":[{"id":"foo"},{"id":"bar"}]}"#).unwrap(),
            ["foo", "bar"]
        );
        assert!(decode(false, 200, br#"{"choices":[{"message":{"content":"ok"}}]}"#).is_ok());
        let errors: std::collections::HashSet<_> = [401, 404, 408, 429, 200]
            .map(|status| {
                let error = decode(false, status, b"private").unwrap_err();
                assert!(!error.contains("private"));
                error
            })
            .into_iter()
            .collect();
        assert_eq!(errors.len(), 5);
    }
}
