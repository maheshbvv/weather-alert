use anyhow::{Context, Result, bail};
use reqwest::blocking::Client;
use serde::Deserialize;
use serde_json::Value;
use std::time::Duration;

const LOCATION_URL: &str = "https://ipwho.is/";
const WEATHER_URL: &str = "https://api.open-meteo.com/v1/forecast";

pub fn build_http_client() -> Result<Client> {
    Client::builder()
        .user_agent(concat!("climate-alert/", env!("CARGO_PKG_VERSION")))
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(15))
        .build()
        .context("Could not build the HTTP client")
}

#[derive(Debug, Clone)]
pub struct Location {
    pub city: Option<String>,
    pub region: Option<String>,
    pub country: Option<String>,
    pub latitude: f64,
    pub longitude: f64,
}

impl Location {
    /// A short name for notification titles, such as "Kanayannur".
    pub fn short_place(&self) -> String {
        self.city
            .clone()
            .or_else(|| self.region.clone())
            .or_else(|| self.country.clone())
            .unwrap_or_else(|| "your area".to_string())
    }

    /// City, region and country for the message body.
    pub fn full_place(&self) -> String {
        let mut parts: Vec<String> = Vec::new();
        for part in [&self.city, &self.region, &self.country]
            .into_iter()
            .flatten()
        {
            if !parts.iter().any(|existing| existing == part) {
                parts.push(part.clone());
            }
        }

        if parts.is_empty() {
            "your area".to_string()
        } else {
            parts.join(", ")
        }
    }
}

#[derive(Debug, Clone)]
pub struct Weather {
    pub time: String,
    pub temperature_c: f64,
    pub apparent_temperature_c: Option<f64>,
    pub relative_humidity_pct: Option<f64>,
    pub wind_speed_kmh: Option<f64>,
    pub weather_code: Option<u16>,
    /// Daily forecast for the next 7 days, starting today.
    pub forecast: Vec<ForecastDay>,
}

/// One day of the daily forecast from Open-Meteo.
#[derive(Debug, Clone, PartialEq)]
pub struct ForecastDay {
    /// Local date at the place, as YYYY-MM-DD.
    pub date: String,
    pub min_c: f64,
    pub max_c: f64,
    pub weather_code: Option<u16>,
}

#[derive(Deserialize)]
struct IpWhoResponse {
    #[serde(default)]
    success: bool,
    message: Option<String>,
    city: Option<String>,
    region: Option<String>,
    country: Option<String>,
    latitude: Option<f64>,
    longitude: Option<f64>,
}

#[derive(Deserialize)]
struct OpenMeteoResponse {
    current: CurrentWeather,
    #[serde(default)]
    daily: Option<DailyWeather>,
}

#[derive(Deserialize)]
struct DailyWeather {
    #[serde(default)]
    time: Vec<String>,
    #[serde(default)]
    temperature_2m_max: Vec<Option<f64>>,
    #[serde(default)]
    temperature_2m_min: Vec<Option<f64>>,
    #[serde(default)]
    weather_code: Vec<Option<u16>>,
}

#[derive(Deserialize)]
struct CurrentWeather {
    time: String,
    temperature_2m: f64,
    apparent_temperature: Option<f64>,
    relative_humidity_2m: Option<f64>,
    wind_speed_10m: Option<f64>,
    weather_code: Option<u16>,
}

/// Finds the approximate location of this internet connection.
/// ipwho.is is free and needs no API key. It works at city level, not GPS level.
/// This is the fallback when Mac location is not available.
pub fn fetch_location(client: &Client) -> Result<Location> {
    let response = client
        .get(LOCATION_URL)
        .send()
        .context("Could not reach the location service (ipwho.is)")?;
    let status = response.status();
    let body = response
        .text()
        .context("Could not read the location service response")?;
    let payload: IpWhoResponse = serde_json::from_str(&body).with_context(|| {
        format!("Location service returned an unexpected response (HTTP {status})")
    })?;

    if !payload.success {
        bail!(
            "Location service error: {}",
            payload
                .message
                .unwrap_or_else(|| "unknown error".to_string())
        );
    }

    let latitude = payload
        .latitude
        .filter(|value| value.is_finite() && (-90.0..=90.0).contains(value))
        .context("Location service did not return a valid latitude")?;
    let longitude = payload
        .longitude
        .filter(|value| value.is_finite() && (-180.0..=180.0).contains(value))
        .context("Location service did not return a valid longitude")?;

    Ok(Location {
        city: clean_name(payload.city),
        region: clean_name(payload.region),
        country: clean_name(payload.country),
        latitude,
        longitude,
    })
}

/// Gets the current weather from Open-Meteo. This API is free and needs no key.
pub fn fetch_weather(client: &Client, latitude: f64, longitude: f64) -> Result<Weather> {
    let query = [
        ("latitude", latitude.to_string()),
        ("longitude", longitude.to_string()),
        (
            "current",
            "temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m"
                .to_string(),
        ),
        (
            "daily",
            "temperature_2m_max,temperature_2m_min,weather_code".to_string(),
        ),
        ("forecast_days", "7".to_string()),
        ("temperature_unit", "celsius".to_string()),
        ("wind_speed_unit", "kmh".to_string()),
        ("timezone", "auto".to_string()),
    ];

    let response = client
        .get(WEATHER_URL)
        .query(&query)
        .send()
        .context("Could not reach the weather service (Open-Meteo)")?;
    let status = response.status();
    let body = response
        .text()
        .context("Could not read the weather service response")?;
    let payload: Value = serde_json::from_str(&body).with_context(|| {
        format!("Weather service returned an unexpected response (HTTP {status})")
    })?;

    if let Some(reason) = payload.get("reason").and_then(Value::as_str) {
        bail!("Weather service error: {reason}");
    }
    if !status.is_success() {
        bail!("Weather service returned HTTP {status}");
    }

    let payload: OpenMeteoResponse = serde_json::from_value(payload)
        .context("Weather service returned an unexpected response")?;
    let current = payload.current;

    if !current.temperature_2m.is_finite() {
        bail!("Weather service did not return a valid temperature");
    }

    let forecast = payload
        .daily
        .map(|daily| build_forecast(&daily))
        .unwrap_or_default();

    Ok(Weather {
        time: current.time,
        temperature_c: current.temperature_2m,
        apparent_temperature_c: current.apparent_temperature,
        relative_humidity_pct: current.relative_humidity_2m,
        wind_speed_kmh: current.wind_speed_10m,
        weather_code: current.weather_code,
        forecast,
    })
}

fn build_forecast(daily: &DailyWeather) -> Vec<ForecastDay> {
    let mut days = Vec::new();
    for (index, date) in daily.time.iter().enumerate() {
        let max_c = daily.temperature_2m_max.get(index).copied().flatten();
        let min_c = daily.temperature_2m_min.get(index).copied().flatten();
        let (Some(max_c), Some(min_c)) = (max_c, min_c) else {
            continue;
        };
        if !max_c.is_finite() || !min_c.is_finite() {
            continue;
        }
        let weather_code = daily.weather_code.get(index).copied().flatten();
        days.push(ForecastDay {
            date: date.clone(),
            min_c,
            max_c,
            weather_code,
        });
    }
    days
}

/// Turns a WMO weather code from Open-Meteo into a short description.
pub fn weather_description(code: u16) -> &'static str {
    match code {
        0 => "Clear sky",
        1 => "Mainly clear",
        2 => "Partly cloudy",
        3 => "Overcast",
        45 => "Fog",
        48 => "Depositing rime fog",
        51 => "Light drizzle",
        53 => "Moderate drizzle",
        55 => "Dense drizzle",
        56 => "Light freezing drizzle",
        57 => "Dense freezing drizzle",
        61 => "Slight rain",
        63 => "Moderate rain",
        65 => "Heavy rain",
        66 => "Light freezing rain",
        67 => "Heavy freezing rain",
        71 => "Slight snow",
        73 => "Moderate snow",
        75 => "Heavy snow",
        77 => "Snow grains",
        80 => "Slight rain showers",
        81 => "Moderate rain showers",
        82 => "Violent rain showers",
        85 => "Slight snow showers",
        86 => "Heavy snow showers",
        95 => "Thunderstorm",
        96 => "Thunderstorm with slight hail",
        99 => "Thunderstorm with heavy hail",
        _ => "Unknown conditions",
    }
}

pub fn clean_name(value: Option<String>) -> Option<String> {
    value
        .map(|name| name.trim().to_string())
        .filter(|name| !name.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn weather_codes_have_descriptions() {
        assert_eq!(weather_description(0), "Clear sky");
        assert_eq!(weather_description(63), "Moderate rain");
        assert_eq!(weather_description(999), "Unknown conditions");
    }

    #[test]
    fn forecast_skips_days_with_missing_values() {
        let daily: DailyWeather = serde_json::from_str(
            r#"{
                "time": ["2026-12-19", "2026-12-20", "2026-12-21"],
                "temperature_2m_max": [30.5, null, 31.0],
                "temperature_2m_min": [20.1, 19.0, 21.2],
                "weather_code": [0, 3, 61]
            }"#,
        )
        .unwrap();

        let days = build_forecast(&daily);

        assert_eq!(days.len(), 2);
        assert_eq!(days[0].date, "2026-12-19");
        assert_eq!(days[0].min_c, 20.1);
        assert_eq!(days[0].max_c, 30.5);
        assert_eq!(days[0].weather_code, Some(0));
        assert_eq!(days[1].date, "2026-12-21");
        assert_eq!(days[1].weather_code, Some(61));
    }

    #[test]
    fn location_names_skip_duplicates_and_empty_parts() {
        let location = Location {
            city: Some("Kochi".to_string()),
            region: Some("Kochi".to_string()),
            country: Some("India".to_string()),
            latitude: 9.97,
            longitude: 76.27,
        };

        assert_eq!(location.full_place(), "Kochi, India");
        assert_eq!(location.short_place(), "Kochi");
    }
}
