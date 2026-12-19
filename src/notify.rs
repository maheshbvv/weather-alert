use anyhow::Result;
use std::collections::HashSet;

use crate::weather::{ForecastDay, Location, Weather, weather_description};

/// Which side of a limit triggers the alert.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Limit {
    /// Alert when the temperature goes below the limit.
    #[default]
    Below,
    /// Alert when the temperature goes above the limit.
    Above,
}

impl Limit {
    pub fn word(self) -> &'static str {
        match self {
            Limit::Below => "below",
            Limit::Above => "above",
        }
    }

    pub fn emoji(self) -> &'static str {
        match self {
            Limit::Below => "❄️",
            Limit::Above => "🔥",
        }
    }
}

/// What happened on this weather check.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Observation {
    /// The temperature just crossed the limit (dropped below it, or went above it).
    Entered,
    /// The temperature was already past the limit and still is.
    Staying,
    /// The temperature is back on the safe side of the limit.
    Recovered,
    /// The temperature is on the safe side and was there before too.
    Normal,
}

/// Tracks one alert cycle per notification channel for one limit.
/// A channel gets one alert when the temperature crosses the limit.
/// It is not alerted again until the temperature goes back to the safe side,
/// then crosses the limit again.
#[derive(Debug, Default)]
pub struct AlertState {
    limit: Limit,
    active: bool,
    mac_sent: bool,
    telegram_sent: bool,
}

impl AlertState {
    pub fn below() -> Self {
        Self {
            limit: Limit::Below,
            ..Self::default()
        }
    }

    pub fn above() -> Self {
        Self {
            limit: Limit::Above,
            ..Self::default()
        }
    }

    pub fn observe(&mut self, temperature_c: f64, threshold_c: f64) -> Observation {
        let triggered = match self.limit {
            Limit::Below => temperature_c < threshold_c,
            Limit::Above => temperature_c > threshold_c,
        };
        if triggered {
            if self.active {
                Observation::Staying
            } else {
                self.active = true;
                self.mac_sent = false;
                self.telegram_sent = false;
                Observation::Entered
            }
        } else if self.active {
            self.active = false;
            self.mac_sent = false;
            self.telegram_sent = false;
            Observation::Recovered
        } else {
            Observation::Normal
        }
    }

    pub fn mac_sent(&self) -> bool {
        self.mac_sent
    }

    pub fn telegram_sent(&self) -> bool {
        self.telegram_sent
    }

    pub fn mark_mac_sent(&mut self) {
        self.mac_sent = true;
    }

    pub fn mark_telegram_sent(&mut self) {
        self.telegram_sent = true;
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AlertMessage {
    pub title: String,
    pub body: String,
    pub emoji: &'static str,
}

impl AlertMessage {
    pub fn telegram_text(&self) -> String {
        format!("{} {}\n\n{}", self.emoji, self.title, self.body)
    }
}

pub fn format_threshold(threshold_c: f64) -> String {
    format!("{threshold_c}")
}

pub fn format_alert(
    weather: &Weather,
    location: &Location,
    threshold_c: f64,
    limit: Limit,
) -> AlertMessage {
    let title = format!(
        "{} {}°C in {}",
        match limit {
            Limit::Below => "Below",
            Limit::Above => "Above",
        },
        format_threshold(threshold_c),
        location.short_place()
    );

    let mut lines = vec![format!(
        "{:.1}°C in {}",
        weather.temperature_c,
        location.full_place()
    )];

    if let Some(code) = weather.weather_code {
        lines.push(format!("Weather: {}", weather_description(code)));
    }

    let mut facts = Vec::new();
    if let Some(feels_like) = weather.apparent_temperature_c {
        facts.push(format!("Feels like {feels_like:.1}°C"));
    }
    if let Some(humidity) = weather.relative_humidity_pct {
        facts.push(format!("Humidity {humidity:.0}%"));
    }
    if let Some(wind) = weather.wind_speed_kmh {
        facts.push(format!("Wind {wind:.1} km/h"));
    }
    if !facts.is_empty() {
        lines.push(facts.join(" · "));
    }

    lines.push(format!("Updated {} local time", weather.time));

    AlertMessage {
        title,
        body: lines.join("\n"),
        emoji: limit.emoji(),
    }
}

/// A forecast day that crosses a limit.
#[derive(Debug, Clone, PartialEq)]
pub struct ForecastCrossing {
    /// Local date at the place, as YYYY-MM-DD.
    pub date: String,
    /// Daily minimum for `Below`, daily maximum for `Above`.
    pub temperature_c: f64,
    pub weather_code: Option<u16>,
}

/// Finds forecast days that cross the limit.
pub fn forecast_crossings(
    forecast: &[ForecastDay],
    threshold_c: f64,
    limit: Limit,
) -> Vec<ForecastCrossing> {
    forecast
        .iter()
        .filter_map(|day| {
            let (value, hit) = match limit {
                Limit::Below => (day.min_c, day.min_c < threshold_c),
                Limit::Above => (day.max_c, day.max_c > threshold_c),
            };
            hit.then(|| ForecastCrossing {
                date: day.date.clone(),
                temperature_c: value,
                weather_code: day.weather_code,
            })
        })
        .collect()
}

pub fn format_forecast_alert(
    location: &Location,
    threshold_c: f64,
    limit: Limit,
    crossings: &[ForecastCrossing],
) -> AlertMessage {
    let title = format!(
        "Forecast {} {}°C in {}",
        limit.word(),
        format_threshold(threshold_c),
        location.short_place()
    );

    let mut lines = Vec::new();
    for crossing in crossings {
        let kind = match limit {
            Limit::Below => "low",
            Limit::Above => "high",
        };
        let mut line = format!(
            "{}: {kind} {:.1}°C",
            day_label(&crossing.date),
            crossing.temperature_c
        );
        if let Some(code) = crossing.weather_code {
            line.push_str(&format!(" · {}", weather_description(code)));
        }
        lines.push(line);
    }
    lines.push(format!("Next 7 days in {}", location.full_place()));

    AlertMessage {
        title,
        body: lines.join("\n"),
        emoji: limit.emoji(),
    }
}

/// Turns "2026-12-20" into "Sun 20 Dec". Returns the input when it is not a date.
pub fn day_label(date: &str) -> String {
    let mut parts = date.split('-');
    let (Some(year), Some(month), Some(day)) = (parts.next(), parts.next(), parts.next()) else {
        return date.to_string();
    };
    let (Ok(year), Ok(month), Ok(day)) = (
        year.parse::<i32>(),
        month.parse::<u32>(),
        day.parse::<u32>(),
    ) else {
        return date.to_string();
    };
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return date.to_string();
    }
    const WEEKDAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    const MONTHS: [&str; 12] = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ];
    let weekday = weekday(year, month, day) as usize;
    format!("{} {} {}", WEEKDAYS[weekday], day, MONTHS[(month - 1) as usize])
}

/// Day of the week for a Gregorian date. 0 is Sunday.
fn weekday(year: i32, month: u32, day: u32) -> u32 {
    const OFFSETS: [i32; 12] = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4];
    let adjusted = if month < 3 { year - 1 } else { year };
    let value = adjusted
        + adjusted / 4
        - adjusted / 100
        + adjusted / 400
        + OFFSETS[(month - 1) as usize]
        + day as i32;
    value.rem_euclid(7) as u32
}

/// Tracks weekly forecast alerts for one place and one limit.
/// A day is alerted once. When the forecast adds a new crossing day,
/// a new alert is sent with only the new days.
#[derive(Debug, Default)]
pub struct ForecastState {
    alerted: HashSet<String>,
    pending: Option<ForecastPending>,
}

#[derive(Debug)]
struct ForecastPending {
    message: AlertMessage,
    dates: Vec<String>,
    mac_sent: bool,
    telegram_sent: bool,
}

impl ForecastState {
    /// Starts a pending alert when the forecast has crossing days that were
    /// not alerted before. Returns true when there is an alert to send
    /// (new or a retry of a failed channel).
    pub fn check(
        &mut self,
        crossings: &[ForecastCrossing],
        message_for_new: impl FnOnce(&[ForecastCrossing]) -> AlertMessage,
    ) -> bool {
        if self.pending.is_none() {
            let new: Vec<ForecastCrossing> = crossings
                .iter()
                .filter(|crossing| !self.alerted.contains(&crossing.date))
                .cloned()
                .collect();
            if !new.is_empty() {
                let message = message_for_new(&new);
                let dates = new.iter().map(|crossing| crossing.date.clone()).collect();
                self.pending = Some(ForecastPending {
                    message,
                    dates,
                    mac_sent: false,
                    telegram_sent: false,
                });
            }
        }
        self.pending.is_some()
    }

    pub fn pending_message(&self) -> Option<&AlertMessage> {
        self.pending.as_ref().map(|pending| &pending.message)
    }

    pub fn pending_mac_sent(&self) -> bool {
        self.pending
            .as_ref()
            .map(|pending| pending.mac_sent)
            .unwrap_or(false)
    }

    pub fn pending_telegram_sent(&self) -> bool {
        self.pending
            .as_ref()
            .map(|pending| pending.telegram_sent)
            .unwrap_or(false)
    }

    pub fn mark_mac_sent(&mut self) {
        if let Some(pending) = &mut self.pending {
            pending.mac_sent = true;
        }
    }

    pub fn mark_telegram_sent(&mut self) {
        if let Some(pending) = &mut self.pending {
            pending.telegram_sent = true;
        }
    }

    /// Clears the pending alert when every needed channel has sent it,
    /// and remembers the alerted days.
    pub fn finish_if_done(&mut self, telegram_available: bool) {
        let done = match &self.pending {
            Some(pending) => pending.mac_sent && (pending.telegram_sent || !telegram_available),
            None => false,
        };
        if done && let Some(pending) = self.pending.take() {
            self.alerted.extend(pending.dates);
        }
    }
}

/// Shows a banner in the macOS Notification Center with the Climate Alert icon.
/// `sound` is the alert sound setting from the locations file.
pub fn send_mac_notification(title: &str, body: &str, sound: Option<&str>) -> Result<()> {
    crate::mac_notify::send(title, body, sound)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_location() -> Location {
        Location {
            city: Some("Kanayannur".to_string()),
            region: Some("Kerala".to_string()),
            country: Some("India".to_string()),
            latitude: 9.97,
            longitude: 76.27,
        }
    }

    fn sample_weather() -> Weather {
        Weather {
            time: "2026-12-18T21:00".to_string(),
            temperature_c: 18.4,
            apparent_temperature_c: Some(17.9),
            relative_humidity_pct: Some(81.0),
            wind_speed_kmh: Some(8.2),
            weather_code: Some(61),
            forecast: Vec::new(),
        }
    }

    fn sample_forecast() -> Vec<ForecastDay> {
        vec![
            ForecastDay {
                date: "2026-12-19".to_string(),
                min_c: 21.0,
                max_c: 30.0,
                weather_code: Some(0),
            },
            ForecastDay {
                date: "2026-12-20".to_string(),
                min_c: 18.2,
                max_c: 36.4,
                weather_code: Some(61),
            },
            ForecastDay {
                date: "2026-12-21".to_string(),
                min_c: 19.5,
                max_c: 29.0,
                weather_code: Some(2),
            },
        ]
    }

    #[test]
    fn first_reading_below_threshold_enters_alert() {
        let mut state = AlertState::default();

        assert_eq!(state.observe(19.9, 20.0), Observation::Entered);
        assert!(!state.mac_sent());
        assert!(!state.telegram_sent());
    }

    #[test]
    fn staying_below_does_not_enter_a_new_alert() {
        let mut state = AlertState::default();
        state.observe(19.0, 20.0);
        state.mark_mac_sent();
        state.mark_telegram_sent();

        assert_eq!(state.observe(18.0, 20.0), Observation::Staying);
        assert!(state.mac_sent());
        assert!(state.telegram_sent());
    }

    #[test]
    fn exactly_threshold_is_not_below() {
        let mut state = AlertState::default();

        assert_eq!(state.observe(20.0, 20.0), Observation::Normal);
        assert_eq!(state.observe(20.1, 20.0), Observation::Normal);
    }

    #[test]
    fn recovery_resets_channels_for_the_next_drop() {
        let mut state = AlertState::default();
        state.observe(19.0, 20.0);
        state.mark_mac_sent();
        state.mark_telegram_sent();

        assert_eq!(state.observe(20.0, 20.0), Observation::Recovered);
        assert!(!state.mac_sent());
        assert!(!state.telegram_sent());

        assert_eq!(state.observe(19.5, 20.0), Observation::Entered);
    }

    #[test]
    fn high_alert_fires_above_and_resets_at_or_below() {
        let mut state = AlertState::above();

        assert_eq!(state.observe(35.0, 35.0), Observation::Normal);
        assert_eq!(state.observe(35.1, 35.0), Observation::Entered);
        state.mark_mac_sent();
        assert_eq!(state.observe(37.0, 35.0), Observation::Staying);
        assert!(state.mac_sent());
        assert_eq!(state.observe(35.0, 35.0), Observation::Recovered);
        assert!(!state.mac_sent());
        assert_eq!(state.observe(36.0, 35.0), Observation::Entered);
    }

    #[test]
    fn alert_text_has_temperature_place_and_details() {
        let weather = sample_weather();
        let location = sample_location();

        let alert = format_alert(&weather, &location, 20.0, Limit::Below);

        assert_eq!(alert.title, "Below 20°C in Kanayannur");
        assert!(alert.body.contains("18.4°C in Kanayannur, Kerala, India"));
        assert!(alert.body.contains("Weather: Slight rain"));
        assert!(alert.body.contains("Feels like 17.9°C"));
        assert!(alert.body.contains("Humidity 81%"));
        assert!(alert.body.contains("Wind 8.2 km/h"));
        assert!(
            alert
                .telegram_text()
                .starts_with("❄️ Below 20°C in Kanayannur")
        );
    }

    #[test]
    fn high_alert_text_uses_above_title() {
        let weather = sample_weather();
        let location = sample_location();

        let alert = format_alert(&weather, &location, 35.0, Limit::Above);

        assert_eq!(alert.title, "Above 35°C in Kanayannur");
        assert!(alert.telegram_text().starts_with("🔥 Above 35°C"));
    }

    #[test]
    fn forecast_crossings_pick_only_days_over_the_limit() {
        let forecast = sample_forecast();

        let cold = forecast_crossings(&forecast, 20.0, Limit::Below);
        assert_eq!(cold.len(), 2);
        assert_eq!(cold[0].date, "2026-12-20");
        assert_eq!(cold[0].temperature_c, 18.2);
        assert_eq!(cold[1].date, "2026-12-21");

        let hot = forecast_crossings(&forecast, 35.0, Limit::Above);
        assert_eq!(hot.len(), 1);
        assert_eq!(hot[0].date, "2026-12-20");
        assert_eq!(hot[0].temperature_c, 36.4);
    }

    #[test]
    fn forecast_alert_lists_days_with_names_and_weather() {
        let location = sample_location();
        let crossings = forecast_crossings(&sample_forecast(), 20.0, Limit::Below);

        let alert = format_forecast_alert(&location, 20.0, Limit::Below, &crossings);

        assert_eq!(alert.title, "Forecast below 20°C in Kanayannur");
        assert!(alert.body.contains("Sun 20 Dec: low 18.2°C · Slight rain"));
        assert!(alert.body.contains("Mon 21 Dec: low 19.5°C · Partly cloudy"));
        assert!(alert.telegram_text().starts_with("❄️ Forecast below 20°C"));
    }

    #[test]
    fn day_labels_show_weekday_day_and_month() {
        assert_eq!(day_label("2026-12-19"), "Sat 19 Dec");
        assert_eq!(day_label("2026-12-20"), "Sun 20 Dec");
        assert_eq!(day_label("2027-01-01"), "Fri 1 Jan");
        assert_eq!(day_label("not-a-date"), "not-a-date");
    }

    #[test]
    fn forecast_state_alerts_once_per_new_day_and_retries_failed_channel() {
        let location = sample_location();
        let forecast = sample_forecast();
        let crossings = forecast_crossings(&forecast, 20.0, Limit::Below);
        let mut state = ForecastState::default();

        // Two crossing days: one alert for both.
        assert!(state.check(&crossings, |new| format_forecast_alert(
            &location,
            20.0,
            Limit::Below,
            new
        )));
        let message = state.pending_message().unwrap().clone();
        assert!(message.body.contains("Sun 20 Dec"));
        assert!(message.body.contains("Mon 21 Dec"));

        // Mac fails: alert stays pending for retry.
        state.finish_if_done(true);
        assert!(state.pending_message().is_some());

        // Retry works on both channels.
        state.mark_mac_sent();
        state.mark_telegram_sent();
        state.finish_if_done(true);
        assert!(state.pending_message().is_none());

        // Same forecast again: no alert.
        assert!(!state.check(&crossings, |new| format_forecast_alert(
            &location,
            20.0,
            Limit::Below,
            new
        )));

        // A new crossing day appears: alert only for the new day.
        let mut later = forecast.clone();
        later.push(ForecastDay {
            date: "2026-12-25".to_string(),
            min_c: 17.0,
            max_c: 28.0,
            weather_code: Some(0),
        });
        let later_crossings = forecast_crossings(&later, 20.0, Limit::Below);
        assert!(state.check(&later_crossings, |new| format_forecast_alert(
            &location,
            20.0,
            Limit::Below,
            new
        )));
        let message = state.pending_message().unwrap().clone();
        assert!(message.body.contains("Fri 25 Dec"));
        assert!(!message.body.contains("Sun 20 Dec"));
    }
}
