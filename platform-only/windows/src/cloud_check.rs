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

pub(crate) fn response_limit(models: bool) -> usize {
    if models {
        4 * 1024 * 1024
    } else {
        64 * 1024
    }
}

fn decode(
    models: bool,
    status: u32,
    body: &[u8],
    key: &str,
) -> Result<(Vec<String>, bool), &'static str> {
    match status {
        200..=299 => (),
        401 | 403 => return Err(KEY),
        404 if models => return Err(MANUAL),
        404 => return Err("未找到聊天接口或模型，请核对地址和模型 ID。"),
        408 | 504 => return Err(TIMEOUT),
        429 => return Err("请求过于频繁，请稍后再试。"),
        _ => return Err(NETWORK),
    }
    if body.len() > response_limit(models) {
        return Err("响应过长，请检查服务设置。");
    }
    let root = serde_json::from_slice::<Value>(body).unwrap_or_default();
    if models {
        let items = root["data"].as_array().ok_or(MANUAL)?;
        let mut seen = std::collections::HashSet::new();
        let ids: Vec<_> = items
            .iter()
            .filter_map(|item| {
                let raw = item["id"].as_str()?;
                let id = raw.trim();
                if raw.chars().any(char::is_control)
                    || !crate::ai::valid_model(id)
                    || id == key
                    || (key.len() >= 16 && id.contains(key))
                    || !seen.insert(id)
                {
                    return None;
                }
                Some(id.to_owned())
            })
            .collect();
        if ids.is_empty() {
            return Err(MANUAL);
        }
        Ok((ids, items.len() == 1))
    } else if root["choices"][0]["message"]["content"]
        .as_str()
        .is_some_and(|text| !text.trim().is_empty())
    {
        Ok((Vec::new(), false))
    } else {
        Err("响应格式不符，请确认支持 Chat Completions。")
    }
}

#[cfg(windows)]
pub struct CloudCheck {
    request: crate::transport::AsyncRequest,
    models: bool,
    key: String,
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
        Ok(Self {
            request,
            models,
            key: key.to_owned(),
        })
    }

    pub fn cancellation_handle(&self) -> crate::transport::AsyncCancellation {
        self.request.cancellation_handle()
    }

    pub fn wait(self) -> Result<(Vec<String>, bool), &'static str> {
        use crate::transport::TransportError;
        let response = self.request.wait().map_err(|error| match error {
            TransportError::Cancelled => "检查已取消。",
            TransportError::WinHttp(_, 12002) => TIMEOUT,
            TransportError::ResponseBodyTooLarge | TransportError::ResponseHeadersTooLarge => {
                "响应过长，请检查服务设置。"
            }
            _ => NETWORK,
        })?;
        decode(self.models, response.status_code, &response.body, &self.key)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn model_list_filters_echoes_invalid_items_and_duplicates() {
        let key = "fixture-12345678";
        for id in [key.to_owned(), format!("x/{key}")] {
            assert!(decode(
                true,
                200,
                &serde_json::to_vec(&json!({"data":[{"id":id}]})).unwrap(),
                key
            )
            .is_err());
        }
        let mixed = json!({"data":[null,{}, {"id":""}, {"id":"\nx"}, {"id":"界".repeat(86)},
            {"id":"ollama"}, {"id":"ollama/a"}, {"id":"b"}, {"id":" ollama/a "}]});
        let ids = decode(true, 200, &serde_json::to_vec(&mixed).unwrap(), "ollama").unwrap();
        assert_eq!(ids.0, ["ollama/a", "b"]);
        assert!(!ids.1);
        let (one, fill) = decode(
            true,
            200,
            br#"{"data":[{"id":"test"},{"id":"valid"}]}"#,
            "test",
        )
        .unwrap();
        assert_eq!(one, ["valid"]);
        assert!(!fill);
        assert!(
            decode(true, 200, br#"{"data":[{"id":"valid"}]}"#, "test")
                .unwrap()
                .1
        );
    }

    #[test]
    fn model_list_alone_accepts_four_mib() {
        let items: Vec<_> = (0..500)
            .map(|i| json!({"id":format!("m{i}"), "description":"x".repeat(1960)}))
            .collect();
        let mut data = serde_json::to_vec(&json!({"data":items})).unwrap();
        assert_eq!(decode(true, 200, &data, "test").unwrap().0.len(), 500);
        data.resize(4 * 1024 * 1024 + 1, b' ');
        assert!(decode(true, 200, &data, "test").is_err());
        let mut chat = br#"{"choices":[{"message":{"content":"OK"}}]}"#.to_vec();
        chat.resize(65537, b' ');
        assert!(decode(false, 200, &chat, "test").is_err());
    }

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
            assert_eq!(decode(true, 200, data, "test"), Err(MANUAL));
        }
        assert_eq!(decode(true, 404, b"", "test"), Err(MANUAL));
        assert_eq!(
            decode(
                true,
                200,
                br#"{"data":[{"id":"foo"},{"id":"bar"}]}"#,
                "test"
            )
            .unwrap()
            .0,
            ["foo", "bar"]
        );
        assert!(decode(
            false,
            200,
            br#"{"choices":[{"message":{"content":"ok"}}]}"#,
            "test"
        )
        .is_ok());
        let errors: std::collections::HashSet<_> = [401, 404, 408, 429, 200]
            .map(|status| {
                let error = decode(false, status, b"private", "test").unwrap_err();
                assert!(!error.contains("private"));
                error
            })
            .into_iter()
            .collect();
        assert_eq!(errors.len(), 5);
    }
}
