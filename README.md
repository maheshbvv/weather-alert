# Climate Alert

A small Rust program for your Mac. It checks the weather at your current location and at any other places you save, and alerts you on your Mac and on Telegram when the temperature drops below the low limit for that place (20°C by default, and you can set it for each place in the window). You can also set a high limit, and it alerts when the temperature goes above it. It also shows a 7-day forecast and alerts you when a forecast day goes below or above a limit. You can choose the alert sound on your Mac.

- **Forecast:** Open-Meteo gives the 7-day daily forecast (high and low for each day).
- **Location:** Climate Alert scans nearby Wi-Fi networks and asks Apple's Wi-Fi location service for the Mac's own position first. If that fails, it asks macOS Location Services. If both fail, [ipwho.is](https://ipwho.is/) uses your public internet address instead. Place names come from OpenStreetMap Nominatim. All need no API key.
- **Weather:** [Open-Meteo](https://open-meteo.com/) gives the current conditions. It needs no API key.
- **Mac alert:** a banner with a sound and the Climate Alert app icon, sent by a small helper app named Climate Alert. You can pick the sound: the Mac default, a silent alert, an Apple system sound, or any audio file such as mp3.
- **Telegram alert:** a message sent by your own Telegram bot.
- **Locations window:** a small Mac app to search for places, add them to your list, remove them, set alert temperatures, and see their current temperature.

## Alert behavior

- Every place is tracked on its own: your current location and each saved place.
- Each place has its own low limit. It is 20°C by default. You can change it in the window for your current location and for each saved place.
- Each place can also have a high limit. Turn it on in the window to get an alert when the temperature goes above it.
- Both triggers have an on/off switch in the window: **Alert below** and **Alert above**, for your current location and for each saved place. Turn a switch off to stop alerts for that trigger. The limit temperature stays saved while the switch is off. A trigger that is off sends no alert for the current temperature and no alert for the 7-day forecast.
- The first check below the low limit, or above the high limit, for a place sends an alert on each channel. The alert names that place, the limit and the temperature.
- More checks past the limit stay quiet. It does not repeat the banner or message.
- When the temperature for that place goes back to the safe side of the limit (at or above the low limit, at or below the high limit), the alert resets. The next crossing sends a new alert.
- The 7-day forecast is checked too. When a forecast day's low goes below the low limit, or a forecast day's high goes above the high limit, it sends one alert that lists the days. Each forecast day is alerted once. When the forecast adds a new crossing day, it sends a new alert with only the new days.
- Forecast alerts use the same limits as the current temperature. A saved place with no high limit gets no forecast high alert.
- Mac and Telegram are tracked separately. If one channel fails, it retries on the next check. The channel that already succeeded is not alerted again.
- The program checks your location again on every run, so it follows you where you go.
- Mac location uses Wi-Fi and nearby networks, not GPS. It is usually accurate to a few dozen to a few hundred metres. The last Mac location is cached for 15 minutes, so a quick re-check does not scan again.
- The IP fallback is city-level only. A VPN can make it point to the wrong place.

## Setup

You need macOS, Rust, and an internet connection.

The project already has a `.env` file with default settings. You can also set the Telegram values in the Settings window.

### Telegram bot (Settings window)

1. Build and open the Mac app (see below).
2. Press the **gear** button in the toolbar.
3. In Telegram, open **@BotFather** and send `/newbot`. Copy the token into **Bot token**.
4. Open your new bot in Telegram and send `/start`. A bot cannot message you until you message it first.
5. Press **Find Chat ID** and press your chat in the list. Or type your chat ID in **Chat ID**. For a group chat, add the bot to the group and send a message there first.
6. Press **Send Test Message** to check it, then press **Save** and **Done**.

Leave both fields blank if you want Mac alerts only. The alert program reads these values on the next check. The bot token is saved in the macOS Keychain, not as plain text in a file. The chat ID is saved in the shared settings file. Values in Settings are used before the values in `.env`.

### Telegram bot (.env file)

You can still set the values in `.env`:

```dotenv
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=
ALERT_THRESHOLD_C=20
POLL_SECONDS=600
```

1. Send `/newbot` to **@BotFather** and copy the token to `TELEGRAM_BOT_TOKEN`.
2. Send `/start` to your new bot.
3. Run `cargo run --release -- telegram-chat-id` and put the printed chat ID in `TELEGRAM_CHAT_ID`.

### Other locations window

Build and open the small Mac app:

```sh
./scripts/build-ui.sh
open dist/ClimateAlert.app
```

The window has a blurred, see-through background and cards tinted by the weather. The window shows:

- **Current Location:** a large weather card with the place name, temperature, condition, feels-like temperature, humidity and wind. "This Mac" means Mac location; if Mac location is not available, the card uses the network (IP) location and says "Network location" instead.
- **Saved Places:** each saved place with a weather icon, its temperature and condition. The temperature colour shows how warm or cool it is (blue and indigo for cold, teal and green for mild, orange and red for hot). Press the X button in the top-right corner of a place card to remove a place.
- **Alerts switch:** each saved place has a bell switch. On (orange bell) means the alert program sends Mac and Telegram alerts for that place. Off (grey bell) means the alert program skips that place and sends no alerts for it. The alert program reads the switch from `locations.json`, so changes apply on the next check. Your current Mac location always has alerts on.
- **Low alert limit:** the current location card and each saved place have an **Alert below** row with − and + buttons and a switch on the right. Press − or + to change the low limit by 1°C. The range is −30°C to 50°C. Turn the switch off to stop low alerts; the row shows **Off** and keeps the limit. The controls for a saved place are disabled while its main alerts switch is off. A new saved place starts with the current location limit and switch. Changes save at once and apply on the next check.
- **High alert limit:** the current location card and each saved place have an **Alert above** row with − and + buttons and a switch on the right. Turn the switch on to get a high alert; it starts at 30°C (or the current location high limit for a new saved place). Press − or + to change the high limit by 1°C. Turn the switch off to stop high alerts; the row shows **Off** and keeps the limit.
- **7-Day Forecast:** a card under the current location shows the next 7 days with the day, a weather icon, the high and the low. Each saved place has a **7-day forecast** row; press it to show or hide its 7-day forecast.
- **Alert sound:** a card at the bottom sets the sound for Mac alerts. Pick **Default**, **None (silent)**, an Apple system sound from the list, or press **Choose File…** to use an mp3, m4a, aiff or wav file from your Mac. Press the play button to hear the selected sound.
- **Search:** type a city name in the search field at the top right. Results appear in the **Search Results** panel. Press **Add** next to a result to save it. Search uses OpenStreetMap Nominatim first, so small villages work; it falls back to Open-Meteo.

The **Settings** window (gear button in the toolbar) holds the Telegram bot token and chat ID. It also has **Find Chat ID** to list chats that sent a message to your bot, and **Send Test Message** to check them. The alert program reads these values on the next check. The bot token is stored in the macOS Keychain (service `local.climate-alert.telegram`, account `bot-token`), so it is encrypted by macOS. An old plaintext `telegram_bot_token` in the JSON file is moved to the Keychain when the window opens.

Saved places are stored in `~/Library/Application Support/ClimateAlert/locations.json`. The top-level `telegram_chat_id` holds the Telegram chat ID from Settings (missing means use `.env`). The top-level `threshold_c` is the low alert limit for your current location, `low_enabled` is its low alert switch (missing means on), `threshold_high_c` is its high alert limit, `high_enabled` is its high alert switch (missing means on when a high limit is set), and `alert_sound` is the Mac alert sound (`default`, `none`, `system:<Name>`, or a file path). Each place can have an `alerts` true/false flag (missing means on), its own `threshold_c` (missing means the current location limit), `low_enabled` (missing means on), `threshold_high_c` (missing means no high limit), and `high_enabled` (missing means on when a high limit is set). The alert program reads this file on every check, so changes apply without a restart. Your current Mac location is always checked and cannot be removed from the list.

Press the refresh button in the toolbar to load the weather again. The window also refreshes by itself every 10 minutes. The footer shows the last update time.

If `threshold_c` is missing from the file, the current location uses `ALERT_THRESHOLD_C` from `.env` (default 20°C).

### Mac location permission

The first check builds a small helper app at `~/Library/Application Support/ClimateAlert/ClimateLocation.app` and asks macOS for location access. Click **Allow**. If you rebuild the program and the helper is rebuilt, macOS may ask again; click **Allow** again.

The helper is built with `swiftc`, so the Xcode Command Line Tools must be installed. It first uses its last result if it is less than 15 minutes old. Otherwise it scans nearby Wi-Fi networks and asks Apple's Wi-Fi location service for their position. If that fails, it listens for up to 32 seconds for a macOS Location Services fix. If location is denied, missing, too slow, or the helper cannot be built, the program uses IP location and prints a note in the log. IP location is only city-level and can point to a nearby town such as Malappuram instead of your village, so the window marks it as "Network location".

To change the permission later, open **System Settings > Privacy & Security > Location Services** and find **ClimateLocation**.

### Mac notification permission

The first Mac alert builds a small helper app at `~/Library/Application Support/ClimateAlert/ClimateNotify.app`. It sends the banner and carries the Climate Alert app icon. The first run asks macOS for notification access. Click **Allow**.

If you miss the prompt or click **Don't Allow**, open **System Settings > Notifications > Climate Alert** and turn on **Allow Notifications**. Then run `cargo run --release -- --test-notify` to check.

### App icon

The icon is a blue rounded square with a white cloud and a snowflake. It is in `assets/AppIcon.icns` and is used by the locations window and by Mac notifications. To change the drawing in `scripts/make-icon.swift` and rebuild the icon file:

```sh
./scripts/make-icon.sh
```

### Test

```sh
cargo run --release -- --test-notify
```

This sends a test banner and a test Telegram message. You can also run one weather check:

```sh
cargo run --release -- --once
```

If the Mac banner does not appear, check **System Settings > Notifications > Climate Alert** and turn on **Allow Notifications**. The first alert may ask for permission.

## Run

Check once:

```sh
cargo run --release -- --once
```

Keep checking in the terminal until you press `Ctrl+C`:

```sh
cargo run --release
```

### Start at login

Install it as a macOS login item:

```sh
./scripts/launchd.sh install
```

The script builds the release binary, writes `~/Library/LaunchAgents/com.local.climate-alert.plist`, and starts the program. It runs at login and restarts if it stops. View the logs with:

```sh
tail -f ~/Library/Logs/climate-alert.log ~/Library/Logs/climate-alert.err.log
```

Remove it from login:

```sh
./scripts/launchd.sh uninstall
```

Make sure `.env` has your final values before you install the login item. To use a different settings file, set `CLIMATE_ENV_FILE` to its path.

## Settings

| Variable | Default | Meaning |
| --- | --- | --- |
| `TELEGRAM_BOT_TOKEN` | blank | Token from @BotFather. |
| `TELEGRAM_CHAT_ID` | blank | Chat that receives the Telegram alert. |
| `ALERT_THRESHOLD_C` | `20` | Default low alert limit in °C. Used where you are now and for saved places with no own limit, when the window has not set a limit. |
| `POLL_SECONDS` | `600` | Seconds between checks. Must be at least 5. |
| `CLIMATE_ENV_FILE` | `.env` | Optional path to a different settings file. |

Both web services are free and need no account. Respect their fair-use limits if you change `POLL_SECONDS` to a very small value.

## Commands

Run these from the project folder. `cargo run --release --` runs the built program. You can also use `./target/release/climate-alert` in place of it after `cargo build --release`.

```sh
cargo run --release                              # Check now, then keep checking (Ctrl+C to stop)
cargo run --release -- --once                    # Check once and exit
cargo run --release -- --test-notify             # Send test notifications
cargo run --release -- telegram-chat-id          # List chats that messaged your bot
cargo run --release -- --help                    # Show help
```

`--once` can send real Mac and Telegram alerts if the weather crosses an alert limit. For daily use, install the login item with `./scripts/launchd.sh install`, then you do not need to run these commands.
