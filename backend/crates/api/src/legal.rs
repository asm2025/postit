//! Startup-compiled Markdown legal pages.

use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::Read as _;
use std::path::{Path, PathBuf};

use pulldown_cmark::{Options, Parser, html};

use crate::dto::LegalPagesDto;

/// Largest Markdown file accepted for a legal page, in bytes.
pub const MAX_LEGAL_MARKDOWN_BYTES: usize = 512 * 1024;

/// The legal pages a deployment can publish.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LegalKind {
    /// The privacy policy.
    Privacy,
    /// The terms of service.
    Terms,
    /// The data-deletion instructions.
    DataDeletion,
}

impl LegalKind {
    /// Every legal page, in navigation order.
    pub const ALL: [Self; 3] = [Self::Privacy, Self::Terms, Self::DataDeletion];

    /// URL slug, as in `/legal/{slug}`.
    #[must_use]
    pub const fn slug(self) -> &'static str {
        match self {
            Self::Privacy => "privacy",
            Self::Terms => "terms",
            Self::DataDeletion => "data-deletion",
        }
    }

    /// Public path.
    #[must_use]
    pub const fn path(self) -> &'static str {
        match self {
            Self::Privacy => "/legal/privacy",
            Self::Terms => "/legal/terms",
            Self::DataDeletion => "/legal/data-deletion",
        }
    }

    /// Fluent message ID of the page title.
    #[must_use]
    pub const fn title_key(self) -> &'static str {
        match self {
            Self::Privacy => "legal-privacy-title",
            Self::Terms => "legal-terms-title",
            Self::DataDeletion => "legal-data-deletion-title",
        }
    }

    /// Configuration key naming the page's Markdown file.
    #[must_use]
    pub const fn config_key(self) -> &'static str {
        match self {
            Self::Privacy => "legal.privacy_path",
            Self::Terms => "legal.terms_path",
            Self::DataDeletion => "legal.data_deletion_path",
        }
    }
}

/// Why a legal page's Markdown file could not be loaded.
#[derive(Debug, thiserror::Error)]
pub enum LegalLoadError {
    /// The file could not be opened or read.
    #[error("{key}: cannot read {path}: {source}", path = .path.display())]
    Read {
        /// The configuration key naming the file.
        key: &'static str,
        /// The path that failed.
        path: PathBuf,
        /// The underlying error.
        #[source]
        source: std::io::Error,
    },
    /// The file exceeds [`MAX_LEGAL_MARKDOWN_BYTES`].
    #[error("{key}: file exceeds the {max_bytes} byte limit")]
    TooLarge {
        /// The configuration key naming the file.
        key: &'static str,
        /// The limit, in bytes.
        max_bytes: usize,
    },
    /// The file is not valid UTF-8.
    #[error("{key}: file is not valid UTF-8")]
    InvalidUtf8 {
        /// The configuration key naming the file.
        key: &'static str,
    },
}

/// Sanitized legal page HTML, compiled once at API startup.
#[derive(Debug, Clone, Default)]
pub struct LegalPages {
    privacy: Option<String>,
    terms: Option<String>,
    data_deletion: Option<String>,
}

impl LegalPages {
    /// No legal pages configured.
    #[must_use]
    pub fn empty() -> Self {
        Self::default()
    }

    /// Loads and compiles every configured legal page.
    ///
    /// # Errors
    ///
    /// Fails when a configured file is missing, unreadable, not valid UTF-8, or larger than
    /// [`MAX_LEGAL_MARKDOWN_BYTES`].
    pub fn load(settings: &postit_config::LegalSettings) -> Result<Self, LegalLoadError> {
        Ok(Self {
            privacy: load_one(LegalKind::Privacy, settings.privacy_path.as_deref())?,
            terms: load_one(LegalKind::Terms, settings.terms_path.as_deref())?,
            data_deletion: load_one(
                LegalKind::DataDeletion,
                settings.data_deletion_path.as_deref(),
            )?,
        })
    }

    /// Compiles the given Markdown directly, for tests.
    ///
    /// # Errors
    ///
    /// Currently never fails; the signature matches [`Self::load`].
    pub fn from_markdown(
        privacy: Option<&str>,
        terms: Option<&str>,
        data_deletion: Option<&str>,
    ) -> Result<Self, LegalLoadError> {
        Ok(Self {
            privacy: privacy.map(render),
            terms: terms.map(render),
            data_deletion: data_deletion.map(render),
        })
    }

    /// The sanitized HTML body of `kind`, or `None` when the page is not configured.
    #[must_use]
    pub fn html(&self, kind: LegalKind) -> Option<&str> {
        match kind {
            LegalKind::Privacy => self.privacy.as_deref(),
            LegalKind::Terms => self.terms.as_deref(),
            LegalKind::DataDeletion => self.data_deletion.as_deref(),
        }
    }

    /// Which legal pages this deployment publishes.
    #[must_use]
    pub fn availability(&self) -> LegalPagesDto {
        LegalPagesDto {
            privacy: self.privacy.is_some(),
            terms: self.terms.is_some(),
            data_deletion: self.data_deletion.is_some(),
        }
    }
}

fn load_one(kind: LegalKind, path: Option<&Path>) -> Result<Option<String>, LegalLoadError> {
    let Some(path) = path else {
        return Ok(None);
    };
    let key = kind.config_key();
    let read_error = |source| LegalLoadError::Read {
        key,
        path: path.to_owned(),
        source,
    };
    let file = File::open(path).map_err(read_error)?;
    let mut bytes = Vec::new();
    file.take((MAX_LEGAL_MARKDOWN_BYTES as u64).saturating_add(1))
        .read_to_end(&mut bytes)
        .map_err(read_error)?;
    if bytes.len() > MAX_LEGAL_MARKDOWN_BYTES {
        return Err(LegalLoadError::TooLarge {
            key,
            max_bytes: MAX_LEGAL_MARKDOWN_BYTES,
        });
    }
    let markdown = String::from_utf8(bytes).map_err(|_| LegalLoadError::InvalidUtf8 { key })?;
    Ok(Some(render(&markdown)))
}

/// Compiles Markdown to HTML and strips everything outside the prose allowlist.
fn render(markdown: &str) -> String {
    let mut options = Options::empty();
    options.insert(Options::ENABLE_TABLES);
    options.insert(Options::ENABLE_STRIKETHROUGH);
    let parser = Parser::new_ext(markdown, options);
    let mut raw = String::new();
    html::push_html(&mut raw, parser);
    sanitizer().clean(&raw).to_string()
}

fn sanitizer() -> ammonia::Builder<'static> {
    let mut builder = ammonia::Builder::default();
    builder.tags(HashSet::from([
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
        "p",
        "br",
        "hr",
        "blockquote",
        "pre",
        "code",
        "ul",
        "ol",
        "li",
        "dl",
        "dt",
        "dd",
        "table",
        "thead",
        "tbody",
        "tr",
        "th",
        "td",
        "a",
        "em",
        "strong",
        "del",
        "sup",
        "sub",
        "span",
        "div",
    ]));
    builder.tag_attributes(HashMap::from([
        ("a", HashSet::from(["href", "title"])),
        ("th", HashSet::from(["style"])),
        ("td", HashSet::from(["style"])),
        ("ol", HashSet::from(["start"])),
    ]));
    builder.generic_attributes(HashSet::new());
    builder.url_schemes(HashSet::from(["http", "https", "mailto", "tel"]));
    builder.link_rel(Some("noopener noreferrer"));
    builder.filter_style_properties(HashSet::from(["text-align"]));
    builder
}
