use anyhow::{Context, Result, bail};
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

const HELPER_SOURCE: &str = include_str!("../helper/NotifyHelper.swift");
const ICON_BYTES: &[u8] = include_bytes!("../assets/AppIcon.icns");
const HELPER_VERSION: &str = concat!(env!("CARGO_PKG_VERSION"), "-3");
const HELPER_BUNDLE_ID: &str = "local.climate.notify-helper";
const HELPER_EXECUTABLE: &str = "ClimateNotify";
const HELPER_TIMEOUT: Duration = Duration::from_secs(90);

/// Sends one Mac notification from a small helper app.
/// The helper app carries the Climate Alert icon, so the banner shows it.
/// The first run asks for notification permission.
/// `sound` is the alert sound setting: "default", "none", "system:<Name>",
/// or a path to an audio file (mp3, m4a, aiff, wav).
pub fn send(title: &str, body: &str, sound: Option<&str>) -> Result<()> {
    let app = ensure_helper()?;
    match resolve_sound(sound) {
        ResolvedSound::Default => run_helper(&app, title, body, "default"),
        ResolvedSound::None => run_helper(&app, title, body, "none"),
        ResolvedSound::File(path) => {
            run_helper(&app, title, body, "none")?;
            play_sound(&path);
            Ok(())
        }
    }
}

enum ResolvedSound {
    Default,
    None,
    File(PathBuf),
}

fn resolve_sound(spec: Option<&str>) -> ResolvedSound {
    let Some(spec) = spec.map(str::trim).filter(|value| !value.is_empty()) else {
        return ResolvedSound::Default;
    };
    if spec.eq_ignore_ascii_case("none") {
        return ResolvedSound::None;
    }
    if spec.eq_ignore_ascii_case("default") {
        return ResolvedSound::Default;
    }
    if let Some(name) = spec.strip_prefix("system:") {
        if !name.is_empty()
            && !name.contains('/')
            && !name.contains("..")
        {
            let path = PathBuf::from("/System/Library/Sounds")
                .join(format!("{name}.aiff"));
            if path.is_file() {
                return ResolvedSound::File(path);
            }
        }
        return ResolvedSound::Default;
    }
    let path = PathBuf::from(spec);
    if path.is_file() {
        ResolvedSound::File(path)
    } else {
        ResolvedSound::Default
    }
}

/// Plays an audio file in the background. afplay supports mp3, m4a, aiff and wav.
fn play_sound(path: &Path) {
    match Command::new("/usr/bin/afplay")
        .arg(path)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(_) => println!("Alert sound: {}", path.display()),
        Err(error) => eprintln!("Could not play the alert sound: {error}"),
    }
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
    let app = dir.join("ClimateNotify.app");
    let version_file = dir.join("notify-helper.version");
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
        bail!("swiftc is not installed. Install the Xcode Command Line Tools to use Mac alerts.");
    }

    let work_app = dir.join(format!("ClimateNotify.build-{}", std::process::id()));
    let _ = fs::remove_dir_all(&work_app);
    let contents = work_app.join("Contents");
    let macos = contents.join("MacOS");
    let resources = contents.join("Resources");
    fs::create_dir_all(&macos).context("Could not create the helper app folder")?;
    fs::create_dir_all(&resources).context("Could not create the helper app folder")?;

    let source = dir.join("NotifyHelper.swift");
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
            "Could not build the Mac notification helper: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }

    fs::write(resources.join("AppIcon.icns"), ICON_BYTES)
        .context("Could not write the helper icon")?;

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
    <string>Climate Alert</string>
    <key>CFBundleDisplayName</key>
    <string>Climate Alert</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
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
            "Could not sign the Mac notification helper: {}",
            String::from_utf8_lossy(&codesign.stderr).trim()
        );
    }

    let _ = fs::remove_dir_all(app);
    fs::rename(&work_app, app).context("Could not install the Mac notification helper")?;

    let _ = Command::new("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        .arg("-f")
        .arg(app)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();

    fs::write(version_file, HELPER_VERSION).context("Could not save the helper version")?;
    Ok(())
}

fn run_helper(app: &Path, title: &str, body: &str, sound_mode: &str) -> Result<()> {
    let out_path = env::temp_dir().join(format!("climate-notify-{}.txt", std::process::id()));
    let _ = fs::remove_file(&out_path);

    let mut child = Command::new("/usr/bin/open")
        .arg("-W")
        .arg("-n")
        .arg(app)
        .arg("--args")
        .arg(&out_path)
        .arg(title)
        .arg(body)
        .arg(sound_mode)
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .context("Could not open the Mac notification helper")?;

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
            bail!("Mac notification timed out. Check the notification permission prompt.");
        }
        thread::sleep(Duration::from_millis(100));
    }

    let _ = child.wait();
    let _ = fs::remove_file(&out_path);

    let text = result.context("Mac notification helper did not return a result")?;
    if text == "OK" {
        Ok(())
    } else if let Some(reason) = text.strip_prefix("ERR ") {
        bail!("Mac notification failed: {}", reason.trim())
    } else {
        bail!("Mac notification helper returned an unexpected result")
    }
}
