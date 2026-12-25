//! Building the multipart request for a post with media.
//!
//! Every file is opened before anything is sent, so a file that vanished stops the post whole
//! and no album goes out short one item. A stream cannot be replayed, so each attempt builds
//! its form fresh.

use postit_agent_kit::files;
use postit_core::{AgentError, MediaAsset, MediaStore};
use reqwest::multipart::Form;
use serde_json::{Map, Value, json};

use crate::compose::{Method, Options, album_type};

/// What one publish sends, apart from where.
#[derive(Clone, Copy)]
pub(crate) struct Outgoing<'a> {
    /// The Bot API method.
    pub method: Method,
    /// The files, in the variant's order.
    pub assets: &'a [MediaAsset],
    /// The composed text, sent as the caption when there are files.
    pub text: &'a str,
    /// The per-post options.
    pub options: Options,
}

/// What a video says about itself, left out when not probed (never sent as zero).
fn video_fields(asset: &MediaAsset) -> Map<String, Value> {
    let mut fields = Map::new();
    fields.insert("supports_streaming".to_owned(), json!(true));
    if let (Some(width), Some(height)) = (asset.width, asset.height) {
        fields.insert("width".to_owned(), json!(width));
        fields.insert("height".to_owned(), json!(height));
    }
    if let Some(ms) = asset.duration_ms {
        fields.insert("duration".to_owned(), json!(ms.div_ceil(1000)));
    }
    fields
}

fn field_name(method: Method) -> &'static str {
    match method {
        Method::Photo => "photo",
        Method::Animation => "animation",
        Method::Video => "video",
        _ => "document",
    }
}

/// The form for `out` (not `sendMessage`) to `chat_id`, with the caption on the first item.
///
/// # Errors
/// A permanent violation at `media[i]` for a file that is missing or not ready.
pub(crate) async fn form(
    store: &dyn MediaStore,
    chat_id: i64,
    out: Outgoing<'_>,
) -> Result<Form, AgentError> {
    let Outgoing {
        method,
        assets,
        text: caption,
        options,
    } = out;
    let mut parts = Vec::with_capacity(assets.len());
    for (i, asset) in assets.iter().enumerate() {
        parts.push(files::part(store, asset, i).await?);
    }
    let mut form = Form::new().text("chat_id", chat_id.to_string());
    if options.silent {
        form = form.text("disable_notification", "true");
    }
    if options.protect_content {
        form = form.text("protect_content", "true");
    }
    if method == Method::Album {
        let items: Vec<Value> = assets
            .iter()
            .enumerate()
            .map(|(i, asset)| {
                let kind = album_type(asset, options.as_file);
                let mut item = if kind == "video" {
                    video_fields(asset)
                } else {
                    Map::new()
                };
                item.insert("type".to_owned(), json!(kind));
                item.insert("media".to_owned(), json!(format!("attach://file{i}")));
                if i == 0 && !caption.is_empty() {
                    item.insert("caption".to_owned(), json!(caption));
                }
                Value::Object(item)
            })
            .collect();
        form = form.text("media", Value::Array(items).to_string());
        for (i, part) in parts.into_iter().enumerate() {
            form = form.part(format!("file{i}"), part);
        }
        return Ok(form);
    }
    if !caption.is_empty() {
        form = form.text("caption", caption.to_owned());
    }
    if let (Method::Video, Some(asset)) = (method, assets.first()) {
        for (name, value) in video_fields(asset) {
            form = form.text(name, value.to_string());
        }
    }
    if let Some(part) = parts.into_iter().next() {
        form = form.part(field_name(method), part);
    }
    Ok(form)
}
