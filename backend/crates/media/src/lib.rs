//! Media: content sniffing, storage keys, the file store, probing, thumbnails, URL signing, and
//! the service the API calls.

pub mod clean;
mod deletion;
mod error;
mod frames;
pub mod gc;
mod intake;
mod probe;
mod service;
mod shrink;
mod signing;
mod sniff;
mod storage;
#[cfg(feature = "testkit")]
pub mod testkit;
mod thumbnail;

pub use clean::{CleanError, CleanedImage, clean_image, clean_video};
pub use deletion::MediaDeletionStep;
pub use error::MediaServiceError;
pub use frames::MediaFrames;
#[cfg(feature = "ffprobe")]
pub use probe::FfprobeProbe;
pub use probe::NativeProbe;
pub use service::{MediaService, MediaServiceDeps, PublicMediaError, ServedFile, Usage, ViewUrls};
pub use shrink::Shrinker;
pub use signing::{SignedTarget, SignedUrlMediaHost, UrlSigner};
pub use sniff::{SNIFF_LEN, Sniffed, sniff};
pub use storage::{FsMediaStore, PARTS_DIR, StorageKey};
pub use thumbnail::Thumbnailer;
