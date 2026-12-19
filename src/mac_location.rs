use anyhow::{Context, Result, bail};
use reqwest::blocking::Client;
use serde::Deserialize;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use crate::weather::{Location, clean_name};

const HELPER_SOURCE: &str = include_str!("../helper/LocationHelper.swift");
const HELPER_VERSION: &str = concat!(env!("CARGO_PKG_VERSION"), "-3");
const HELPER_BUNDLE_ID: &str = "local.climate.location-helper";
const HELPER_EXECUTABLE: &str = "ClimateLocation";
const HELPER_TIMEOUT: Duration = Duration::from_secs(45);
const GEOCODE_URL: &str = "https://nominatim.openstreetmap.org/reverse";

/// Gets the Mac's current location from macOS Location Services, then looks up
/// place names for it with OpenStreetMap Nominatim.
/// The first run asks for location permission.
pub fn fetch_location(client: &Client) -> Result<Location> {
    let app = ensure_helper()?;
    let (latitude, longitude) = run_helper(&app)?;
    let (city, region, country) =
        reverse_geocode(client, latitude, longitude).unwrap_or((None, None, None));

    Ok(Location {
        city,
        region,
        country,
        latitude,
        longitude,
    })
}

fn support_dir() -> Result<PathBuf> {
    let home = env::var("HOME").context("HOME is not set")?;
    Ok(Path::new(&home)
        .join("Library")
        .join("Application Support")
        .join("ClimateAlert"))
}

fn ensure_helper() -> Result<PathBuf> {
    let dir = support_dir()?;
    let app = dir.join("ClimateLocation.app");
    let version_file = dir.join("helper.version");
    let executable = app.join("Contents").join("MacOS").join(HELPER_EXECUTABLE);

    if executable.is_file()
        && fs::read_to_string(&version_file)
            .map(|version| version.trim() == HELPER_VERSION)
            .unwrap_or(false)
    {
        return Ok(app);
    }

    build_helper(&dir, &app, &version_file)?;
    Ok(app)
}

fn build_helper(dir: &Path, app: &Path, version_file: &Path) -> Result<()> {
    fs::create_dir_all(dir).context("Could not create the ClimateAlert support folder")?;

    let swiftc = Path::new("/usr/bin/swiftc");
    if !swiftc.is_file() {
        bail!("swiftc is not installed. Install the Xcode Command Line Tools to use Mac location.");
    }

    let work_app = dir.join(format!("ClimateLocation.build-{}", std::process::id()));
    let _ = fs::remove_dir_all(&work_app);
    let contents = work_app.join("Contents");
    let macos = contents.join("MacOS");
    fs::create_dir_all(&macos).context("Could not create the helper app folder")?;

    let source = dir.join("LocationHelper.swift");
    fs::write(&source, HELPER_SOURCE).context("Could not write the helper source")?;

    let output = Command::new(swiftc)
        .arg("-O")
        .arg("-o")
        .arg(macos.join(HELPER_EXECUTABLE))
        .arg(&source)
        .output()
        .context("Could not start swiftc")?;
    let _ = fs::remove_file(&source);
    if !output.status.success() {
        let _ = fs::remove_dir_all(&work_app);
        bail!(
            "Could not build the Mac location helper: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }

    let plist = format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>{HELPER_BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>
    <string>{HELPER_EXECUTABLE}</string>
    <key>CFBundleName</key>
    <string>ClimateLocation</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSLocationUsageDescription</key>
    <string>Climate Alert uses your location to check the weather where you are.</string>
    <key>NSLocationAlwaysUsageDescription</key>
    <string>Climate Alert uses your location to check the weather where you are.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>Climate Alert uses your location to check the weather where you are.</string>
</dict>
</plist>
"#
    );
    fs::write(contents.join("Info.plist"), plist)
        .context("Could not write the helper Info.plist")?;

    let codesign = Command::new("/usr/bin/codesign")
        .args(["--force", "--sign", "-", "--identifier", HELPER_BUNDLE_ID])
        .arg(&work_app)
        .output()
        .context("Could not start codesign")?;
    if !codesign.status.success() {
        let _ = fs::remove_dir_all(&work_app);
        bail!(
            "Could not sign the Mac location helper: {}",
            String::from_utf8_lossy(&codesign.stderr).trim()
        );
    }

    let _ = fs::remove_dir_all(app);
    fs::rename(&work_app, app).context("Could not install the Mac location helper")?;

    let _ = Command::new("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        .arg("-f")
        .arg(app)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();

    fs::write(version_file, HELPER_VERSION).context("Could not save the helper version")?;
    Ok(())
}

fn run_helper(app: &Path) -> Result<(f64, f64)> {
    let out_path = env::temp_dir().join(format!("climate-location-{}.txt", std::process::id()));
    let _ = fs::remove_file(&out_path);

    let mut child = Command::new("/usr/bin/open")
        .arg("-W")
        .arg("-n")
        .arg(app)
        .arg("--args")
        .arg(&out_path)
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .context("Could not open the Mac location helper")?;

    let started = Instant::now();
    let mut result: Option<String> = None;
    loop {
        if let Ok(text) = fs::read_to_string(&out_path) {
            let text = text.trim().to_string();
            if !text.is_empty() {
                result = Some(text);
                break;
            }
        }
        if let Ok(Some(_)) = child.try_wait() {
            // The helper may have written the file just before exiting.
            if let Ok(text) = fs::read_to_string(&out_path) {
                let text = text.trim().to_string();
                if !text.is_empty() {
                    result = Some(text);
                }
            }
            break;
        }
        if started.elapsed() > HELPER_TIMEOUT {
            let _ = child.kill();
            let _ = child.wait();
            let _ = fs::remove_file(&out_path);
            bail!("Mac location timed out. Check the location permission prompt.");
        }
        thread::sleep(Duration::from_millis(100));
    }

    let _ = child.wait();
    let _ = fs::remove_file(&out_path);

    let text = result.context("Mac location helper did not return a location")?;
    if let Some(reason) = text.strip_prefix("ERR ") {
        bail!("Mac location failed: {}", reason.trim());
    }

    let fields: Vec<&str> = text.split_whitespace().collect();
    if fields.len() < 3 || fields[0] != "OK" {
        bail!("Mac location helper returned an unexpected result");
    }
    let latitude: f64 = fields[1]
        .parse()
        .context("Mac location latitude is invalid")?;
    let longitude: f64 = fields[2]
        .parse()
        .context("Mac location longitude is invalid")?;
    if !latitude.is_finite()
        || !longitude.is_finite()
        || !(-90.0..=90.0).contains(&latitude)
        || !(-180.0..=180.0).contains(&longitude)
    {
        bail!("Mac location helper returned an invalid coordinate");
    }

    Ok((latitude, longitude))
}

#[derive(Deserialize)]
struct NominatimResponse {
    address: Option<NominatimAddress>,
}

#[derive(Deserialize)]
struct NominatimAddress {
    village: Option<String>,
    town: Option<String>,
    city: Option<String>,
    municipality: Option<String>,
    suburb: Option<String>,
    hamlet: Option<String>,
    state: Option<String>,
    county: Option<String>,
    country: Option<String>,
}

fn reverse_geocode(
    client: &Client,
    latitude: f64,
    longitude: f64,
) -> Result<(Option<String>, Option<String>, Option<String>)> {
    let lat = latitude.to_string();
    let lon = longitude.to_string();
    let response = client
        .get(GEOCODE_URL)
        .query(&[
            ("format", "jsonv2"),
            ("lat", lat.as_str()),
            ("lon", lon.as_str()),
            ("zoom", "14"),
            ("addressdetails", "1"),
        ])
        .send()
        .context("Could not reach the place-name service (Nominatim)")?;

    if !response.status().is_success() {
        bail!("Place-name service returned HTTP {}", response.status());
    }

    let payload: NominatimResponse = response
        .json()
        .context("Place-name service returned an unexpected response")?;
    let Some(address) = payload.address else {
        return Ok((None, None, None));
    };

    let city = clean_name(address.village)
        .or_else(|| clean_name(address.town))
        .or_else(|| clean_name(address.city))
        .or_else(|| clean_name(address.municipality))
        .or_else(|| clean_name(address.suburb))
        .or_else(|| clean_name(address.hamlet));
    let region = clean_name(address.state).or_else(|| clean_name(address.county));
    let country = clean_name(address.country);

    Ok((city, region, country))
}

