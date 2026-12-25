//! Removes hidden data from `MP4` and `QuickTime` movies by copying only their video and audio
//! tracks into a new container with `ffmpeg`.

use std::path::Path;
use std::process::Stdio;

use super::CleanError;

fn output_format(mime: &str) -> Option<&'static str> {
    match mime {
        "video/mp4" => Some("mp4"),
        "video/quicktime" => Some("mov"),
        _ => None,
    }
}

/// Cleans the video at `input` of the given MIME type and writes it to `output`.
///
/// Only the video and audio tracks are kept, copied without re-encoding, with the rotation and
/// without metadata, chapters, subtitles, data tracks, or cover pictures.
///
/// # Errors
///
/// [`CleanError::NotCleanable`] when the MIME type is not a video this module supports or the
/// input cannot be read, [`CleanError::ToolMissing`] when `ffmpeg` cannot be started, and
/// [`CleanError::Io`] for another start failure.
pub async fn clean_video(
    ffmpeg: &Path,
    mime: &str,
    input: &Path,
    output: &Path,
) -> Result<(), CleanError> {
    let format = output_format(mime).ok_or(CleanError::NotCleanable)?;
    let mut command = tokio::process::Command::new(ffmpeg);
    command
        .args([
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-protocol_whitelist",
            "file",
            "-i",
        ])
        .arg(input)
        .args([
            "-map",
            "0:V",
            "-map",
            "0:a?",
            "-c",
            "copy",
            "-map_metadata",
            "-1",
            "-map_metadata:s",
            "-1",
            "-map_chapters",
            "-1",
            "-write_tmcd",
            "0",
            "-movflags",
            "+faststart",
            "-fflags",
            "+bitexact",
            "-protocol_whitelist",
            "file",
            "-f",
            format,
        ])
        .arg(output)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    let status = match command.status().await {
        Ok(status) => status,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            return Err(CleanError::ToolMissing);
        }
        Err(err) => return Err(CleanError::Io(err)),
    };
    let written = status.success()
        && tokio::fs::metadata(output)
            .await
            .is_ok_and(|meta| meta.is_file() && meta.len() > 0);
    if !written {
        let _ = tokio::fs::remove_file(output).await;
        return Err(CleanError::NotCleanable);
    }
    Ok(())
}
