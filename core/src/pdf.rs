//! Locks and unlocks PDFs with a password: the standard PDF security handler
//! (AES-256, PDF 2.0), so any PDF app opens a locked file once the password is typed.
//! Everything happens on this phone. The original file is never changed.

use std::collections::BTreeMap;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use lopdf::encryption::crypt_filters::{Aes256CryptFilter, CryptFilter};
use lopdf::{Document, EncryptionState, EncryptionVersion, Permissions};

/// The largest PDF handled, because the whole file is read into memory.
pub const MAX_PDF_BYTES: u64 = 200 * 1024 * 1024;

/// Why a PDF could not be locked or unlocked.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PdfProblem {
    NotPdf,
    TooBig,
    WrongPassword,
    AlreadyLocked,
    NotLocked,
    /// A file that can't be read or the result can't be saved.
    Unreadable,
}

impl std::fmt::Display for PdfProblem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            PdfProblem::NotPdf => "this file isn't a PDF that can be read",
            PdfProblem::TooBig => "this PDF is too large",
            PdfProblem::WrongPassword => "that password doesn't open this PDF",
            PdfProblem::AlreadyLocked => "this PDF is already locked",
            PdfProblem::NotLocked => "this PDF has no password",
            PdfProblem::Unreadable => "the file could not be read or saved",
        })
    }
}

impl std::error::Error for PdfProblem {}

fn read_all(mut source: impl Read) -> Result<Vec<u8>, PdfProblem> {
    let mut bytes = Vec::new();
    (&mut source).take(MAX_PDF_BYTES + 1).read_to_end(&mut bytes).map_err(|_| PdfProblem::Unreadable)?;
    if bytes.len() as u64 > MAX_PDF_BYTES {
        return Err(PdfProblem::TooBig);
    }
    Ok(bytes)
}

/// A PDF still locked when read without a password.
fn load(bytes: &[u8]) -> Result<Document, PdfProblem> {
    if !bytes.windows(5).take(1024).any(|w| w == b"%PDF-") {
        return Err(PdfProblem::NotPdf);
    }
    Document::load_mem(bytes).map_err(|_| PdfProblem::NotPdf)
}

/// Whether the PDF has a password. Fails for anything that isn't a readable PDF.
pub fn is_locked(source: impl Read) -> Result<bool, PdfProblem> {
    let bytes = read_all(source)?;
    match Document::load_mem(&bytes) {
        Ok(doc) => {
            let locked = doc.is_encrypted();
            // A PDF that needs a password to open is locked even if it loaded.
            Ok(locked)
        }
        Err(_) if looks_encrypted(&bytes) => Ok(true),
        Err(_) => Err(PdfProblem::NotPdf),
    }
}

fn looks_encrypted(bytes: &[u8]) -> bool {
    bytes.starts_with(b"%PDF-") && bytes.windows(8).any(|w| w == b"/Encrypt")
}

/// The locked copy's bytes.
pub fn lock_bytes(source: impl Read, password: &str) -> Result<Vec<u8>, PdfProblem> {
    let bytes = read_all(source)?;
    let mut doc = match Document::load_mem(&bytes) {
        Ok(doc) => doc,
        Err(_) if looks_encrypted(&bytes) => return Err(PdfProblem::AlreadyLocked),
        Err(_) => return Err(load(&bytes).err().unwrap_or(PdfProblem::NotPdf)),
    };
    if doc.is_encrypted() {
        return Err(PdfProblem::AlreadyLocked);
    }
    let mut key = [0u8; 32];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut key).map_err(|_| PdfProblem::Unreadable)?;
    let filter: Arc<dyn CryptFilter> = Arc::new(Aes256CryptFilter);
    let state = EncryptionState::try_from(EncryptionVersion::V5 {
        encrypt_metadata: true,
        crypt_filters: BTreeMap::from([(b"StdCF".to_vec(), filter)]),
        file_encryption_key: &key,
        stream_filter: b"StdCF".to_vec(),
        string_filter: b"StdCF".to_vec(),
        owner_password: password,
        user_password: password,
        permissions: Permissions::all(),
    })
    .map_err(|_| PdfProblem::Unreadable)?;
    doc.encrypt(&state).map_err(|_| PdfProblem::Unreadable)?;
    let mut out = Vec::new();
    doc.save_to(&mut out).map_err(|_| PdfProblem::Unreadable)?;
    Ok(out)
}

/// The unlocked copy's bytes.
pub fn unlock_bytes(source: impl Read, password: &str) -> Result<Vec<u8>, PdfProblem> {
    let bytes = read_all(source)?;
    if !bytes.starts_with(b"%PDF-") && load(&bytes).is_err() {
        return Err(PdfProblem::NotPdf);
    }
    let mut doc =
        Document::load_mem_with_options(&bytes, lopdf::LoadOptions::with_password(password)).map_err(|_| {
            if looks_encrypted(&bytes) {
                PdfProblem::WrongPassword
            } else {
                PdfProblem::NotPdf
            }
        })?;
    // A PDF opened without a password was never locked.
    if Document::load_mem(&bytes).map(|d| !d.is_encrypted()).unwrap_or(false) {
        return Err(PdfProblem::NotLocked);
    }
    if doc.is_encrypted() {
        doc.decrypt(password).map_err(|_| PdfProblem::WrongPassword)?;
    }
    let mut out = Vec::new();
    doc.save_to(&mut out).map_err(|_| PdfProblem::Unreadable)?;
    Ok(out)
}

/// `name` with `-suffix` before its `.pdf`, and a number when that file exists.
pub fn result_path(dir: &Path, name: &str, suffix: &str) -> PathBuf {
    let stem: String = name
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("document")
        .trim_end_matches(".pdf")
        .trim_end_matches(".PDF")
        .chars()
        .map(|c| if c.is_control() || "<>:\"|?*".contains(c) { '_' } else { c })
        .collect();
    let stem = if stem.trim().is_empty() { "document".to_string() } else { stem };
    let first = dir.join(format!("{stem}-{suffix}.pdf"));
    let mut path = first;
    let mut n = 1;
    while path.exists() {
        path = dir.join(format!("{stem}-{suffix} ({n}).pdf"));
        n += 1;
    }
    path
}

/// Saves `bytes` as a new file, written whole or not at all.
pub fn save(dir: &Path, name: &str, suffix: &str, bytes: &[u8]) -> Result<PathBuf, PdfProblem> {
    fs::create_dir_all(dir).map_err(|_| PdfProblem::Unreadable)?;
    let path = result_path(dir, name, suffix);
    let part = path.with_extension("pdf.part");
    let written = fs::File::create(&part).and_then(|mut f| f.write_all(bytes).and_then(|_| f.sync_all()));
    if written.is_err() || fs::rename(&part, &path).is_err() {
        let _ = fs::remove_file(&part);
        return Err(PdfProblem::Unreadable);
    }
    Ok(path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use lopdf::content::{Content, Operation};
    use lopdf::{dictionary, Object, Stream};

    fn sample() -> Vec<u8> {
        let mut doc = Document::with_version("1.5");
        let pages = doc.new_object_id();
        let font = doc.add_object(dictionary! {"Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica"});
        let resources = doc.add_object(dictionary! {"Font" => dictionary! {"F1" => font}});
        let content = Content {
            operations: vec![
                Operation::new("BT", vec![]),
                Operation::new("Tf", vec!["F1".into(), 24.into()]),
                Operation::new("Td", vec![50.into(), 700.into()]),
                Operation::new("Tj", vec![Object::string_literal("Secret words")]),
                Operation::new("ET", vec![]),
            ],
        };
        let content_id = doc.add_object(Stream::new(dictionary! {}, content.encode().unwrap()));
        let page = doc.add_object(dictionary! {
            "Type" => "Page", "Parent" => pages, "Contents" => content_id, "Resources" => resources,
            "MediaBox" => vec![0.into(), 0.into(), 595.into(), 842.into()],
        });
        doc.objects.insert(
            pages,
            Object::Dictionary(dictionary! {"Type" => "Pages", "Kids" => vec![page.into()], "Count" => 1}),
        );
        let catalog = doc.add_object(dictionary! {"Type" => "Catalog", "Pages" => pages});
        doc.trailer.set("Root", catalog);
        let mut out = Vec::new();
        doc.save_to(&mut out).unwrap();
        out
    }

    fn text_of(bytes: &[u8]) -> String {
        let doc = Document::load_mem(bytes).unwrap();
        doc.extract_text(&[1]).unwrap()
    }

    #[test]
    fn a_locked_pdf_needs_its_password_and_unlocks_to_the_same_text() {
        let plain = sample();
        assert!(!is_locked(&plain[..]).unwrap());
        let locked = lock_bytes(&plain[..], "correct horse").unwrap();
        assert!(is_locked(&locked[..]).unwrap());
        assert!(!locked.windows(12).any(|w| w == b"Secret words"));
        let back = unlock_bytes(&locked[..], "correct horse").unwrap();
        assert!(!is_locked(&back[..]).unwrap());
        assert!(text_of(&back).contains("Secret words"));
    }

    #[test]
    fn a_wrong_password_is_refused() {
        let locked = lock_bytes(&sample()[..], "right").unwrap();
        assert_eq!(unlock_bytes(&locked[..], "wrong").unwrap_err(), PdfProblem::WrongPassword);
        assert_eq!(unlock_bytes(&locked[..], "").unwrap_err(), PdfProblem::WrongPassword);
    }

    #[test]
    fn locking_twice_and_unlocking_a_plain_pdf_are_refused() {
        let plain = sample();
        let locked = lock_bytes(&plain[..], "pw").unwrap();
        assert_eq!(lock_bytes(&locked[..], "pw").unwrap_err(), PdfProblem::AlreadyLocked);
        assert_eq!(unlock_bytes(&plain[..], "pw").unwrap_err(), PdfProblem::NotLocked);
    }

    #[test]
    fn something_that_is_not_a_pdf_is_refused() {
        assert_eq!(is_locked(&b"just some text"[..]).unwrap_err(), PdfProblem::NotPdf);
        assert_eq!(lock_bytes(&b"just some text"[..], "pw").unwrap_err(), PdfProblem::NotPdf);
        assert_eq!(unlock_bytes(&b"just some text"[..], "pw").unwrap_err(), PdfProblem::NotPdf);
    }

    #[test]
    fn passwords_with_other_scripts_work() {
        let locked = lock_bytes(&sample()[..], "पासवर्ड ключ 密码").unwrap();
        assert!(unlock_bytes(&locked[..], "पासवर्ड ключ 密码").is_ok());
    }

    #[test]
    fn results_are_saved_beside_each_other_without_replacing() {
        let dir = tempfile::tempdir().unwrap();
        let a = save(dir.path(), "invoice.pdf", "locked", b"one").unwrap();
        let b = save(dir.path(), "invoice.pdf", "locked", b"two").unwrap();
        assert_eq!(a.file_name().unwrap(), "invoice-locked.pdf");
        assert_eq!(b.file_name().unwrap(), "invoice-locked (1).pdf");
        assert_eq!(fs::read(&a).unwrap(), b"one");
        assert!(!dir.path().join("invoice-locked.pdf.part").exists());
    }

    #[test]
    fn odd_names_stay_inside_the_folder() {
        let dir = tempfile::tempdir().unwrap();
        let p = save(dir.path(), "../../a:b.pdf", "unlocked", b"x").unwrap();
        assert_eq!(p.parent().unwrap(), dir.path());
    }
}
