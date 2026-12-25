//! Cleaning videos at upload: hidden data is removed, tracks and streams survive.
#![allow(clippy::unwrap_used, clippy::panic)]

use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::process::Command;

use image::{DynamicImage, ImageFormat, Rgb, RgbImage};
use postit_media::clean::{CleanError, clean_video};
use serde_json::Value;

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

fn ffmpeg() -> PathBuf {
    PathBuf::from("ffmpeg")
}

fn run(mut command: Command) -> String {
    let output = command.output().unwrap();
    assert!(
        output.status.success(),
        "command failed: {:?}\nstdout: {}\nstderr: {}",
        command,
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).into_owned()
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack
        .windows(needle.len())
        .any(|window| window == needle)
}

fn probe(path: &Path) -> Value {
    let out = run({
        let mut c = Command::new("ffprobe");
        c.args(["-v", "error", "-print_format", "json", "-show_streams"])
            .arg(path);
        c
    });
    serde_json::from_str(&out).unwrap()
}

fn stream_types(path: &Path) -> Vec<String> {
    probe(path)["streams"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s["codec_type"].as_str().unwrap().to_owned())
        .collect()
}

fn rotation(stream: &Value) -> Option<f64> {
    stream["side_data_list"]
        .as_array()?
        .iter()
        .find_map(|data| data["rotation"].as_f64())
}

fn stream_hash(path: &Path, map: &str) -> String {
    let out = run({
        let mut c = Command::new("ffmpeg");
        c.args(["-nostdin", "-v", "error", "-i"]).arg(path).args([
            "-map",
            map,
            "-c",
            "copy",
            "-f",
            "streamhash",
            "-hash",
            "sha256",
            "-",
        ]);
        c
    });
    let line = out
        .lines()
        .find(|line| !line.starts_with('#') && !line.trim().is_empty())
        .unwrap_or_else(|| panic!("no stream hash line in {out:?}"));
    line.split(',').nth(2).unwrap().trim().to_owned()
}

fn video_tag(path: &Path) -> String {
    run({
        let mut c = Command::new("ffprobe");
        c.args([
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=codec_tag_string",
            "-of",
            "default=nw=1:nk=1",
        ])
        .arg(path);
        c
    })
    .trim()
    .to_owned()
}

/// A QuickTime-branded movie with GPS and title metadata, a chapter, an audio track, a subtitle
/// track, a timecode data track, an attached cover picture, and rotation 90.
fn planted_mov(dir: &Path) -> PathBuf {
    let cover = dynamic_image(16, 12);
    std::fs::write(dir.join("cover.jpg"), cover).unwrap();
    std::fs::write(
        dir.join("subs.srt"),
        "1\n00:00:00,000 --> 00:00:00,900\nSUBSEKRET\n",
    )
    .unwrap();
    std::fs::write(
        dir.join("meta.txt"),
        ";FFMETADATA1\ntitle=TITLESEKRET\ncomment=GPS +48.8577\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=1000\ntitle=CHAPTERSEKRET\n",
    )
    .unwrap();
    let input = dir.join("planted.mov");
    let mut c = Command::new("ffmpeg");
    c.args([
        "-nostdin",
        "-v",
        "error",
        "-y",
        "-display_rotation:v:0",
        "90",
        "-noautorotate",
        "-f",
        "lavfi",
        "-i",
        "testsrc=size=160x120:rate=10:duration=1",
        "-f",
        "lavfi",
        "-i",
        "sine=frequency=440:duration=1",
        "-i",
    ])
    .arg(dir.join("cover.jpg"))
    .arg("-i")
    .arg(dir.join("subs.srt"))
    .arg("-i")
    .arg(dir.join("meta.txt"))
    .args([
        "-map",
        "0:v",
        "-map",
        "1:a",
        "-map",
        "3:s",
        "-map",
        "2:v",
        "-c:v:0",
        "libx264",
        "-pix_fmt",
        "yuv420p",
        "-c:a",
        "aac",
        "-c:s",
        "mov_text",
        "-c:v:1",
        "mjpeg",
        "-disposition:v:1",
        "attached_pic",
        "-map_metadata",
        "4",
        "-map_chapters",
        "4",
        "-timecode",
        "01:00:00:00",
        "-f",
        "mp4",
        "-brand",
        "qt  ",
    ])
    .arg(&input);
    run(c);
    input
}

fn dynamic_image(w: u32, h: u32) -> Vec<u8> {
    let mut out = Cursor::new(Vec::new());
    DynamicImage::ImageRgb8(RgbImage::from_pixel(w, h, Rgb([200, 30, 30])))
        .write_to(&mut out, ImageFormat::Jpeg)
        .unwrap();
    out.into_inner()
}

#[tokio::test]
async fn video_loses_hidden_data() {
    let dir = tempfile::tempdir().unwrap();
    let input = planted_mov(dir.path());
    let output = dir.path().join("cleaned.mov");
    let input_bytes = std::fs::read(&input).unwrap();
    for secret in [
        b"GPS +48.8577".as_slice(),
        b"TITLESEKRET".as_slice(),
        b"CHAPTERSEKRET".as_slice(),
        b"SUBSEKRET".as_slice(),
    ] {
        assert!(
            contains(&input_bytes, secret),
            "{secret:?} missing from input"
        );
    }
    let types = stream_types(&input);
    assert!(types.contains(&"subtitle".to_string()), "{types:?}");
    assert!(types.contains(&"data".to_string()), "{types:?}");
    assert_eq!(
        probe(&input)["streams"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|s| s["disposition"]["attached_pic"] == 1)
            .count(),
        1
    );
    let video_before = stream_hash(&input, "0:v:0");
    let audio_before = stream_hash(&input, "0:a:0");

    clean_video(&ffmpeg(), "video/quicktime", &input, &output)
        .await
        .unwrap();

    let output_bytes = std::fs::read(&output).unwrap();
    for secret in [
        b"GPS +48.8577".as_slice(),
        b"TITLESEKRET".as_slice(),
        b"CHAPTERSEKRET".as_slice(),
        b"SUBSEKRET".as_slice(),
    ] {
        assert!(
            !contains(&output_bytes, secret),
            "{secret:?} survived cleaning"
        );
    }
    assert_eq!(
        stream_types(&output),
        vec!["video".to_string(), "audio".to_string()]
    );
    let probed = probe(&output);
    assert_eq!(rotation(&probed["streams"][0]), Some(90.0));
    assert_eq!(stream_hash(&output, "0:v:0"), video_before);
    assert_eq!(stream_hash(&output, "0:a:0"), audio_before);
}

#[tokio::test]
async fn hevc_keeps_its_tag() {
    let input = fixture("hevc.mp4");
    assert_eq!(video_tag(&input), "hvc1");
    let dir = tempfile::tempdir().unwrap();
    let output = dir.path().join("cleaned.mp4");
    clean_video(&ffmpeg(), "video/mp4", &input, &output)
        .await
        .unwrap();
    assert_eq!(video_tag(&output), "hvc1");
    assert_eq!(stream_types(&output), vec!["video".to_string()]);
}

#[tokio::test]
async fn silent_video_is_accepted() {
    let input = fixture("landscape.mp4");
    assert_eq!(stream_types(&input), vec!["video".to_string()]);
    let dir = tempfile::tempdir().unwrap();
    let output = dir.path().join("cleaned.mp4");
    clean_video(&ffmpeg(), "video/mp4", &input, &output)
        .await
        .unwrap();
    assert_eq!(stream_types(&output), vec!["video".to_string()]);
    assert!(std::fs::metadata(&output).unwrap().len() > 0);
}

#[tokio::test]
async fn non_executable_ffmpeg_is_tool_missing() {
    let dir = tempfile::tempdir().unwrap();
    let input = fixture("landscape.mp4");
    let path = dir.path().join("not-executable-ffmpeg");
    std::fs::write(&path, b"not an executable").unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
    }
    let output = dir.path().join("out.mp4");
    let err = clean_video(&path, "video/mp4", &input, &output)
        .await
        .unwrap_err();
    assert!(matches!(err, CleanError::ToolMissing), "{err:?}");
    assert!(!output.exists());

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let bad = dir.path().join("bad-ffmpeg");
        std::fs::write(&bad, b"not a program").unwrap();
        std::fs::set_permissions(&bad, std::fs::Permissions::from_mode(0o755)).unwrap();
        let err = clean_video(&bad, "video/mp4", &input, &output)
            .await
            .unwrap_err();
        assert!(matches!(err, CleanError::ToolMissing), "{err:?}");
    }
    #[cfg(windows)]
    {
        let bad = dir.path().join("bad-ffmpeg.exe");
        std::fs::write(&bad, b"not a program").unwrap();
        let err = clean_video(&bad, "video/mp4", &input, &output)
            .await
            .unwrap_err();
        assert!(matches!(err, CleanError::ToolMissing), "{err:?}");
        assert!(!output.exists());
    }
}

#[tokio::test]
async fn missing_ffmpeg_is_its_own_error() {
    let dir = tempfile::tempdir().unwrap();
    let input = fixture("landscape.mp4");
    let missing = dir.path().join("not-an-ffmpeg");
    let output = dir.path().join("out.mp4");
    let err = clean_video(&missing, "video/mp4", &input, &output)
        .await
        .unwrap_err();
    assert!(matches!(err, CleanError::ToolMissing), "{err:?}");
    assert!(!output.exists());

    let damaged = dir.path().join("damaged.mp4");
    std::fs::write(&damaged, b"\0\0\0\x18ftypisom\0\0\0\0isomiso2mp41junk").unwrap();
    let output = dir.path().join("damaged-out.mp4");
    let err = clean_video(&ffmpeg(), "video/mp4", &damaged, &output)
        .await
        .unwrap_err();
    assert!(matches!(err, CleanError::NotCleanable), "{err:?}");
    assert!(!output.exists());
}
