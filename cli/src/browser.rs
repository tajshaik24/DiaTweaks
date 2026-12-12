//! `diatweaks browser`: lets command-line tools and coding agents read and drive Dia's tabs.
//!
//! It talks to Dia through its AppleScript interface by running `osascript`. The script is fed on stdin and every
//! value the caller typed (URLs, JavaScript, tab ids) reaches it through `on run argv`, so none of it is ever
//! part of AppleScript source and no escaping can go wrong. The only thing put into the source is the target
//! app's bundle ID, which is checked against a strict character set first.
//!
//! Why `osascript` and not a native Apple-event call: Dia's dictionary is only reachable by sending real Apple
//! events with parameters and typed object specifiers, which means linking the AEDesc APIs and hand-building
//! specifiers for `window`/`tab` by id. `osascript` already does that, ships with macOS, and macOS attributes the
//! Automation permission to the terminal app that ran it, which is what the user expects to approve.

use std::{
    io::Write,
    path::{Path, PathBuf},
    process::{Command, ExitCode, Stdio},
    thread,
    time::{Duration, Instant},
};

use anyhow::{Context, Result};
use clap::{Args, Subcommand};
use serde_json::{json, Value};

use crate::{env::Env, prefs::Prefs};

pub const DEFAULT_APP_ID: &str = "company.thebrowser.dia";
/// The key of the Settings row "Let Command-Line Tools Control Dia".
pub const TOGGLE_KEY: &str = "commandLineControl";
const SKILL_NAME: &str = "dia-browser";
const SKILL_TEXT: &str = include_str!("browser_skill.md");

const FIELD: char = '\u{1f}';
const RECORD: char = '\u{1e}';

#[derive(Args)]
pub struct BrowserArgs {
    /// Print JSON instead of text
    #[arg(long, global = true)]
    json: bool,
    /// Bundle ID of the browser to control (default company.thebrowser.dia, or $DIATWEAKS_BROWSER_APP)
    #[arg(long, global = true, value_name = "BUNDLE_ID")]
    app_id: Option<String>,
    #[command(subcommand)]
    command: BrowserCommand,
}

#[derive(Subcommand)]
pub enum BrowserCommand {
    /// List every tab in every window
    Tabs,
    /// Open a URL in a new tab
    Open {
        #[arg(value_name = "URL")]
        url: String,
        /// Open it in this window (an id from `tabs`) instead of the front one
        #[arg(long, value_name = "ID")]
        window: Option<String>,
    },
    /// Load a URL in a tab (the active tab by default)
    Goto {
        #[arg(value_name = "URL")]
        url: String,
        #[arg(long, value_name = "ID")]
        tab: Option<String>,
    },
    /// Bring a tab to the front
    Focus {
        #[arg(value_name = "TAB")]
        tab: String,
    },
    /// Close a tab
    Close {
        #[arg(value_name = "TAB")]
        tab: String,
    },
    /// Print a tab's title, URL and text
    Read {
        #[arg(long, value_name = "ID")]
        tab: Option<String>,
        /// Keep at most this many characters of text (0 keeps all)
        #[arg(long, value_name = "CHARS", default_value_t = 20000)]
        max: usize,
    },
    /// Run JavaScript in a tab and print what it returns
    Eval {
        #[arg(value_name = "JAVASCRIPT")]
        js: String,
        #[arg(long, value_name = "ID")]
        tab: Option<String>,
    },
    /// Wait until a tab has finished loading
    Wait {
        #[arg(long, value_name = "ID")]
        tab: Option<String>,
        /// Give up after this many seconds
        #[arg(long, value_name = "SECONDS", default_value_t = 30.0)]
        timeout: f64,
    },
    /// Install or remove the instructions that teach a coding agent these commands
    Skills {
        #[command(subcommand)]
        command: SkillsCommand,
    },
}

#[derive(Subcommand)]
pub enum SkillsCommand {
    /// Write the dia-browser skill for Claude Code (and, with --codex, for Codex)
    Install {
        /// Delete the skill instead
        #[arg(long)]
        uninstall: bool,
        /// Also use Codex's skills folder
        #[arg(long)]
        codex: bool,
    },
}

/// A failure with a stable machine-readable code, a plain message and an exit status.
#[derive(Debug, PartialEq)]
pub struct Failure {
    pub code: &'static str,
    pub message: String,
    pub exit: u8,
}

impl Failure {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        let exit = match code {
            "timeout" => 3,
            "disabled" => 4,
            "automation_denied" | "sandboxed" => 5,
            _ => 1,
        };
        Self {
            code,
            message: message.into(),
            exit,
        }
    }

    pub fn to_json(&self) -> Value {
        json!({ "error": { "code": self.code, "message": self.message } })
    }
}

impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for Failure {}

fn fail<T>(code: &'static str, message: impl Into<String>) -> Result<T, Failure> {
    Err(Failure::new(code, message))
}

pub fn main(env: &Env, args: BrowserArgs) -> ExitCode {
    let json = args.json;
    let result = run(env, args);
    match result {
        Ok(output) => {
            println!(
                "{}",
                if json {
                    output.json.to_string()
                } else {
                    output.text
                }
            );
            ExitCode::SUCCESS
        }
        Err(failure) => {
            if json {
                println!("{}", failure.to_json());
            } else {
                eprintln!("{}", failure.message);
            }
            ExitCode::from(failure.exit)
        }
    }
}

pub struct Output {
    pub text: String,
    pub json: Value,
}

fn run(env: &Env, args: BrowserArgs) -> Result<Output, Failure> {
    if let BrowserCommand::Skills { command } = &args.command {
        let SkillsCommand::Install { uninstall, codex } = command;
        return skills(env, *uninstall, *codex)
            .map_err(|err| Failure::new("failed", format!("{err:#}")));
    }
    let app_id = resolve_app_id(args.app_id, std::env::var("DIATWEAKS_BROWSER_APP").ok())?;
    require_enabled(env)?;
    let dia = Dia { app_id };
    match args.command {
        BrowserCommand::Tabs => tabs(&dia),
        BrowserCommand::Open { url, window } => open(&dia, &url, window.as_deref()),
        BrowserCommand::Goto { url, tab } => goto(&dia, &url, tab.as_deref()),
        BrowserCommand::Focus { tab } => focus(&dia, &tab),
        BrowserCommand::Close { tab } => close(&dia, &tab),
        BrowserCommand::Read { tab, max } => read(&dia, tab.as_deref(), max),
        BrowserCommand::Eval { js, tab } => eval(&dia, &js, tab.as_deref()),
        BrowserCommand::Wait { tab, timeout } => wait(&dia, tab.as_deref(), timeout),
        BrowserCommand::Skills { .. } => unreachable!(),
    }
}

// ---- the toggle and the target app ----

pub fn resolve_app_id(flag: Option<String>, from_env: Option<String>) -> Result<String, Failure> {
    let id = flag
        .or(from_env.filter(|value| !value.is_empty()))
        .unwrap_or_else(|| DEFAULT_APP_ID.to_string());
    valid_app_id(&id)?;
    Ok(id)
}

/// The app is the one value that goes into the script's source, so only what a bundle ID or an .app path can
/// hold gets through, and never a quote, a backslash or a control character.
pub fn valid_app_id(id: &str) -> Result<(), Failure> {
    let bundle_id = !id.is_empty()
        && id.len() <= 255
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_');
    let app_path = id.starts_with('/')
        && id.ends_with(".app")
        && id.len() <= 1024
        && id.chars().all(|c| !c.is_control() && c != '"' && c != '\\');
    if bundle_id || app_path {
        Ok(())
    } else {
        fail(
            "usage",
            format!("{id:?} isn't a bundle ID or the path of an app. Use something like company.thebrowser.dia."),
        )
    }
}

fn require_enabled(env: &Env) -> Result<(), Failure> {
    let on = Prefs::new(&env.domain)
        .bools(&[TOGGLE_KEY])
        .first()
        .copied()
        .flatten()
        .unwrap_or(false);
    check_enabled(on)
}

pub fn check_enabled(on: bool) -> Result<(), Failure> {
    if on {
        Ok(())
    } else {
        fail(
            "disabled",
            "Command-line control of Dia is off. Turn on \"Let Command-Line Tools Control Dia\" in Dia → Settings → Patches (under App), or run `diatweaks enable commandLineControl`, then try again.",
        )
    }
}

// ---- running AppleScript ----

struct Dia {
    app_id: String,
}

/// Errors the script raises itself, so the CLI can tell them from Apple's.
const NOT_RUNNING: i32 = 9001;
const NO_TAB: i32 = 9002;
const NO_WINDOW: i32 = 9003;

/// The AppleScript for every command. `argv` is `{command, a, b}`; nothing typed by the caller is in this text.
/// `APP_ID` is replaced by a validated bundle ID so the compiler can resolve Dia's own terms (`tabs`, `URL`...).
const SCRIPT: &str = r#"
on run argv
	set cmd to item 1 of argv
	set a to item 2 of argv
	set b to item 3 of argv
	set fs to character id 31
	set rs to character id 30
	if item 4 of argv is "check" then
		if not (APP_REF is running) then error "Dia isn't running." number 9001
	end if
	tell APP_REF
		if cmd is "tabs" then
			set out to ""
			repeat with w in windows
				set wid to id of w
				set owner to {}
				repeat with p in profiles of w
					set pname to name of p
					repeat with pt in tabs of p
						set end of owner to {id of pt, pname}
					end repeat
				end repeat
				repeat with t in tabs of w
					set out to out & my describe(t, wid, owner) & rs
				end repeat
			end repeat
			return out
		else if cmd is "open" then
			if (count of windows) is 0 then error "Dia has no open window." number 9003
			set w to my pickWindow(a)
			set t to make new tab at end of tabs of w with properties {URL:b}
			return my describe(t, id of w, {})
		else if cmd is "goto" then
			set t to my pickTab(a)
			set URL of t to b
			return my describe(t, my windowOf(t), {})
		else if cmd is "focus" then
			set t to my pickTab(a)
			focus t
			return my describe(t, my windowOf(t), {})
		else if cmd is "close" then
			set t to my pickTab(a)
			close t
			return a
		else if cmd is "info" then
			set t to my pickTab(a)
			return my describe(t, my windowOf(t), {})
		else if cmd is "eval" then
			set t to my pickTab(a)
			return (execute t javascript b) as text
		end if
	end tell
end run

on pickWindow(wid)
	tell APP_REF
		if wid is "" then return window 1
		repeat with w in windows
			if (id of w) is wid then return w
		end repeat
	end tell
	error "No window with id " & wid & "." number 9003
end pickWindow

on pickTab(tid)
	tell APP_REF
		if (count of windows) is 0 then error "Dia has no open window." number 9003
		if tid is "" then return active tab of window 1
		repeat with w in windows
			repeat with t in tabs of w
				if (id of t) is tid then return t
			end repeat
		end repeat
	end tell
	error "No tab with id " & tid & "." number 9002
end pickTab

on windowOf(t)
	tell APP_REF
		repeat with w in windows
			repeat with x in tabs of w
				if (id of x) is (id of t) then return id of w
			end repeat
		end repeat
	end tell
	return ""
end windowOf

on describe(t, wid, owner)
	set fs to character id 31
	tell APP_REF
		set tid to id of t
		set pname to ""
		repeat with o in owner
			if item 1 of o is tid then set pname to item 2 of o
		end repeat
		set u to URL of t
		if u is missing value then set u to ""
		set ttl to title of t
		if ttl is missing value then set ttl to ""
		return wid & fs & tid & fs & ttl & fs & u & fs & (loading of t) & fs & (isPinned of t) & fs & (isFocused of t) & fs & pname
	end tell
end describe
"#;

/// How the script names the app: by bundle ID, or by the path of an .app when that is what was given.
fn app_reference(app: &str) -> String {
    if app.starts_with('/') {
        format!("application \"{app}\"")
    } else {
        format!("application id \"{app}\"")
    }
}

fn script_source(app: &str) -> String {
    SCRIPT.replace("APP_REF", &app_reference(app))
}

impl Dia {
    fn run(&self, cmd: &str, a: &str, b: &str) -> Result<String, Failure> {
        // Asking about an app that isn't running would start it, which for the user's own Dia is never wanted.
        // Another app ID was named on purpose, and one started by hand isn't always known to macOS as running.
        let check = if self.app_id == DEFAULT_APP_ID {
            "check"
        } else {
            "skip"
        };
        run_osascript(
            &script_source(&self.app_id),
            &[cmd, a, b, check],
            &self.app_id,
        )
    }

    /// Runs JavaScript and returns what Dia sent back. Dia answers with JSON text (strings in quotes, `null`
    /// for `undefined` or a thrown error), so an empty answer is never a real result: it means Dia was still
    /// busy with the call before, and the call is made again.
    fn eval(&self, tab: &str, js: &str) -> Result<Value, Failure> {
        for attempt in 0..8 {
            let answer = self.run("eval", tab, js)?;
            if !answer.trim().is_empty() {
                return Ok(decode_js_result(&answer));
            }
            thread::sleep(Duration::from_millis(250 * (attempt + 1)));
        }
        fail("failed", "Dia didn't answer the JavaScript. Try again.")
    }
}

/// Dia returns JavaScript results as JSON; anything that isn't valid JSON is kept as text.
pub fn decode_js_result(answer: &str) -> Value {
    serde_json::from_str(answer.trim()).unwrap_or_else(|_| Value::String(answer.to_string()))
}

/// How a result reads on a terminal: text as itself, everything else as JSON.
pub fn show_js_result(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        other => other.to_string(),
    }
}

fn run_osascript(source: &str, args: &[&str], app_id: &str) -> Result<String, Failure> {
    let mut child = Command::new("/usr/bin/osascript")
        .arg("-")
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|err| Failure::new("failed", format!("Couldn't run osascript: {err}")))?;
    let mut stdin = child.stdin.take().expect("piped stdin");
    let source = source.to_string();
    // Written from a thread so a script bigger than the pipe can't deadlock against output we aren't reading yet.
    let writer = thread::spawn(move || {
        let _ = stdin.write_all(source.as_bytes());
    });
    let output = child
        .wait_with_output()
        .map_err(|err| Failure::new("failed", format!("Couldn't run osascript: {err}")))?;
    let _ = writer.join();
    if output.status.success() {
        let text = String::from_utf8_lossy(&output.stdout);
        return Ok(text.strip_suffix('\n').unwrap_or(&text).to_string());
    }
    Err(classify(&String::from_utf8_lossy(&output.stderr), app_id))
}

/// Turns osascript's stderr into a failure with a code and a plain message.
pub fn classify(stderr: &str, app_id: &str) -> Failure {
    let text = stderr.trim();
    let number = text
        .rsplit_once('(')
        .and_then(|(_, tail)| tail.trim_end_matches(')').trim().parse::<i32>().ok());
    // "18:37: execution error: No tab with id 9. (9002)": keep the message, drop the position and the number.
    let message = text
        .split_once("execution error: ")
        .map_or(text, |(_, rest)| rest);
    let detail = match message.rsplit_once(" (") {
        Some((head, tail)) if tail.trim_end_matches(')').trim().parse::<i32>().is_ok() => head,
        _ => message,
    }
    .trim();
    let detail = if detail.is_empty() {
        "osascript failed"
    } else {
        detail
    };
    match number {
        Some(NOT_RUNNING) => Failure::new("not_running", "Dia isn't running. Open it and try again."),
        Some(NO_TAB) => Failure::new("no_such_tab", detail),
        Some(NO_WINDOW) => Failure::new("no_window", detail),
        Some(-10004) => Failure::new(
            "sandboxed",
            "macOS won't let this program send commands to Dia. Programs running in a sandbox can't, \
             so run diatweaks from a normal terminal.",
        ),
        Some(-1743) => Failure::new(
            "automation_denied",
            "macOS has blocked this app from controlling Dia. Allow it under System Settings > Privacy & Security > Automation (switch on Dia under your terminal app), then try again.".to_string(),
        ),
        Some(-600 | -609) => Failure::new("not_running", format!("Dia ({app_id}) isn't running. Open it and try again.")),
        _ if text.contains("--enable-applescript-javascript") || text.contains("JavaScript execution via AppleScript") => Failure::new(
            "javascript_disabled",
            "Restart Dia to finish turning on Let Command-Line Tools Control Dia.",
        ),
        _ => Failure::new("failed", detail),
    }
}

// ---- tab records ----

#[derive(Debug, PartialEq, Clone)]
pub struct Tab {
    pub window: String,
    pub id: String,
    pub title: String,
    pub url: String,
    pub loading: bool,
    pub pinned: bool,
    pub focused: bool,
    pub profile: Option<String>,
}

impl Tab {
    pub fn to_json(&self) -> Value {
        json!({
            "window": self.window,
            "id": self.id,
            "title": self.title,
            "url": self.url,
            "loading": self.loading,
            "pinned": self.pinned,
            "focused": self.focused,
            "profile": self.profile,
        })
    }

    fn line(&self) -> String {
        let mut flags = String::new();
        if self.focused {
            flags.push('*');
        }
        if self.pinned {
            flags.push('p');
        }
        if self.loading {
            flags.push('~');
        }
        let title = if self.title.is_empty() {
            "(untitled)"
        } else {
            &self.title
        };
        format!(
            "{}\t{}\t{}\t{}\t{}",
            self.window, self.id, flags, title, self.url
        )
    }
}

pub fn parse_tab(record: &str) -> Option<Tab> {
    let parts: Vec<&str> = record.split(FIELD).collect();
    let [window, id, title, url, loading, pinned, focused, profile] = parts[..] else {
        return None;
    };
    Some(Tab {
        window: window.into(),
        id: id.into(),
        title: title.into(),
        url: url.into(),
        loading: loading == "true",
        pinned: pinned == "true",
        focused: focused == "true",
        profile: (!profile.is_empty()).then(|| profile.to_string()),
    })
}

pub fn parse_tabs(output: &str) -> Vec<Tab> {
    output
        .split(RECORD)
        .map(|record| record.trim_matches('\n'))
        .filter(|record| !record.is_empty())
        .filter_map(parse_tab)
        .collect()
}

fn one_tab(output: &str) -> Result<Tab, Failure> {
    parse_tab(output.trim_matches('\n'))
        .ok_or_else(|| Failure::new("failed", "Dia gave an answer diatweaks couldn't read."))
}

fn tab_output(tab: Tab) -> Output {
    Output {
        text: tab.line(),
        json: json!({ "tab": tab.to_json() }),
    }
}

// ---- commands ----

fn tabs(dia: &Dia) -> Result<Output, Failure> {
    let tabs = parse_tabs(&dia.run("tabs", "", "")?);
    let text = if tabs.is_empty() {
        "No tabs.".to_string()
    } else {
        tabs.iter().map(Tab::line).collect::<Vec<_>>().join("\n")
    };
    Ok(Output {
        text,
        json: json!({ "tabs": tabs.iter().map(Tab::to_json).collect::<Vec<_>>() }),
    })
}

fn open(dia: &Dia, url: &str, window: Option<&str>) -> Result<Output, Failure> {
    check_url(url)?;
    Ok(tab_output(one_tab(&dia.run(
        "open",
        window.unwrap_or(""),
        url,
    )?)?))
}

fn goto(dia: &Dia, url: &str, tab: Option<&str>) -> Result<Output, Failure> {
    check_url(url)?;
    Ok(tab_output(one_tab(&dia.run(
        "goto",
        tab.unwrap_or(""),
        url,
    )?)?))
}

fn focus(dia: &Dia, tab: &str) -> Result<Output, Failure> {
    Ok(tab_output(one_tab(&dia.run("focus", tab, "")?)?))
}

fn close(dia: &Dia, tab: &str) -> Result<Output, Failure> {
    let closed = dia.run("close", tab, "")?;
    Ok(Output {
        text: format!("Closed tab {closed}."),
        json: json!({ "closed": closed }),
    })
}

/// Dia refuses `javascript:` URLs over AppleScript; say so before asking, and say what to use instead.
pub fn check_url(url: &str) -> Result<(), Failure> {
    if url.trim().is_empty() {
        return fail("usage", "Give a URL to open.");
    }
    if url
        .trim_start()
        .to_ascii_lowercase()
        .starts_with("javascript:")
    {
        return fail(
            "usage",
            "javascript: URLs aren't allowed. Use `diatweaks browser eval` to run JavaScript.",
        );
    }
    Ok(())
}

fn read(dia: &Dia, tab: Option<&str>, max: usize) -> Result<Output, Failure> {
    let tab_id = tab.unwrap_or("");
    let info = one_tab(&dia.run("info", tab_id, "")?)?;
    let raw = match dia.eval(&info.id, "document.body ? document.body.innerText : ''")? {
        Value::String(text) => text,
        other => show_js_result(&other),
    };
    let (text, truncated) = truncate_chars(&raw, max);
    let json = json!({
        "tab": info.to_json(),
        "text": text,
        "truncated": truncated,
    });
    let mut plain = format!("{}\n{}\n\n{}", info.title, info.url, text);
    if truncated {
        plain.push_str(&format!(
            "\n\n[Cut at {max} characters. Use --max to read more.]"
        ));
    }
    Ok(Output { text: plain, json })
}

pub fn truncate_chars(text: &str, max: usize) -> (String, bool) {
    if max == 0 || text.chars().count() <= max {
        return (text.to_string(), false);
    }
    (text.chars().take(max).collect(), true)
}

fn eval(dia: &Dia, js: &str, tab: Option<&str>) -> Result<Output, Failure> {
    let id = match tab {
        Some(id) => id.to_string(),
        None => one_tab(&dia.run("info", "", "")?)?.id,
    };
    let result = dia.eval(&id, js)?;
    Ok(Output {
        text: show_js_result(&result),
        json: json!({ "tab": id, "result": result }),
    })
}

fn wait(dia: &Dia, tab: Option<&str>, timeout: f64) -> Result<Output, Failure> {
    if !timeout.is_finite() || timeout < 0.0 {
        return fail(
            "usage",
            "--timeout must be a number of seconds, zero or more.",
        );
    }
    let started = Instant::now();
    let limit = Duration::from_secs_f64(timeout);
    // Pin the tab on the first read, so a tab that becomes active mid-wait doesn't change what we watch.
    let mut info = one_tab(&dia.run("info", tab.unwrap_or(""), "")?)?;
    let tab_id = info.id.clone();
    while info.loading {
        if started.elapsed() >= limit {
            return fail(
                "timeout",
                format!("Tab {tab_id} was still loading after {timeout} seconds."),
            );
        }
        thread::sleep(Duration::from_millis(250));
        info = one_tab(&dia.run("info", &tab_id, "")?)?;
    }
    let waited = (started.elapsed().as_secs_f64() * 100.0).round() / 100.0;
    Ok(Output {
        text: format!("Loaded: {}", info.url),
        json: json!({ "tab": info.to_json(), "waited": waited }),
    })
}

// ---- the agent skill ----

fn skill_dirs(home: &Path, override_dir: Option<PathBuf>, codex: bool) -> Vec<PathBuf> {
    let mut roots = vec![override_dir.unwrap_or_else(|| home.join(".claude/skills"))];
    if codex {
        roots.push(home.join(".codex/skills"));
    }
    roots
        .into_iter()
        .map(|root| root.join(SKILL_NAME))
        .collect()
}

fn skills(env: &Env, uninstall: bool, codex: bool) -> Result<Output> {
    let override_dir = std::env::var_os("DIATWEAKS_SKILLS_DIR")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from);
    let mut lines = Vec::new();
    let mut paths = Vec::new();
    for dir in skill_dirs(&env.home, override_dir, codex) {
        let file = dir.join("SKILL.md");
        let message = if uninstall {
            remove_skill(&dir, &file)?
        } else {
            write_skill(&dir, &file)?
        };
        lines.push(format!("{message} {}", file.display()));
        paths.push(file.display().to_string());
    }
    Ok(Output {
        text: lines.join("\n"),
        json: json!({ "action": if uninstall { "uninstall" } else { "install" }, "paths": paths }),
    })
}

fn write_skill(dir: &Path, file: &Path) -> Result<&'static str> {
    if std::fs::read_to_string(file).is_ok_and(|current| current == SKILL_TEXT) {
        return Ok("Already installed:");
    }
    std::fs::create_dir_all(dir).with_context(|| format!("Couldn't create {}", dir.display()))?;
    std::fs::write(file, SKILL_TEXT)
        .with_context(|| format!("Couldn't write {}", file.display()))?;
    Ok("Installed:")
}

fn remove_skill(dir: &Path, file: &Path) -> Result<&'static str> {
    if !file.exists() {
        return Ok("Not installed:");
    }
    std::fs::remove_file(file).with_context(|| format!("Couldn't delete {}", file.display()))?;
    let _ = std::fs::remove_dir(dir); // only if nothing else is in it
    Ok("Removed:")
}

#[cfg(test)]
mod tests;
