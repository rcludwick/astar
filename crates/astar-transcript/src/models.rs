// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The model files the speech helper can load: which there are, where they
//! live on disk, whether one is what its publisher put out and, with the
//! `download` feature, fetching one.

use std::ffi::OsString;
use std::fmt::Write as _;
use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};

/// Bytes read at a time. The files reach 3 GB, so none is ever held whole.
const CHUNK: usize = 64 * 1024;

/// One model file as its publisher put it out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Model {
    /// What a person or a setting calls it.
    pub name: &'static str,
    /// Its file name.
    pub file: &'static str,
    /// Where to fetch it, pinned to a commit so that it cannot change.
    pub url: &'static str,
    /// Its size.
    pub bytes: u64,
    /// Its SHA-256, in lower-case hex.
    pub sha256: &'static str,
}

/// The models astar knows: Whisper's, and Silero's for the speech check.
/// Read from the publishers' pages on 2026-12-29.
pub const MODELS: &[Model] = &[
    Model {
        name: "large-v3-turbo",
        file: "ggml-large-v3-turbo.bin",
        url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo.bin",
        bytes: 1_624_555_275,
        sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69",
    },
    Model {
        name: "large-v3-turbo-q5_0",
        file: "ggml-large-v3-turbo-q5_0.bin",
        url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin",
        bytes: 574_041_195,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
    },
    Model {
        name: "large-v3",
        file: "ggml-large-v3.bin",
        url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3.bin",
        bytes: 3_095_033_483,
        sha256: "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2",
    },
    Model {
        name: "large-v3-q5_0",
        file: "ggml-large-v3-q5_0.bin",
        url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-q5_0.bin",
        bytes: 1_081_140_203,
        sha256: "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1",
    },
    Model {
        name: "silero",
        file: "ggml-silero-v6.2.0.bin",
        url: "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v6.2.0.bin",
        bytes: 885_098,
        sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987",
    },
];

/// Why a model file is not there or not right.
#[derive(Debug, thiserror::Error)]
pub enum ModelError {
    /// The file could not be read or written.
    #[error("model file: {0}")]
    Io(#[from] io::Error),
    #[error("the model file is {got} bytes, not {want}")]
    WrongSize { want: u64, got: u64 },
    #[error("the model file's SHA-256 is wrong")]
    WrongSum,
    /// The server or the connection to it failed.
    #[error("fetching the model: {0}")]
    Http(String),
}

/// The model called `name`.
#[must_use]
pub fn find(name: &str) -> Option<&'static Model> {
    MODELS.iter().find(|model| model.name == name)
}

/// Where model files are kept: `astar/speech-models` under
/// `~/Library/Application Support` on macOS, and under `$XDG_DATA_HOME` or
/// `~/.local/share` elsewhere. `None` when the environment names no home.
#[must_use]
pub fn default_dir() -> Option<PathBuf> {
    dir_from(
        cfg!(target_os = "macos"),
        std::env::var_os("XDG_DATA_HOME"),
        std::env::var_os("HOME"),
    )
}

fn dir_from(macos: bool, xdg: Option<OsString>, home: Option<OsString>) -> Option<PathBuf> {
    let absolute = |value: Option<OsString>| value.map(PathBuf::from).filter(|p| p.is_absolute());
    let data = if macos {
        absolute(home)?.join("Library/Application Support")
    } else {
        match absolute(xdg) {
            Some(data) => data,
            None => absolute(home)?.join(".local/share"),
        }
    };
    Some(data.join("astar/speech-models"))
}

/// Whether the file at `path` is `model`'s: its size, then its SHA-256.
///
/// # Errors
///
/// [`ModelError::Io`] if it cannot be read, [`ModelError::WrongSize`] or
/// [`ModelError::WrongSum`] if it is some other file.
pub fn check(model: &Model, path: &Path) -> Result<(), ModelError> {
    let mut file = File::open(path)?;
    let got = file.metadata()?.len();
    if got != model.bytes {
        return Err(ModelError::WrongSize {
            want: model.bytes,
            got,
        });
    }
    let mut hasher = Sha256::new();
    let mut chunk = vec![0; CHUNK];
    loop {
        let read = file.read(&mut chunk)?;
        if read == 0 {
            break;
        }
        hasher.update(&chunk[..read]);
    }
    let mut sum = String::new();
    for byte in hasher.finalize() {
        // Writing to a String cannot fail.
        let _ = write!(sum, "{byte:02x}");
    }
    if sum == model.sha256 {
        Ok(())
    } else {
        Err(ModelError::WrongSum)
    }
}

#[cfg(feature = "download")]
pub use fetching::download;

#[cfg(feature = "download")]
mod fetching {
    use std::fs;
    use std::time::Duration;

    use ureq::Agent;
    use ureq::config::ConfigBuilder;
    use ureq::typestate::AgentScope;

    use super::{CHUNK, File, Model, ModelError, Path, PathBuf, Read, check, io};
    use std::io::Write as _;

    /// How long a server may say nothing before the download is given up.
    pub(super) const STALL: Duration = Duration::from_secs(60);

    /// Fetch `model` into `dir` and return its path. A file that is already
    /// there and passes [`check`] is returned without a request. `progress`
    /// is told the bytes received so far.
    ///
    /// The bytes go to `<file>.part`, which takes the real name only once its
    /// size and sum are right, and is removed on any failure. There is no
    /// limit on the whole download, only on a server that goes quiet.
    ///
    /// # Errors
    ///
    /// [`ModelError::Http`] if the server or the connection fails,
    /// [`ModelError::Io`] if the file cannot be written,
    /// [`ModelError::WrongSize`] or [`ModelError::WrongSum`] if what arrived
    /// is not the model. More than the model's size is not waited for.
    pub fn download(
        model: &Model,
        dir: &Path,
        progress: &mut dyn FnMut(u64),
    ) -> Result<PathBuf, ModelError> {
        fetch(&config(STALL).build().into(), model, dir, progress)
    }

    /// `stall` limits each single read and write, not their total: a slow
    /// line may take as long as it needs. Looking up the name and connecting
    /// have limits of their own, as reads and writes do not cover them.
    ///
    /// ureq adds no header that names astar or the user, and takes a proxy
    /// from the environment.
    pub(super) fn config(stall: Duration) -> ConfigBuilder<AgentScope> {
        Agent::config_builder()
            .timeout_resolve(Some(Duration::from_secs(30)))
            .timeout_connect(Some(Duration::from_secs(30)))
            .timeout_per_write(Some(stall))
            .timeout_per_read(Some(stall))
    }

    pub(super) fn fetch(
        agent: &Agent,
        model: &Model,
        dir: &Path,
        progress: &mut dyn FnMut(u64),
    ) -> Result<PathBuf, ModelError> {
        let path = dir.join(model.file);
        if check(model, &path).is_ok() {
            return Ok(path);
        }
        fs::create_dir_all(dir)?;
        let part = dir.join(format!("{}.part", model.file));
        let fetched = receive(agent, model, &part, progress)
            .and_then(|()| check(model, &part))
            .and_then(|()| Ok(fs::rename(&part, &path)?));
        if fetched.is_err() {
            // The first failure is the one worth reporting.
            let _ = fs::remove_file(&part);
        }
        fetched.map(|()| path)
    }

    /// Write what the server sends to `part`, up to the model's size.
    fn receive(
        agent: &Agent,
        model: &Model,
        part: &Path,
        progress: &mut dyn FnMut(u64),
    ) -> Result<(), ModelError> {
        let response = agent.get(model.url).call().map_err(|e| http(&e))?;
        let mut body = response.into_body().into_reader();
        let mut file = File::create(part)?;
        let mut chunk = vec![0; CHUNK];
        let mut got = 0;
        loop {
            let read = body.read(&mut chunk).map_err(|e: io::Error| http(&e))?;
            if read == 0 {
                break;
            }
            got += read as u64;
            if got > model.bytes {
                return Err(ModelError::WrongSize {
                    want: model.bytes,
                    got,
                });
            }
            file.write_all(&chunk[..read])?;
            progress(got);
        }
        // On disk before it gets the real name.
        file.sync_all()?;
        Ok(())
    }

    fn http(error: &dyn std::fmt::Display) -> ModelError {
        ModelError::Http(error.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    /// Made-up files: these three bytes and their published SHA-256.
    const ABC: Model = Model {
        name: "abc",
        file: "ggml-abc.bin",
        url: "http://127.0.0.1:1/never-asked",
        bytes: 3,
        sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    };

    #[test]
    fn check_takes_a_file_with_the_right_size_and_sum() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("m");
        fs::write(&path, "abc").unwrap();
        check(&ABC, &path).unwrap();
    }

    #[test]
    fn check_says_what_is_wrong() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("m");
        assert!(matches!(check(&ABC, &path), Err(ModelError::Io(_))));
        fs::write(&path, "abcd").unwrap();
        assert!(matches!(
            check(&ABC, &path),
            Err(ModelError::WrongSize { want: 3, got: 4 })
        ));
        fs::write(&path, "abd").unwrap();
        assert!(matches!(check(&ABC, &path), Err(ModelError::WrongSum)));
    }

    #[test]
    fn listed_models_can_be_trusted_and_told_apart() {
        for model in MODELS {
            assert_eq!(model.sha256.len(), 64, "{}", model.name);
            assert!(
                model
                    .sha256
                    .bytes()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)),
                "{}",
                model.name
            );
            assert!(model.url.starts_with("https://"), "{}", model.name);
            assert!(
                model
                    .url
                    .split('/')
                    .any(|part| part.len() == 40 && part.bytes().all(|b| b.is_ascii_hexdigit())),
                "{} is not pinned to a commit",
                model.name
            );
            assert!(model.url.ends_with(model.file), "{}", model.name);
            assert!(model.bytes > 0, "{}", model.name);
        }
        let mut names: Vec<_> = MODELS.iter().map(|model| model.name).collect();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), MODELS.len());
    }

    #[test]
    fn find_goes_by_name() {
        assert_eq!(find("silero").unwrap().file, "ggml-silero-v6.2.0.bin");
        assert_eq!(
            find("large-v3").unwrap().file,
            "ggml-large-v3.bin",
            "not one of the names that start the same"
        );
        assert!(find("tiny").is_none());
    }

    #[test]
    fn the_folder_is_the_platform_s_data_folder() {
        let dir = |macos, xdg: Option<&str>, home: Option<&str>| {
            dir_from(macos, xdg.map(Into::into), home.map(Into::into))
        };
        let path = |path: &str| Some(PathBuf::from(path));
        assert_eq!(
            dir(true, Some("/data"), Some("/home/x")),
            path("/home/x/Library/Application Support/astar/speech-models")
        );
        assert_eq!(
            dir(false, Some("/data"), Some("/home/x")),
            path("/data/astar/speech-models")
        );
        // The XDG rules: a variable that is empty or not absolute is ignored.
        for unusable in [None, Some(""), Some("data")] {
            assert_eq!(
                dir(false, unusable, Some("/home/x")),
                path("/home/x/.local/share/astar/speech-models")
            );
        }
        assert_eq!(dir(false, None, None), None);
        assert_eq!(dir(true, None, Some("")), None);
    }

    #[cfg(feature = "download")]
    mod download {
        use super::*;
        use crate::models::fetching::{STALL, config, fetch};
        use std::io::{BufRead, BufReader, Write as _};
        use std::net::{TcpListener, TcpStream};
        use std::sync::{Arc, Mutex};
        use std::thread;
        use std::time::Duration;

        /// What the server does once it has sent its answer.
        #[derive(Clone, Copy)]
        enum Then {
            Close,
            /// Keep the connection open and send nothing more.
            Stall,
            /// Send zeros until the client hangs up, at most 64 MB so that a
            /// client that never does fails the test without filling the disk.
            Flood,
        }

        /// The head of each request a server has had.
        type Asked = Arc<Mutex<Vec<String>>>;

        /// A server on a port of its own that gives every request `answer`.
        fn serve(answer: Vec<u8>, then: Then) -> (&'static str, Asked) {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let url = format!("http://{}/model.bin", listener.local_addr().unwrap());
            let asked = Asked::default();
            let seen = Arc::clone(&asked);
            thread::spawn(move || {
                for stream in listener.incoming() {
                    reply(&stream.unwrap(), &answer, then, &seen);
                }
            });
            (url.leak(), asked)
        }

        fn reply(mut stream: &TcpStream, answer: &[u8], then: Then, seen: &Asked) {
            let mut head = String::new();
            let mut lines = BufReader::new(stream);
            while !head.ends_with("\r\n\r\n") && lines.read_line(&mut head).unwrap() > 0 {}
            seen.lock().unwrap().push(head);
            // The client may hang up whenever it has seen enough.
            if stream.write_all(answer).is_err() {
                return;
            }
            match then {
                Then::Close => {}
                Then::Stall => {
                    // Returns when the client hangs up.
                    let _ = stream.read(&mut [0]);
                }
                Then::Flood => {
                    let zeros = vec![0; CHUNK];
                    for _ in 0..1024 {
                        if stream.write_all(&zeros).is_err() {
                            break;
                        }
                    }
                }
            }
        }

        /// A 200 answer that promises `length` bytes, or none when the end is
        /// wherever the connection closes, and then sends `body`.
        fn ok(length: Option<usize>, body: &[u8]) -> Vec<u8> {
            let length = length.map_or(String::new(), |n| format!("Content-Length: {n}\r\n"));
            let mut answer =
                format!("HTTP/1.1 200 OK\r\n{length}Connection: close\r\n\r\n").into_bytes();
            answer.extend_from_slice(body);
            answer
        }

        /// Bigger than one read, and no two stretches alike.
        fn body() -> Vec<u8> {
            (0..50_000_u32).flat_map(u32::to_le_bytes).collect()
        }

        /// The model whose file is [`body`], at `url`.
        fn model(url: &'static str) -> Model {
            let mut sum = String::new();
            for byte in Sha256::digest(body()) {
                write!(sum, "{byte:02x}").unwrap();
            }
            Model {
                name: "test",
                file: "ggml-test.bin",
                url,
                bytes: body().len() as u64,
                sha256: sum.leak(),
            }
        }

        /// [`download`](super::super::download), but never by way of a proxy
        /// that the machine's environment names.
        fn get_within(stall: Duration, model: &Model, dir: &Path) -> Result<PathBuf, ModelError> {
            let agent = config(stall).proxy(None).build().into();
            fetch(&agent, model, dir, &mut |_| {})
        }

        fn get(model: &Model, dir: &Path) -> Result<PathBuf, ModelError> {
            get_within(STALL, model, dir)
        }

        fn files(dir: &Path) -> Vec<String> {
            let mut names: Vec<_> = fs::read_dir(dir)
                .unwrap()
                .map(|entry| entry.unwrap().file_name().into_string().unwrap())
                .collect();
            names.sort();
            names
        }

        /// Fetch from a server that does this, and expect an error and an
        /// empty folder.
        fn fails(answer: Vec<u8>, then: Then) -> ModelError {
            let dir = tempfile::tempdir().unwrap();
            let (url, _) = serve(answer, then);
            let error = get(&model(url), dir.path()).unwrap_err();
            assert_eq!(files(dir.path()), [""; 0]);
            error
        }

        #[test]
        fn a_good_file_lands_under_its_own_name() {
            let top = tempfile::tempdir().unwrap();
            let dir = top.path().join("not/yet/there");
            let body = body();
            let (url, _) = serve(ok(Some(body.len()), &body), Then::Close);
            let mut progress = Vec::new();
            let agent = config(STALL).proxy(None).build().into();

            let path = fetch(&agent, &model(url), &dir, &mut |n| progress.push(n)).unwrap();

            assert_eq!(path, dir.join("ggml-test.bin"));
            assert_eq!(fs::read(&path).unwrap(), body);
            assert_eq!(files(&dir), ["ggml-test.bin"]);
            assert!(progress.is_sorted_by(|a, b| a < b), "{progress:?}");
            assert_eq!(progress.last(), Some(&(body.len() as u64)));
        }

        #[test]
        fn the_request_names_neither_astar_nor_the_user() {
            let dir = tempfile::tempdir().unwrap();
            let (url, asked) = serve(ok(Some(body().len()), &body()), Then::Close);
            get(&model(url), dir.path()).unwrap();

            let asked = asked.lock().unwrap();
            let headers: Vec<_> = asked[0]
                .lines()
                .skip(1)
                .filter_map(|line| line.split_once(':'))
                .map(|(name, value)| (name.to_ascii_lowercase(), value.trim()))
                .collect();
            for (name, value) in &headers {
                match name.as_str() {
                    "user-agent" => assert!(value.starts_with("ureq/"), "{value}"),
                    "host" | "accept" | "accept-encoding" => {}
                    _ => panic!("unexpected header {name}: {value}"),
                }
            }
            // The head was really read.
            assert!(headers.iter().any(|(name, _)| name == "host"));
        }

        #[test]
        fn a_second_call_asks_nothing() {
            let dir = tempfile::tempdir().unwrap();
            let (url, asked) = serve(ok(Some(body().len()), &body()), Then::Close);
            let model = model(url);
            let first = get(&model, dir.path()).unwrap();
            // The public function, which may look for a proxy: it has no need.
            let mut progress = Vec::new();
            let second = super::super::download(&model, dir.path(), &mut |n| progress.push(n));
            assert_eq!(second.unwrap(), first);
            assert_eq!(asked.lock().unwrap().len(), 1);
            assert_eq!(progress, [0; 0]);
        }

        #[test]
        fn a_damaged_file_is_replaced() {
            let dir = tempfile::tempdir().unwrap();
            fs::write(dir.path().join("ggml-test.bin"), "damaged").unwrap();
            fs::write(dir.path().join("ggml-test.bin.part"), "left by a crash").unwrap();
            let (url, _) = serve(ok(Some(body().len()), &body()), Then::Close);
            let path = get(&model(url), dir.path()).unwrap();
            assert_eq!(fs::read(path).unwrap(), body());
            assert_eq!(files(dir.path()), ["ggml-test.bin"]);
        }

        #[test]
        fn a_damaged_file_stays_until_the_new_one_is_complete() {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("ggml-test.bin");
            fs::write(&path, "damaged").unwrap();
            let (url, _) = serve(ok(None, &body()[..1000]), Then::Close);
            get(&model(url), dir.path()).unwrap_err();
            assert_eq!(fs::read_to_string(path).unwrap(), "damaged");
            assert_eq!(files(dir.path()), ["ggml-test.bin"]);
        }

        #[test]
        fn a_connection_closed_halfway_is_an_error() {
            let body = body();
            let half = &body[..body.len() / 2];
            let error = fails(ok(Some(body.len()), half), Then::Close);
            assert!(matches!(error, ModelError::Http(_)), "{error}");
            // With no length promised, only the size gives it away.
            let error = fails(ok(None, half), Then::Close);
            assert!(
                matches!(error, ModelError::WrongSize { got: 100_000, .. }),
                "{error}"
            );
        }

        #[test]
        fn a_wrong_sum_is_an_error() {
            let mut body = body();
            body[77] ^= 1;
            let error = fails(ok(Some(body.len()), &body), Then::Close);
            assert!(matches!(error, ModelError::WrongSum), "{error}");
        }

        #[test]
        fn a_body_with_no_end_is_cut_off() {
            let error = fails(ok(None, &[]), Then::Flood);
            let ModelError::WrongSize { want, got } = error else {
                panic!("{error}");
            };
            assert!(got > want && got < 2 * want, "{got} of {want}");
        }

        #[test]
        fn a_404_is_an_error() {
            let answer =
                b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            let error = fails(answer.to_vec(), Then::Close);
            assert!(
                matches!(&error, ModelError::Http(e) if e.contains("404")),
                "{error}"
            );
        }

        #[test]
        fn a_server_that_goes_quiet_is_given_up_on() {
            let dir = tempfile::tempdir().unwrap();
            let body = body();
            let (url, _) = serve(ok(Some(body.len()), &body[..1000]), Then::Stall);
            let stall = Duration::from_millis(500);
            let error = get_within(stall, &model(url), dir.path()).unwrap_err();
            assert!(matches!(error, ModelError::Http(_)), "{error}");
            assert_eq!(files(dir.path()), [""; 0]);
        }
    }
}
