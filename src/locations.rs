use anyhow::{Context, Result, bail};
use serde::Deserialize;
use std::env;
use std::fs;
use std::path::PathBuf;

use crate::weather::Location;

const MIN_THRESHOLD_C: f64 = -100.0;
const MAX_THRESHOLD_C: f64 = 100.0;

/// A place saved from the Mac UI. The UI writes the same JSON file.
#[derive(Debug, Clone, Deserialize)]
pub struct SavedLocation {
    pub name: String,
    #[serde(default)]
    pub region: Option<String>,
    #[serde(default)]
    pub country: Option<String>,
    pub latitude: f64,
    pub longitude: f64,
    /// Alert switch from the Mac UI. Missing means on.
    #[serde(default = "default_alerts")]
    pub alerts: bool,
    /// Alert below this temperature in °C. Missing means the default threshold.
    #[serde(default)]
    pub threshold_c: Option<f64>,
    /// Alert below switch. Missing means on.
    #[serde(default)]
    pub low_enabled: Option<bool>,
    /// Alert above this temperature in °C. Missing means no high limit set.
    #[serde(default)]
    pub threshold_high_c: Option<f64>,
    /// Alert above switch. Missing means on when a high limit is set.
    #[serde(default)]
    pub high_enabled: Option<bool>,
}

fn default_alerts() -> bool {
    true
}

impl SavedLocation {
    pub fn to_location(&self) -> Location {
        Location {
            city: Some(self.name.clone()),
            region: self.region.clone(),
            country: self.country.clone(),
            latitude: self.latitude,
            longitude: self.longitude,
        }
    }

    pub fn key(&self) -> String {
        format!(
            "saved:{}:{:.4},{:.4}",
            self.name, self.latitude, self.longitude
        )
    }

    /// True when the Alert below switch is on. Missing means on.
    pub fn low_enabled(&self) -> bool {
        self.low_enabled.unwrap_or(true)
    }

    /// True when the Alert above switch is on. Missing means on when a high limit is set.
    pub fn high_enabled(&self) -> bool {
        self.high_enabled.unwrap_or(true) && self.threshold_high_c.is_some()
    }

    fn is_valid(&self) -> bool {
        !self.name.trim().is_empty()
            && self.latitude.is_finite()
            && self.longitude.is_finite()
            && (-90.0..=90.0).contains(&self.latitude)
            && (-180.0..=180.0).contains(&self.longitude)
    }
}

/// The shared locations file. It also holds the thresholds for the current place
/// and the alert sound setting.
#[derive(Debug, Default, Deserialize)]
pub struct StoreFile {
    /// Alert below this temperature in °C where you are now.
    /// Missing means ALERT_THRESHOLD_C from .env.
    #[serde(default)]
    pub threshold_c: Option<f64>,
    /// Alert below switch for where you are now. Missing means on.
    #[serde(default)]
    pub low_enabled: Option<bool>,
    /// Alert above this temperature in °C where you are now.
    /// Missing means no high limit set.
    #[serde(default)]
    pub threshold_high_c: Option<f64>,
    /// Alert above switch for where you are now. Missing means on when a high limit is set.
    #[serde(default)]
    pub high_enabled: Option<bool>,
    /// Alert sound: "default", "none", "system:<Name>", or a file path.
    #[serde(default)]
    pub alert_sound: Option<String>,
    /// Old plaintext Telegram bot token. New tokens are stored in the macOS
    /// Keychain, not in this file. Missing means use the Keychain or .env.
    #[serde(default)]
    pub telegram_bot_token: Option<String>,
    /// Telegram chat ID set in the window Settings. Missing means use .env.
    #[serde(default)]
    pub telegram_chat_id: Option<String>,
    #[serde(default)]
    pub locations: Vec<SavedLocation>,
}

/// Path to the shared locations file, also used by the Mac app.
pub fn store_path() -> Result<PathBuf> {
    let home = env::var("HOME").context("HOME is not set")?;
    Ok(PathBuf::from(home)
        .join("Library")
        .join("Application Support")
        .join("ClimateAlert")
        .join("locations.json"))
}

/// Loads saved locations and the current-place threshold. A missing file means
/// no saved locations and the default threshold.
pub fn load() -> Result<StoreFile> {
    let path = store_path()?;
    if !path.exists() {
        return Ok(StoreFile::default());
    }
    let text =
        fs::read_to_string(&path).with_context(|| format!("Could not read {}", path.display()))?;
    parse_file(&text)
}

fn threshold_is_valid(value: f64) -> bool {
    value.is_finite() && (MIN_THRESHOLD_C..=MAX_THRESHOLD_C).contains(&value)
}

fn parse_file(text: &str) -> Result<StoreFile> {
    if text.trim().is_empty() {
        return Ok(StoreFile::default());
    }
    let file: StoreFile =
        serde_json::from_str(text).context("Saved locations file is not valid JSON")?;
    if let Some(threshold) = file.threshold_c
        && !threshold_is_valid(threshold)
    {
        bail!("The current-place alert threshold is not a valid temperature in °C");
    }
    if let Some(threshold) = file.threshold_high_c
        && !threshold_is_valid(threshold)
    {
        bail!("The current-place high alert threshold is not a valid temperature in °C");
    }
    for item in &file.locations {
        if !item.is_valid() {
            bail!(
                "Saved location \"{}\" has an invalid name or coordinate",
                item.name
            );
        }
        if let Some(threshold) = item.threshold_c
            && !threshold_is_valid(threshold)
        {
            bail!(
                "Saved location \"{}\" has an invalid alert threshold",
                item.name
            );
        }
        if let Some(threshold) = item.threshold_high_c
            && !threshold_is_valid(threshold)
        {
            bail!(
                "Saved location \"{}\" has an invalid high alert threshold",
                item.name
            );
        }
    }
    Ok(file)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parsing_allows_missing_region_and_country() {
        let file = parse_file(
            r#"{"locations":[{"name":"Mumbai","latitude":19.07,"longitude":72.87}]}"#,
        )
        .unwrap();

        assert_eq!(file.locations.len(), 1);
        assert_eq!(file.locations[0].name, "Mumbai");
        assert!(file.locations[0].region.is_none());
        assert_eq!(file.locations[0].to_location().full_place(), "Mumbai");
        assert!(file.threshold_c.is_none());
        assert!(file.locations[0].threshold_c.is_none());
    }

    #[test]
    fn parsing_rejects_bad_coordinates() {
        let error = parse_file(
            r#"{"locations":[{"name":"Nowhere","latitude":120.0,"longitude":72.87}]}"#,
        )
        .unwrap_err();

        assert!(error.to_string().contains("Nowhere"));
    }

    #[test]
    fn parsing_defaults_alerts_to_on_and_reads_off() {
        let file = parse_file(
            r#"{"locations":[{"name":"A","latitude":1.0,"longitude":2.0},{"name":"B","latitude":3.0,"longitude":4.0,"alerts":false}]}"#,
        )
        .unwrap();

        assert!(file.locations[0].alerts);
        assert!(!file.locations[1].alerts);
    }

    #[test]
    fn parsing_reads_current_and_place_thresholds() {
        let file = parse_file(
            r#"{"threshold_c":18,"locations":[{"name":"A","latitude":1.0,"longitude":2.0,"threshold_c":12.5},{"name":"B","latitude":3.0,"longitude":4.0}]}"#,
        )
        .unwrap();

        assert_eq!(file.threshold_c, Some(18.0));
        assert_eq!(file.locations[0].threshold_c, Some(12.5));
        assert_eq!(file.locations[1].threshold_c, None);
    }

    #[test]
    fn parsing_reads_and_defaults_trigger_switches() {
        let file = parse_file(
            r#"{"low_enabled":false,"threshold_high_c":35,"high_enabled":false,"locations":[{"name":"A","latitude":1.0,"longitude":2.0,"low_enabled":false,"threshold_high_c":33,"high_enabled":false},{"name":"B","latitude":3.0,"longitude":4.0,"threshold_high_c":34}]}"#,
        )
        .unwrap();

        assert_eq!(file.low_enabled, Some(false));
        assert_eq!(file.high_enabled, Some(false));
        assert!(!file.locations[0].low_enabled());
        assert!(!file.locations[0].high_enabled());
        // Missing low_enabled means on; missing high_enabled means on when a high limit is set.
        assert!(file.locations[1].low_enabled());
        assert!(file.locations[1].high_enabled());
    }

    #[test]
    fn missing_high_limit_means_high_alert_is_off() {
        let file = parse_file(
            r#"{"locations":[{"name":"A","latitude":1.0,"longitude":2.0}]}"#,
        )
        .unwrap();

        assert!(file.locations[0].low_enabled());
        assert!(!file.locations[0].high_enabled());
    }

    #[test]
    fn parsing_reads_high_thresholds_and_alert_sound() {
        let file = parse_file(
            r#"{"threshold_c":18,"threshold_high_c":35,"alert_sound":"system:Glass","locations":[{"name":"A","latitude":1.0,"longitude":2.0,"threshold_high_c":33.5}]}"#,
        )
        .unwrap();

        assert_eq!(file.threshold_high_c, Some(35.0));
        assert_eq!(file.alert_sound.as_deref(), Some("system:Glass"));
        assert_eq!(file.locations[0].threshold_high_c, Some(33.5));
    }

    #[test]
    fn parsing_allows_missing_high_threshold_and_sound() {
        let file = parse_file(
            r#"{"threshold_c":18,"locations":[{"name":"A","latitude":1.0,"longitude":2.0}]}"#,
        )
        .unwrap();

        assert!(file.threshold_high_c.is_none());
        assert!(file.alert_sound.is_none());
        assert!(file.locations[0].threshold_high_c.is_none());
    }

    #[test]
    fn parsing_rejects_bad_high_thresholds() {
        let current = parse_file(r#"{"threshold_high_c":500,"locations":[]}"#).unwrap_err();
        assert!(current.to_string().contains("high alert threshold"));

        let place = parse_file(
            r#"{"locations":[{"name":"Ooty","latitude":11.4,"longitude":76.7,"threshold_high_c":-200}]}"#,
        )
        .unwrap_err();
        assert!(place.to_string().contains("Ooty"));
    }

    #[test]
    fn parsing_rejects_bad_thresholds() {
        let current = parse_file(r#"{"threshold_c":500,"locations":[]}"#).unwrap_err();
        assert!(current.to_string().contains("threshold"));

        let place = parse_file(
            r#"{"locations":[{"name":"Ooty","latitude":11.4,"longitude":76.7,"threshold_c":-200}]}"#,
        )
        .unwrap_err();
        assert!(place.to_string().contains("Ooty"));
    }

    #[test]
    fn parsing_reads_telegram_settings() {
        let file = parse_file(
            r#"{"telegram_bot_token":"123:abc","telegram_chat_id":"456","locations":[]}"#,
        )
        .unwrap();

        assert_eq!(file.telegram_bot_token.as_deref(), Some("123:abc"));
        assert_eq!(file.telegram_chat_id.as_deref(), Some("456"));
    }

    #[test]
    fn parsing_empty_file_gives_no_locations() {
        let file = parse_file("  \n").unwrap();
        assert!(file.locations.is_empty());
        assert!(file.threshold_c.is_none());
    }
}
