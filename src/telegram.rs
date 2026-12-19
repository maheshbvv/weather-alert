use anyhow::{Context, Result, bail};
use reqwest::blocking::Client;
use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;

use crate::weather::build_http_client;

const API_BASE: &str = "https://api.telegram.org";

pub struct TelegramClient {
    token: String,
    client: Client,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChatSummary {
    pub id: i64,
    pub name: String,
}

#[derive(Deserialize)]
struct TelegramResponse<T> {
    ok: bool,
    result: Option<T>,
    #[serde(default)]
    description: Option<String>,
}

#[derive(Deserialize)]
struct Update {
    #[serde(default)]
    message: Option<Message>,
    #[serde(default)]
    channel_post: Option<Message>,
}

#[derive(Deserialize)]
struct Message {
    chat: Chat,
    #[serde(default)]
    from: Option<User>,
}

#[derive(Deserialize)]
struct Chat {
    id: i64,
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    first_name: Option<String>,
    #[serde(default)]
    last_name: Option<String>,
    #[serde(default)]
    username: Option<String>,
}

#[derive(Deserialize)]
struct User {
    #[serde(default)]
    first_name: Option<String>,
    #[serde(default)]
    last_name: Option<String>,
    #[serde(default)]
    username: Option<String>,
}

impl TelegramClient {
    pub fn new(token: &str) -> Result<Self> {
        let token = token.trim();
        if token.is_empty() {
            bail!("Telegram bot token is empty");
        }

        Ok(Self {
            token: token.to_string(),
            client: build_http_client()?,
        })
    }

    pub fn send_message(&self, chat_id: &str, text: &str) -> Result<()> {
        let url = format!("{API_BASE}/bot{}/sendMessage", self.token);
        let body = serde_json::json!({
            "chat_id": chat_id,
            "text": text,
            "disable_web_page_preview": true,
        });

        let response = self
            .client
            .post(url)
            .json(&body)
            .send()
            .map_err(telegram_transport_error)?;
        let status = response.status();
        let raw = response.text().map_err(telegram_transport_error)?;
        let payload: TelegramResponse<Value> = parse_response(&raw, status)?;

        if !payload.ok {
            bail!(
                "Telegram error: {}",
                payload
                    .description
                    .unwrap_or_else(|| "unknown error".to_string())
            );
        }
        if !status.is_success() {
            bail!("Telegram returned HTTP {status}");
        }

        Ok(())
    }

    /// Lists chats that recently sent an update to this bot.
    /// The user must send /start (or any message) to the bot before calling this.
    pub fn recent_chats(&self) -> Result<Vec<ChatSummary>> {
        let url = format!("{API_BASE}/bot{}/getUpdates", self.token);

        let response = self
            .client
            .get(url)
            .send()
            .map_err(telegram_transport_error)?;
        let status = response.status();
        let raw = response.text().map_err(telegram_transport_error)?;
        let payload: TelegramResponse<Vec<Update>> = parse_response(&raw, status)?;

        if !payload.ok {
            bail!(
                "Telegram error: {}",
                payload
                    .description
                    .unwrap_or_else(|| "unknown error".to_string())
            );
        }
        if !status.is_success() {
            bail!("Telegram returned HTTP {status}");
        }

        Ok(chat_summaries(payload.result.unwrap_or_default()))
    }
}

fn parse_response<T: for<'de> Deserialize<'de>>(
    raw: &str,
    status: reqwest::StatusCode,
) -> Result<TelegramResponse<T>> {
    serde_json::from_str(raw)
        .with_context(|| format!("Telegram returned an unexpected response (HTTP {status})"))
}

/// Drops the request URL because it contains the bot token.
fn telegram_transport_error(error: reqwest::Error) -> anyhow::Error {
    anyhow::anyhow!("Telegram request failed: {}", error.without_url())
}

fn chat_summaries(updates: Vec<Update>) -> Vec<ChatSummary> {
    let mut chats = BTreeMap::new();

    for update in updates {
        let Some(message) = update.message.or(update.channel_post) else {
            continue;
        };
        let name = message.chat.display_name(message.from.as_ref());
        chats.entry(message.chat.id).or_insert(name);
    }

    chats
        .into_iter()
        .map(|(id, name)| ChatSummary { id, name })
        .collect()
}

impl Chat {
    fn display_name(&self, sender: Option<&User>) -> String {
        if let Some(title) = non_empty(&self.title) {
            return title;
        }

        let first = non_empty_owned(&self.first_name)
            .or_else(|| sender.and_then(|user| non_empty_owned(&user.first_name)));
        let last = non_empty_owned(&self.last_name)
            .or_else(|| sender.and_then(|user| non_empty_owned(&user.last_name)));

        let full_name = [first, last]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
            .join(" ");
        if !full_name.is_empty() {
            return full_name;
        }

        non_empty_owned(&self.username)
            .or_else(|| sender.and_then(|user| non_empty_owned(&user.username)))
            .unwrap_or_else(|| "unnamed chat".to_string())
    }
}

fn non_empty(value: &Option<String>) -> Option<String> {
    non_empty_owned(value)
}

fn non_empty_owned(value: &Option<String>) -> Option<String> {
    value
        .as_deref()
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(str::to_string)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recent_chats_use_group_title_and_sender_name() {
        let json = r#"{
            "ok": true,
            "result": [
                {
                    "update_id": 1,
                    "message": {
                        "chat": {"id": -1001, "title": "Family"},
                        "from": {"id": 10, "first_name": "Maya"}
                    }
                },
                {
                    "update_id": 2,
                    "message": {
                        "chat": {"id": 42, "first_name": "Mahesh", "last_name": "K", "username": "mahesh"},
                        "from": {"id": 42, "first_name": "Mahesh", "last_name": "K"}
                    }
                },
                {
                    "update_id": 3,
                    "message": {
                        "chat": {"id": 42, "first_name": "Mahesh", "last_name": "K", "username": "mahesh"},
                        "from": {"id": 42, "first_name": "Mahesh", "last_name": "K"}
                    }
                }
            ]
        }"#;

        let payload: TelegramResponse<Vec<Update>> = serde_json::from_str(json).unwrap();
        let chats = chat_summaries(payload.result.unwrap());

        assert_eq!(
            chats,
            vec![
                ChatSummary {
                    id: -1001,
                    name: "Family".to_string()
                },
                ChatSummary {
                    id: 42,
                    name: "Mahesh K".to_string()
                },
            ]
        );
    }
}
