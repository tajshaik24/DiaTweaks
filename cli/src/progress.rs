//! Follows `DiaPatches/progress.json`, the steps diapatch reports for each run (see src/diapatch/Progress.h).

use std::{
    fs,
    path::{Path, PathBuf},
};

use serde::Deserialize;

#[derive(Debug, Deserialize, Clone, PartialEq)]
pub struct Step {
    pub id: String,
    pub doing: String,
}

#[derive(Debug, Deserialize, Clone)]
pub struct Progress {
    pub version: u32,
    pub run: String,
    pub steps: Vec<Step>,
    pub step: Option<String>,
    #[serde(default = "unknown")]
    pub fraction: f64,
    #[serde(default, rename = "bytesDone")]
    pub bytes_done: u64,
    #[serde(default, rename = "bytesTotal")]
    pub bytes_total: u64,
}

fn unknown() -> f64 {
    -1.0
}

impl Progress {
    pub fn parse(text: &str) -> Option<Self> {
        let progress: Self = serde_json::from_str(text).ok()?;
        (progress.version == 1).then_some(progress)
    }

    fn position(&self) -> Option<(usize, &Step)> {
        let id = self.step.as_deref()?;
        self.steps.iter().position(|step| step.id == id).map(|i| (i, &self.steps[i]))
    }

    /// "[2/5] Downloading… 42%  12.3 MB of 48.0 MB"
    pub fn status(&self) -> Option<String> {
        let (index, step) = self.position()?;
        let mut line = format!("[{}/{}] {}…", index + 1, self.steps.len(), step.doing);
        if self.bytes_total > 0 {
            line.push_str(&format!(
                " {:.0}%  {} of {}",
                self.fraction.clamp(0.0, 1.0) * 100.0,
                bytes(self.bytes_done),
                bytes(self.bytes_total)
            ));
        }
        Some(line)
    }
}

/// Matches the progress window and Settings: one decimal from megabytes up.
pub fn bytes(count: u64) -> String {
    let value = count as f64;
    match count {
        0..=999 => format!("{count} bytes"),
        1_000..=999_999 => format!("{:.0} KB", value / 1e3),
        1_000_000..=999_999_999 => format!("{:.1} MB", value / 1e6),
        _ => format!("{:.2} GB", value / 1e9),
    }
}

/// Turns the file's changes into lines: one when a step starts and one for each tenth of a download.
pub struct Follow {
    path: PathBuf,
    ignore: Option<String>,
    step: Option<String>,
    tenth: i64,
    pub latest: Option<Progress>,
}

impl Follow {
    /// Skips whatever run is in the file now, which belongs to an earlier command.
    pub fn new(support: &Path) -> Self {
        let path = support.join("progress.json");
        let ignore = fs::read_to_string(&path)
            .ok()
            .and_then(|text| Progress::parse(&text))
            .map(|progress| progress.run);
        Self { path, ignore, step: None, tenth: -1, latest: None }
    }

    pub fn poll(&mut self) -> Vec<String> {
        let Some(progress) = fs::read_to_string(&self.path).ok().and_then(|text| Progress::parse(&text)) else {
            return Vec::new();
        };
        self.observe(progress)
    }

    pub fn observe(&mut self, progress: Progress) -> Vec<String> {
        if self.ignore.as_deref() == Some(progress.run.as_str()) {
            return Vec::new();
        }
        let mut lines = Vec::new();
        if progress.step != self.step {
            self.step = progress.step.clone();
            self.tenth = -1;
            if let Some((index, step)) = progress.position() {
                lines.push(format!("[{}/{}] {}…", index + 1, progress.steps.len(), step.doing));
            }
        }
        if progress.bytes_total > 0 {
            let tenth = (progress.fraction.clamp(0.0, 1.0) * 10.0) as i64;
            if tenth > self.tenth {
                self.tenth = tenth;
                lines.push(format!(
                    "      {:>3.0}%  {} of {}",
                    progress.fraction.clamp(0.0, 1.0) * 100.0,
                    bytes(progress.bytes_done),
                    bytes(progress.bytes_total)
                ));
            }
        }
        self.latest = Some(progress);
        lines
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"{"version":1,"run":"a","state":"running","step":"download","fraction":0.256,"bytesDone":12300000,"bytesTotal":48000000,
        "steps":[{"id":"check","title":"Check","doing":"Checking","state":"done"},{"id":"download","title":"Download","doing":"Downloading","state":"active"}]}"#;

    #[test]
    fn parses_what_diapatch_writes_and_rejects_the_rest() {
        let progress = Progress::parse(SAMPLE).unwrap();
        assert_eq!(
            progress.status().unwrap(),
            "[2/2] Downloading… 26%  12.3 MB of 48.0 MB"
        );
        assert!(Progress::parse("{\"version\":2,\"run\":\"a\",\"state\":\"running\",\"steps\":[],\"step\":null}").is_none());
        assert!(Progress::parse("{half a file").is_none());
    }

    #[test]
    fn bytes_keep_one_decimal_from_megabytes() {
        assert_eq!(bytes(48_000_000), "48.0 MB");
        assert_eq!(bytes(960_161), "960 KB");
        assert_eq!(bytes(704_038_560), "704.0 MB");
        assert_eq!(bytes(12), "12 bytes");
    }

    #[test]
    fn prints_each_step_and_each_tenth_once() {
        let dir = tempfile::tempdir().unwrap();
        let mut follow = Follow::new(dir.path());
        let first = follow.observe(Progress::parse(SAMPLE).unwrap());
        assert_eq!(first, ["[2/2] Downloading…", "       26%  12.3 MB of 48.0 MB"]);
        assert!(follow.observe(Progress::parse(SAMPLE).unwrap()).is_empty());
        let mut next = Progress::parse(SAMPLE).unwrap();
        next.fraction = 0.31;
        next.bytes_done = 14_900_000;
        assert_eq!(follow.observe(next).len(), 1);
    }

    #[test]
    fn ignores_the_run_an_earlier_command_left_behind() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("progress.json"), SAMPLE).unwrap();
        let mut follow = Follow::new(dir.path());
        assert!(follow.poll().is_empty());
        fs::write(dir.path().join("progress.json"), SAMPLE.replace("\"run\":\"a\"", "\"run\":\"b\"")).unwrap();
        assert!(!follow.poll().is_empty());
        assert_eq!(follow.latest.as_ref().unwrap().run, "b");
    }
}
