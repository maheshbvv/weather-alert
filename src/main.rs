mod locations;
mod mac_location;
mod mac_notify;
mod notify;
mod telegram;
mod weather;

use anyhow::{Context, Result, bail};
use notify::{
    AlertMessage, AlertState, ForecastState, Limit, Observation, format_alert,
    format_forecast_alert, format_threshold, forecast_crossings, send_mac_notification,
};
use reqwest::blocking::Client;
use std::collections::{HashMap, HashSet};
use std::env;
use std::fmt::Display;
use std::path::Path;
use std::str::FromStr;
use std::thread;
use std::time::Duration;
use telegram::TelegramClient;

const KEYCHAIN_SERVICE: &str = "local.climate-alert.telegram";
const KEYCHAIN_ACCOUNT: &str = "bot-token";

const USAGE: &str = "\
Climate Alert: tell me when the temperature goes below or above a limit where I am,
and when the 7-day forecast crosses it.

Usage:
  climate-alert                   Check now, then check again every POLL_SECONDS
  climate-alert --once            Check once and exit
  climate-alert --test-notify     Send a test Mac notification and Telegram message
  climate-alert telegram-chat-id  Find the chat ID for your Telegram bot
  climate-alert --help            Show this help

Settings in .env:
  TELEGRAM_BOT_TOKEN   Bot token from @BotFather (needed for Telegram)
  TELEGRAM_CHAT_ID     Chat ID from `climate-alert telegram-chat-id`
  ALERT_THRESHOLD_C    Alert below this temperature in °C (default: 20)
                       Used where you are now and for places with no own threshold
  POLL_SECONDS         Seconds between checks (default: 600)

You can also set the Telegram bot token and chat ID in Settings in the
Climate Alert window. The token is kept in the macOS Keychain. Values set
there are used before .env.
";

enum CliAction {
    Run { once: bool },
    TestNotify,
    TelegramChatId,
    Help,
}

struct Config {
    threshold_c: f64,
    poll: Duration,
    telegram: Option<TelegramSettings>,
}

struct TelegramSettings {
    token: String,
    chat_id: String,
}

fn main() {
    if let Err(error) = run() {
        eprintln!("Error: {error:#}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    let args: Vec<String> = env::args().skip(1).collect();
    let action = parse_args(&args)?;
    if matches!(action, CliAction::Help) {
        print!("{USAGE}");
        return Ok(());
    }

    load_dotenv()?;

    match action {
        CliAction::Run { once } => {
            let config = Config::from_env()?;
            run_checks(&config, once)
        }
        CliAction::TestNotify => run_test_notify(),
        CliAction::TelegramChatId => run_telegram_chat_id(),
        CliAction::Help => unreachable!(),
    }
}

fn parse_args(args: &[String]) -> Result<CliAction> {
    match args {
        [] => Ok(CliAction::Run { once: false }),
        [flag] if flag == "--once" => Ok(CliAction::Run { once: true }),
        [flag] if flag == "--test-notify" => Ok(CliAction::TestNotify),
        [command] if command == "telegram-chat-id" => Ok(CliAction::TelegramChatId),
        [flag] if flag == "--help" || flag == "-h" => Ok(CliAction::Help),
        _ => bail!("Unknown option: {}\n\n{USAGE}", args.join(" ")),
    }
}

fn load_dotenv() -> Result<()> {
    if let Some(path) = optional_env("CLIMATE_ENV_FILE") {
        dotenvy::from_filename(&path)
            .with_context(|| format!("Could not load settings from {path}"))?;
    } else if Path::new(".env").exists() {
        dotenvy::dotenv().context("Could not load settings from .env")?;
    }
    Ok(())
}

impl Config {
    fn from_env() -> Result<Self> {
        let threshold_c: f64 = env_or("ALERT_THRESHOLD_C", 20.0)?;
        if !threshold_c.is_finite() {
            bail!("ALERT_THRESHOLD_C must be a valid number");
        }

        let poll_seconds: u64 = env_or("POLL_SECONDS", 600)?;
        if poll_seconds < 5 {
            bail!("POLL_SECONDS must be at least 5");
        }

        Ok(Self {
            threshold_c,
            poll: Duration::from_secs(poll_seconds),
            telegram: load_telegram_settings()?,
        })
    }
}

/// Reads the bot token from the macOS Keychain.
fn keychain_token() -> Option<String> {
    let output = std::process::Command::new("/usr/bin/security")
        .args([
            "find-generic-password",
            "-s",
            KEYCHAIN_SERVICE,
            "-a",
            KEYCHAIN_ACCOUNT,
            "-w",
        ])
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
    (!text.is_empty()).then_some(text)
}

fn load_telegram_settings() -> Result<Option<TelegramSettings>> {
    let store = locations::load().unwrap_or_default();
    let token = keychain_token()
        .or_else(|| stored_value(store.telegram_bot_token))
        .or_else(|| optional_env("TELEGRAM_BOT_TOKEN"));
    let chat_id = stored_value(store.telegram_chat_id).or_else(|| optional_env("TELEGRAM_CHAT_ID"));

    match (token, chat_id) {
        (None, None) => Ok(None),
        (Some(token), Some(chat_id)) => Ok(Some(TelegramSettings { token, chat_id })),
        (Some(_), None) => {
            eprintln!(
                "Telegram bot token is set, but the chat ID is missing. \
                 Add it in Settings in the Climate Alert window. Telegram alerts are off."
            );
            Ok(None)
        }
        (None, Some(_)) => {
            eprintln!(
                "Telegram chat ID is set, but the bot token is missing. \
                 Add it in Settings in the Climate Alert window. Telegram alerts are off."
            );
            Ok(None)
        }
    }
}

fn stored_value(value: Option<String>) -> Option<String> {
    value
        .map(|text| text.trim().to_string())
        .filter(|text| !text.is_empty())
}

fn env_or<T>(name: &str, default: T) -> Result<T>
where
    T: FromStr,
    T::Err: Display,
{
    match optional_env(name) {
        Some(raw) => raw
            .parse::<T>()
            .map_err(|error| anyhow::anyhow!("{name} has an invalid value: {error}")),
        None => Ok(default),
    }
}

fn optional_env(name: &str) -> Option<String> {
    env::var(name)
        .ok()
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty())
}

fn run_checks(config: &Config, once: bool) -> Result<()> {
    let http = weather::build_http_client()?;
    let telegram = match &config.telegram {
        Some(settings) => Some(
            TelegramClient::new(&settings.token).context("Could not set up the Telegram client")?,
        ),
        None => None,
    };

    if config.telegram.is_none() {
        println!("Telegram is not set up. Only Mac alerts will be sent.");
    }

    if !once {
        let store = locations::load().unwrap_or_default();
        let low = store
            .low_enabled
            .unwrap_or(true)
            .then(|| store.threshold_c.unwrap_or(config.threshold_c));
        let high = store
            .threshold_high_c
            .filter(|_| store.high_enabled.unwrap_or(true));
        println!(
            "Climate Alert started. Checking every {} seconds and alerting {}.",
            config.poll.as_secs(),
            limits_summary(low, high)
        );
    }

    let mut states: HashMap<String, PlaceState> = HashMap::new();

    loop {
        let result = check_all(&http, config, telegram.as_ref(), &mut states);
        if let Err(error) = result {
            if once {
                return Err(error);
            }
            eprintln!("Check failed: {error:#}");
        }

        if once {
            break;
        }
        thread::sleep(config.poll);
    }

    Ok(())
}

/// Alert tracking for one place: current temperature and weekly forecast.
struct PlaceState {
    low: AlertState,
    high: AlertState,
    forecast_low: ForecastState,
    forecast_high: ForecastState,
}

impl Default for PlaceState {
    fn default() -> Self {
        Self {
            low: AlertState::below(),
            high: AlertState::above(),
            forecast_low: ForecastState::default(),
            forecast_high: ForecastState::default(),
        }
    }
}

fn check_all(
    http: &Client,
    config: &Config,
    telegram: Option<&TelegramClient>,
    states: &mut HashMap<String, PlaceState>,
) -> Result<()> {
    let store = match locations::load() {
        Ok(file) => file,
        Err(error) => {
            eprintln!("Could not load saved locations: {error:#}");
            locations::StoreFile::default()
        }
    };
    let default_threshold = store.threshold_c.unwrap_or(config.threshold_c);
    let default_low = store
        .low_enabled
        .unwrap_or(true)
        .then_some(default_threshold);
    let default_high = store
        .threshold_high_c
        .filter(|_| store.high_enabled.unwrap_or(true));
    let sound = store.alert_sound.clone();

    let current = current_location(http);
    let current_error = match &current {
        Ok(location) => {
            let state = states.entry("current".to_string()).or_default();
            check_location(
                http,
                config,
                telegram,
                default_low,
                default_high,
                sound.as_deref(),
                state,
                location,
            )
            .err()
        }
        Err(_) => None,
    };

    let keep: HashSet<String> = store.locations.iter().map(|item| item.key()).collect();
    states.retain(|key, _| key == "current" || keep.contains(key));

    for item in store.locations {
        let location = item.to_location();
        if !item.alerts {
            states.remove(&item.key());
            println!("{}: Alerts are off. No alert.", location.full_place());
            continue;
        }
        let threshold_c = item
            .low_enabled()
            .then(|| item.threshold_c.unwrap_or(default_threshold));
        let high_c = if item.high_enabled() {
            item.threshold_high_c
        } else {
            None
        };
        let state = states.entry(item.key()).or_default();
        if let Err(error) = check_location(
            http,
            config,
            telegram,
            threshold_c,
            high_c,
            sound.as_deref(),
            state,
            &location,
        ) {
            eprintln!("{}: {error:#}", location.full_place());
        }
    }

    match (current, current_error) {
        (Err(error), _) => Err(error),
        (Ok(_), Some(error)) => Err(error),
        (Ok(_), None) => Ok(()),
    }
}

fn current_location(http: &Client) -> Result<weather::Location> {
    match mac_location::fetch_location(http) {
        Ok(location) => Ok(location),
        Err(error) => {
            eprintln!("Mac location not available: {error:#}. Using IP location.");
            weather::fetch_location(http)
        }
    }
}

fn check_location(
    http: &Client,
    config: &Config,
    telegram: Option<&TelegramClient>,
    threshold_low_c: Option<f64>,
    threshold_high_c: Option<f64>,
    sound: Option<&str>,
    state: &mut PlaceState,
    location: &weather::Location,
) -> Result<()> {
    let weather = weather::fetch_weather(http, location.latitude, location.longitude)?;
    let place = location.full_place();

    // Current temperature: alert below the low limit, when the switch is on.
    if let Some(low_c) = threshold_low_c {
        let low_text = format_threshold(low_c);
        let observation = state.low.observe(weather.temperature_c, low_c);
        log_observation(&place, weather.temperature_c, &low_text, Limit::Below, observation);
        if matches!(observation, Observation::Entered | Observation::Staying) {
            let alert = format_alert(&weather, location, low_c, Limit::Below);
            send_alert(&alert, &mut state.low, config, telegram, sound);
        }
    } else {
        println!("{place}: Low alert is off.");
    }

    // Current temperature: alert above the high limit, when the switch is on.
    if let Some(high_c) = threshold_high_c {
        let high_text = format_threshold(high_c);
        let observation = state.high.observe(weather.temperature_c, high_c);
        log_observation(&place, weather.temperature_c, &high_text, Limit::Above, observation);
        if matches!(observation, Observation::Entered | Observation::Staying) {
            let alert = format_alert(&weather, location, high_c, Limit::Above);
            send_alert(&alert, &mut state.high, config, telegram, sound);
        }
    } else {
        println!("{place}: High alert is off.");
    }

    // Weekly forecast: alert when a forecast day crosses an enabled limit.
    if let Some(low_c) = threshold_low_c {
        check_forecast(
            &weather.forecast,
            location,
            low_c,
            Limit::Below,
            &mut state.forecast_low,
            config,
            telegram,
            sound,
        );
    }
    if let Some(high_c) = threshold_high_c {
        check_forecast(
            &weather.forecast,
            location,
            high_c,
            Limit::Above,
            &mut state.forecast_high,
            config,
            telegram,
            sound,
        );
    }

    Ok(())
}

fn log_observation(
    place: &str,
    temperature_c: f64,
    threshold: &str,
    limit: Limit,
    observation: Observation,
) {
    let word = limit.word();
    match observation {
        Observation::Entered => println!(
            "{place}: {temperature_c:.1}°C. Crossed {word} {threshold}°C. Sending alert."
        ),
        Observation::Staying => {
            println!("{place}: {temperature_c:.1}°C. Still {word} {threshold}°C.")
        }
        Observation::Recovered => {
            let side = match limit {
                Limit::Below => "at or above",
                Limit::Above => "at or below",
            };
            println!("{place}: {temperature_c:.1}°C. Back {side} {threshold}°C. Alert reset.")
        }
        Observation::Normal => {
            let side = match limit {
                Limit::Below => "at or above",
                Limit::Above => "at or below",
            };
            println!("{place}: {temperature_c:.1}°C. {side} {threshold}°C. No alert.")
        }
    }
}

fn send_alert(
    alert: &AlertMessage,
    state: &mut AlertState,
    config: &Config,
    telegram: Option<&TelegramClient>,
    sound: Option<&str>,
) {
    if !state.mac_sent() && try_mac(alert, sound) {
        state.mark_mac_sent();
    }
    if !state.telegram_sent() && try_telegram(telegram, config, alert) {
        state.mark_telegram_sent();
    }
}

fn try_mac(alert: &AlertMessage, sound: Option<&str>) -> bool {
    match send_mac_notification(&alert.title, &alert.body, sound) {
        Ok(()) => {
            println!("Mac alert sent.");
            true
        }
        Err(error) => {
            eprintln!("Mac alert failed: {error:#}");
            false
        }
    }
}

fn try_telegram(
    telegram: Option<&TelegramClient>,
    config: &Config,
    alert: &AlertMessage,
) -> bool {
    let (Some(client), Some(settings)) = (telegram, config.telegram.as_ref()) else {
        return true;
    };
    match client.send_message(&settings.chat_id, &alert.telegram_text()) {
        Ok(()) => {
            println!("Telegram alert sent.");
            true
        }
        Err(error) => {
            eprintln!("Telegram alert failed: {error:#}");
            false
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn check_forecast(
    forecast: &[weather::ForecastDay],
    location: &weather::Location,
    threshold_c: f64,
    limit: Limit,
    state: &mut ForecastState,
    config: &Config,
    telegram: Option<&TelegramClient>,
    sound: Option<&str>,
) {
    if forecast.is_empty() {
        return;
    }
    let crossings = forecast_crossings(forecast, threshold_c, limit);
    let ready = state.check(&crossings, |new| {
        format_forecast_alert(location, threshold_c, limit, new)
    });
    if !ready {
        return;
    }
    let Some(message) = state.pending_message().cloned() else {
        return;
    };

    if !state.pending_mac_sent() && try_mac(&message, sound) {
        state.mark_mac_sent();
    }
    if !state.pending_telegram_sent() && try_telegram(telegram, config, &message) {
        state.mark_telegram_sent();
    }
    state.finish_if_done(config.telegram.is_some());
}

fn limits_summary(low_c: Option<f64>, high_c: Option<f64>) -> String {
    match (low_c, high_c) {
        (Some(low), Some(high)) => format!(
            "below {}°C and above {}°C",
            format_threshold(low),
            format_threshold(high)
        ),
        (Some(low), None) => format!("below {}°C", format_threshold(low)),
        (None, Some(high)) => format!("above {}°C", format_threshold(high)),
        (None, None) => "at no limit (both triggers are off)".to_string(),
    }
}

fn run_test_notify() -> Result<()> {
    let config = Config::from_env()?;
    let store = locations::load().ok();
    let low_enabled = store
        .as_ref()
        .map(|file| file.low_enabled.unwrap_or(true))
        .unwrap_or(true);
    let threshold_c = store
        .as_ref()
        .and_then(|file| file.threshold_c)
        .unwrap_or(config.threshold_c);
    let low_c = low_enabled.then_some(threshold_c);
    let high_c = store.as_ref().and_then(|file| {
        file.threshold_high_c
            .filter(|_| file.high_enabled.unwrap_or(true))
    });
    let sound = store.as_ref().and_then(|file| file.alert_sound.as_deref());
    let limits = limits_summary(low_c, high_c);
    let ready = if low_c.is_none() && high_c.is_none() {
        "alerts are ready, but both triggers (Alert below and Alert above) are off.".to_string()
    } else {
        format!(
            "alerts are ready. You will get one when it goes {limits}, or when the 7-day forecast does."
        )
    };
    let mut failures = Vec::new();

    let title = "Climate Alert test";
    let body = format!("Mac {ready}");
    match send_mac_notification(title, &body, sound) {
        Ok(()) => println!("Mac test notification sent."),
        Err(error) => failures.push(format!("Mac: {error:#}")),
    }

    match &config.telegram {
        Some(settings) => {
            let text = format!("✅ Climate Alert test\n\nTelegram {ready}");
            let result = TelegramClient::new(&settings.token)
                .and_then(|client| client.send_message(&settings.chat_id, &text));

            match result {
                Ok(()) => println!("Telegram test message sent."),
                Err(error) => failures.push(format!("Telegram: {error:#}")),
            }
        }
        None => println!("Telegram is not set up. Telegram test skipped."),
    }

    if failures.is_empty() {
        Ok(())
    } else {
        bail!("Test notification failed: {}", failures.join("; "))
    }
}

fn run_telegram_chat_id() -> Result<()> {
    let store = locations::load().unwrap_or_default();
    let token = keychain_token()
        .or_else(|| stored_value(store.telegram_bot_token))
        .or_else(|| optional_env("TELEGRAM_BOT_TOKEN"))
        .context(
            "Telegram bot token is not set. Add it in Settings in the Climate Alert window \
             (or in .env), send /start to your bot, then try again.",
        )?;
    let client = TelegramClient::new(&token)?;
    let chats = client.recent_chats()?;

    if chats.is_empty() {
        println!(
            "No chats found. Open your bot in Telegram, send /start, then run this command again."
        );
        return Ok(());
    }

    println!("Found these chats:");
    for chat in chats {
        println!("  Chat ID: {} ({})", chat.id, chat.name);
    }
    println!("Put the chat ID in Settings in the Climate Alert window (or in TELEGRAM_CHAT_ID in .env).");
    Ok(())
}
