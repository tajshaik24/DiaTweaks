use clap::Parser;

use super::*;

#[derive(Parser)]
struct Wrapper {
    #[command(flatten)]
    args: BrowserArgs,
}

fn parse(args: &[&str]) -> Result<BrowserArgs, clap::Error> {
    Wrapper::try_parse_from(std::iter::once("browser").chain(args.iter().copied())).map(|w| w.args)
}

#[test]
fn parses_every_command() {
    assert!(matches!(
        parse(&["tabs"]).unwrap().command,
        BrowserCommand::Tabs
    ));
    match parse(&["open", "https://a.test", "--window", "w1"])
        .unwrap()
        .command
    {
        BrowserCommand::Open { url, window } => assert_eq!(
            (url.as_str(), window.as_deref()),
            ("https://a.test", Some("w1"))
        ),
        _ => panic!("open"),
    }
    match parse(&["goto", "https://a.test"]).unwrap().command {
        BrowserCommand::Goto { tab, .. } => assert_eq!(tab, None),
        _ => panic!("goto"),
    }
    match parse(&["goto", "https://a.test", "--tab", "7"])
        .unwrap()
        .command
    {
        BrowserCommand::Goto { tab, .. } => assert_eq!(tab.as_deref(), Some("7")),
        _ => panic!("goto"),
    }
    assert!(matches!(
        parse(&["focus", "3"]).unwrap().command,
        BrowserCommand::Focus { .. }
    ));
    assert!(matches!(
        parse(&["close", "3"]).unwrap().command,
        BrowserCommand::Close { .. }
    ));
    match parse(&["read"]).unwrap().command {
        BrowserCommand::Read { tab, max } => assert_eq!((tab, max), (None, 20000)),
        _ => panic!("read"),
    }
    match parse(&["read", "--tab", "2", "--max", "50"])
        .unwrap()
        .command
    {
        BrowserCommand::Read { tab, max } => assert_eq!((tab.as_deref(), max), (Some("2"), 50)),
        _ => panic!("read"),
    }
    match parse(&["eval", "1 + 1", "--tab", "2"]).unwrap().command {
        BrowserCommand::Eval { js, tab } => {
            assert_eq!((js.as_str(), tab.as_deref()), ("1 + 1", Some("2")))
        }
        _ => panic!("eval"),
    }
    match parse(&["wait", "--timeout", "2.5"]).unwrap().command {
        BrowserCommand::Wait { timeout, .. } => assert_eq!(timeout, 2.5),
        _ => panic!("wait"),
    }
    assert!(
        matches!(parse(&["wait"]).unwrap().command, BrowserCommand::Wait { timeout, .. } if timeout == 30.0)
    );
}

#[test]
fn global_flags_go_before_or_after_the_command() {
    let before = parse(&["--json", "--app-id", "x.y", "tabs"]).unwrap();
    let after = parse(&["tabs", "--json", "--app-id", "x.y"]).unwrap();
    for args in [before, after] {
        assert!(args.json);
        assert_eq!(args.app_id.as_deref(), Some("x.y"));
    }
    assert!(!parse(&["tabs"]).unwrap().json);
}

#[test]
fn rejects_missing_and_unknown_arguments() {
    assert!(parse(&[]).is_err());
    assert!(parse(&["open"]).is_err());
    assert!(parse(&["close"]).is_err());
    assert!(parse(&["read", "--max", "lots"]).is_err());
    assert!(parse(&["bogus"]).is_err());
}

#[test]
fn a_leading_dash_in_javascript_needs_the_separator() {
    match parse(&["eval", "--", "-1"]).unwrap().command {
        BrowserCommand::Eval { js, .. } => assert_eq!(js, "-1"),
        _ => panic!("eval"),
    }
}

#[test]
fn app_id_comes_from_the_flag_then_the_environment_then_dia() {
    assert_eq!(resolve_app_id(None, None).unwrap(), DEFAULT_APP_ID);
    assert_eq!(
        resolve_app_id(None, Some(String::new())).unwrap(),
        DEFAULT_APP_ID
    );
    assert_eq!(resolve_app_id(None, Some("a.b".into())).unwrap(), "a.b");
    assert_eq!(
        resolve_app_id(Some("c.d".into()), Some("a.b".into())).unwrap(),
        "c.d"
    );
}

#[test]
fn app_ids_can_not_carry_script_source() {
    for bad in [
        "",
        "a\"b",
        "a b",
        "a\nb",
        "a\\b",
        "a\" & (do shell script \"x\") & \"",
        "é.é",
        "a;b",
    ] {
        assert_eq!(valid_app_id(bad).unwrap_err().code, "usage", "{bad:?}");
        assert!(resolve_app_id(Some(bad.into()), None).is_err(), "{bad:?}");
    }
    assert!(valid_app_id("company.thebrowser.dia.diatweaks-test").is_ok());
    assert!(valid_app_id("/Users/me/My Apps/Dia Test.app").is_ok());
}

#[test]
fn the_script_has_the_app_id_and_nothing_else_from_the_caller() {
    let source = script_source("company.thebrowser.dia.diatweaks-test");
    assert!(!source.contains("APP_ID") && !source.contains("APP_REF"));
    assert!(source.contains("application id \"company.thebrowser.dia.diatweaks-test\""));
    let by_path = script_source("/tmp/My Apps/Dia Test.app");
    assert!(
        by_path.contains("application \"/tmp/My Apps/Dia Test.app\"")
            && !by_path.contains("application id \"/tmp")
    );
    // Values reach the script as `argv`, never as text in it.
    assert!(
        source.contains("item 2 of argv")
            && source.contains("item 3 of argv")
            && source.contains("item 4 of argv")
    );
}

/// Runs `body` as the whole script with `argv` set the way Dia's commands are, so the test covers the real
/// osascript path (stdin script, arguments after `-`) without needing Dia.
fn echo(args: &[&str]) -> String {
    let source = "on run argv\nset out to \"\"\nrepeat with a in argv\nset out to out & (a as text) & \"|\"\nend repeat\nreturn out\nend run";
    run_osascript(source, args, DEFAULT_APP_ID).unwrap()
}

#[test]
fn arguments_survive_osascript_unchanged() {
    for tricky in [
        "https://a.test/?q=\"x\"&r='y'",
        r#"back\slash \\ \n \" end\"#,
        "line one\nline two\ttabbed",
        "unicode: é 日本語 \u{1F600} \u{2028}",
        "\" & (do shell script \"touch /tmp/should-not-exist\") & \"",
        "tell application \"Finder\" to quit",
        "-e display dialog",
        "(*comment*) -- dash",
    ] {
        assert_eq!(
            echo(&["x", tricky, "y"]),
            format!("x|{tricky}|y|"),
            "{tricky:?}"
        );
    }
}

#[test]
fn script_errors_map_to_codes() {
    let err = run_osascript(
        "on run argv\nerror \"No tab with id 9.\" number 9002\nend run",
        &[],
        DEFAULT_APP_ID,
    )
    .unwrap_err();
    assert_eq!(
        (err.code, err.message.as_str(), err.exit),
        ("no_such_tab", "No tab with id 9.", 1)
    );
    let err = run_osascript(
        "on run argv\nerror \"x\" number 9001\nend run",
        &[],
        DEFAULT_APP_ID,
    )
    .unwrap_err();
    assert_eq!(err.code, "not_running");
}

#[test]
fn classifies_apple_event_errors() {
    let sandboxed = classify(
        "execution error: Dia got an error: Not authorized to send Apple events to Dia. (-10004)",
        DEFAULT_APP_ID,
    );
    assert_eq!((sandboxed.code, sandboxed.exit), ("sandboxed", 5));
    assert!(sandboxed.message.contains("sandbox"));
    let denied = classify(
        "execution error: Not authorized to send Apple events to Dia. (-1743)",
        DEFAULT_APP_ID,
    );
    assert_eq!((denied.code, denied.exit), ("automation_denied", 5));
    assert!(denied.message.contains("Automation"));
    assert_eq!(classify("execution error: JavaScript execution via AppleScript requires the --enable-applescript-javascript flag. (-1)", DEFAULT_APP_ID).code, "javascript_disabled");
    let other = classify(
        "execution error: Can't get window 3. (-1728)",
        DEFAULT_APP_ID,
    );
    assert_eq!(
        (other.code, other.message.as_str()),
        ("failed", "Can't get window 3.")
    );
}

#[test]
fn the_toggle_gates_every_command() {
    let off = check_enabled(false).unwrap_err();
    assert_eq!((off.code, off.exit), ("disabled", 4));
    assert!(off.message.contains("Let Command-Line Tools Control Dia"));
    assert!(check_enabled(true).is_ok());
    assert_eq!(TOGGLE_KEY, "commandLineControl");
}

fn sample() -> String {
    [
        "w1",
        "t1",
        "A title",
        "https://a.test/",
        "false",
        "true",
        "true",
        "Personal",
    ]
    .join(&FIELD.to_string())
}

#[test]
fn parses_tab_records() {
    let tab = parse_tab(&sample()).unwrap();
    assert_eq!(
        tab,
        Tab {
            window: "w1".into(),
            id: "t1".into(),
            title: "A title".into(),
            url: "https://a.test/".into(),
            loading: false,
            pinned: true,
            focused: true,
            profile: Some("Personal".into()),
        }
    );
    assert!(parse_tab("only\u{1f}three\u{1f}fields").is_none());
    let blank = parse_tab(&sample().replace("Personal", "")).unwrap();
    assert_eq!(blank.profile, None);
    let many = format!(
        "{}{RECORD}{}{RECORD}",
        sample(),
        sample().replace("t1", "t2")
    );
    let tabs = parse_tabs(&many);
    assert_eq!(
        tabs.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(),
        ["t1", "t2"]
    );
    assert!(parse_tabs("").is_empty());
}

#[test]
fn tab_json_has_a_fixed_shape() {
    let value = parse_tab(&sample()).unwrap().to_json();
    let mut keys: Vec<_> = value.as_object().unwrap().keys().cloned().collect();
    keys.sort();
    assert_eq!(
        keys,
        ["focused", "id", "loading", "pinned", "profile", "title", "url", "window"]
    );
    assert_eq!(value["loading"], json!(false));
    assert_eq!(value["pinned"], json!(true));
    let none = parse_tab(&sample().replace("Personal", ""))
        .unwrap()
        .to_json();
    assert_eq!(none["profile"], Value::Null);
}

#[test]
fn failure_json_has_a_fixed_shape() {
    let value = Failure::new("timeout", "slow").to_json();
    assert_eq!(
        value,
        json!({ "error": { "code": "timeout", "message": "slow" } })
    );
    assert_eq!(Failure::new("timeout", "").exit, 3);
    assert_eq!(Failure::new("no_such_tab", "").exit, 1);
}

#[test]
fn plain_tab_lines_are_short() {
    let tab = parse_tab(&sample()).unwrap();
    assert_eq!(tab.line(), "w1\tt1\t*p\tA title\thttps://a.test/");
    let mut untitled = tab;
    untitled.title.clear();
    assert!(untitled.line().contains("(untitled)"));
}

#[test]
fn truncation_counts_characters_not_bytes() {
    assert_eq!(truncate_chars("héllo", 0), ("héllo".into(), false));
    assert_eq!(truncate_chars("héllo", 5), ("héllo".into(), false));
    assert_eq!(truncate_chars("héllo", 2), ("hé".into(), true));
    assert_eq!(truncate_chars("日本語です", 3), ("日本語".into(), true));
}

#[test]
fn javascript_urls_are_refused_up_front() {
    assert_eq!(check_url("javascript:alert(1)").unwrap_err().code, "usage");
    assert_eq!(
        check_url("  JavaScript:alert(1)").unwrap_err().code,
        "usage"
    );
    assert_eq!(check_url("").unwrap_err().code, "usage");
    assert!(check_url("https://a.test/?q=javascript:x").is_ok());
}

#[test]
fn skill_install_is_idempotent_and_removable() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path();
    let file = home.join(".claude/skills/dia-browser/SKILL.md");
    let dirs = skill_dirs(home, None, false);
    assert_eq!(dirs, [home.join(".claude/skills/dia-browser")]);

    assert_eq!(write_skill(&dirs[0], &file).unwrap(), "Installed:");
    assert_eq!(std::fs::read_to_string(&file).unwrap(), SKILL_TEXT);
    assert_eq!(write_skill(&dirs[0], &file).unwrap(), "Already installed:");
    std::fs::write(&file, "old").unwrap();
    assert_eq!(write_skill(&dirs[0], &file).unwrap(), "Installed:");
    assert_eq!(std::fs::read_to_string(&file).unwrap(), SKILL_TEXT);

    assert_eq!(remove_skill(&dirs[0], &file).unwrap(), "Removed:");
    assert!(!file.exists() && !dirs[0].exists());
    assert_eq!(remove_skill(&dirs[0], &file).unwrap(), "Not installed:");
}

#[test]
fn skill_targets_honour_the_override_and_codex() {
    let home = Path::new("/h");
    assert_eq!(
        skill_dirs(home, Some("/o".into()), false),
        [PathBuf::from("/o/dia-browser")]
    );
    assert_eq!(
        skill_dirs(home, None, true),
        [
            PathBuf::from("/h/.claude/skills/dia-browser"),
            PathBuf::from("/h/.codex/skills/dia-browser")
        ]
    );
}

#[test]
fn the_skill_names_every_command_and_the_setting() {
    let text = SKILL_TEXT;
    assert!(text.starts_with("---\nname: dia-browser\n"));
    for word in [
        "tabs",
        "open",
        "goto",
        "focus",
        "close",
        "read",
        "eval",
        "wait",
        "--json",
        "Let Command-Line Tools Control Dia",
    ] {
        assert!(text.contains(word), "{word}");
    }
}

#[test]
fn javascript_results_are_decoded_from_json() {
    assert_eq!(
        decode_js_result("\"Example Domain\""),
        json!("Example Domain")
    );
    assert_eq!(decode_js_result("3"), json!(3));
    assert_eq!(decode_js_result("{\"a\":1}"), json!({ "a": 1 }));
    assert_eq!(decode_js_result("null"), Value::Null);
    assert_eq!(decode_js_result("not json"), json!("not json"));
    assert_eq!(show_js_result(&json!("two\nlines")), "two\nlines");
    assert_eq!(show_js_result(&json!([1, 2])), "[1,2]");
    assert_eq!(show_js_result(&Value::Null), "null");
}

#[test]
fn the_javascript_flag_error_says_to_restart_dia() {
    let failure = classify(
        "execution error: Dia got an error: JavaScript execution via AppleScript requires the --enable-applescript-javascript launch flag. (-10006)",
        DEFAULT_APP_ID,
    );
    assert_eq!(failure.code, "javascript_disabled");
    assert_eq!(
        failure.message,
        "Restart Dia to finish turning on Let Command-Line Tools Control Dia."
    );
}
