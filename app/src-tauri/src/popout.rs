//! Pop-out windows: a pane of the workspace in a window of its own.
//!
//! The page asks for one with `window.open("/popout.html?id=…")` and then moves the pane's elements into
//! it, so the pop-out runs no code of its own and never talks to this program. Tauri refuses `window.open`
//! unless the window that asks was built with a handler for it: this is that handler.

use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::sync::{Mutex, MutexGuard};
use tauri::webview::{NewWindowFeatures, NewWindowResponse};
use tauri::window::Color;
use tauri::{AppHandle, Manager, Url, WebviewUrl, WebviewWindowBuilder, Wry};

/// The blank page a pane is moved into (app/public/popout.html).
const PAGE: &str = "/popout.html";
/// The start of every pop-out window's label.
const PREFIX: &str = "popout-";

/// The label of the window for the pop-out the page calls `id`, if that is a name we would give one.
pub fn label(id: &str) -> Option<String> {
    let valid = !id.is_empty() && id.len() <= 32 && id.bytes().all(|byte| byte.is_ascii_alphanumeric());
    valid.then(|| format!("{PREFIX}{id}"))
}

/// Pop-outs the page let go of before their window was made. Its `window.open` returns at once, and the window
/// is made later, from the event loop: a pane can go back into the main window in between (the page reloads, the
/// workspace makes way for another build). Such a window is refused, or closed as soon as it is made.
#[derive(Default)]
pub struct Abandoned(Mutex<HashSet<String>>);

impl Abandoned {
    /// More than this many is ids that never got a window: the page closed one twice. They are forgotten.
    const LIMIT: usize = 64;

    fn ids(&self) -> MutexGuard<'_, HashSet<String>> {
        self.0.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn note(ids: &mut HashSet<String>, id: &str) {
        if ids.len() >= Self::LIMIT {
            ids.clear();
        }
        ids.insert(id.to_string());
    }

    /// Whether the page let go of this pop-out; it is forgotten either way.
    fn take(&self, id: &str) -> bool {
        self.ids().remove(id)
    }
}

// The page closes one pop-out and opens another at once when a pane moves, or when the workspace is made again.
// Tauri (2.13) holds a lock while it makes a web view, and making one runs a message loop of its own while
// WebView2 sets up; a closed window's web view is let go, under that same lock, when the window is gone. If
// that happens inside the loop, the main thread waits for itself and the app hangs. So a pop-out's close waits
// while a window is being made, and a window is only made once the pop-outs that were closing are gone. All of
// it happens on the main thread, which is where these live.
thread_local! {
    /// How many pop-out windows are being made right now: more than one when making one let another start.
    static MAKING: Cell<u32> = const { Cell::new(0) };
    /// The labels of the pop-outs whose close waits for that.
    static PUT_OFF: RefCell<Vec<String>> = const { RefCell::new(Vec::new()) };
    /// The pop-outs whose close went ahead and whose window isn't gone yet.
    static CLOSING: RefCell<HashSet<String>> = RefCell::new(HashSet::new());
}

/// For the app's window events, when a window is asked to close: whether that has to wait (it is asked again
/// later). When it goes ahead, a pop-out is counted as closing until `gone`.
pub fn put_off_close(label: &str) -> bool {
    if !label.starts_with(PREFIX) {
        return false;
    }
    if MAKING.get() > 0 {
        PUT_OFF.with_borrow_mut(|labels| labels.push(label.to_string()));
        return true;
    }
    CLOSING.with_borrow_mut(|labels| labels.insert(label.to_string()));
    false
}

/// For the app's window events: a window is gone, with its web view.
pub fn gone(label: &str) {
    CLOSING.with_borrow_mut(|labels| labels.remove(label));
}

/// Lets the pop-outs that are closing finish before another window is made, running the main thread's messages
/// meanwhile, as making a window does itself. Gives up after two seconds.
#[cfg(windows)]
fn let_closing_finish() {
    use std::time::{Duration, Instant};
    use windows_sys::Win32::UI::WindowsAndMessaging::{DispatchMessageW, MsgWaitForMultipleObjects, PeekMessageW, PostQuitMessage, TranslateMessage, MSG, PM_REMOVE, QS_ALLINPUT, WM_QUIT};

    let deadline = Instant::now() + Duration::from_secs(2);
    while CLOSING.with_borrow(|labels| !labels.is_empty()) {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            eprintln!("pob-app: a pop-out window didn't close in time; opening the next one anyway");
            return;
        }
        // SAFETY: Win32 calls on this thread's own message queue, with a message that lives on the stack
        unsafe {
            let mut message: MSG = std::mem::zeroed();
            if PeekMessageW(&mut message, std::ptr::null_mut(), 0, 0, PM_REMOVE) != 0 {
                if message.message == WM_QUIT {
                    // For the app's own loop, which ends on it
                    PostQuitMessage(message.wParam as i32);
                    return;
                }
                TranslateMessage(&message);
                DispatchMessageW(&message);
            } else {
                MsgWaitForMultipleObjects(0, std::ptr::null(), 0, left.as_millis().min(50) as u32, QS_ALLINPUT);
            }
        }
    }
}

#[cfg(not(windows))]
fn let_closing_finish() {}

/// Counts a window being made while it lives; the last one to finish asks again for the closes that waited.
struct Making<'a>(&'a AppHandle);

impl<'a> Making<'a> {
    fn start(app: &'a AppHandle) -> Self {
        MAKING.set(MAKING.get() + 1);
        Making(app)
    }
}

impl Drop for Making<'_> {
    fn drop(&mut self) {
        MAKING.set(MAKING.get() - 1);
        if MAKING.get() > 0 {
            return;
        }
        for label in PUT_OFF.take() {
            if let Some(window) = self.0.get_webview_window(&label) {
                let _ = window.close();
            }
        }
    }
}

/// Whether the address is on the site the app's own page comes from.
fn own_site(url: &Url, dev: Option<&Url>) -> bool {
    match dev {
        // `tauri dev`: the page comes from the dev server
        Some(dev) => url.scheme() == dev.scheme() && url.host_str() == dev.host_str() && url.port_or_known_default() == dev.port_or_known_default(),
        // Built: Tauri serves the page itself, as http://tauri.localhost on Windows and tauri://localhost elsewhere
        None => matches!((url.scheme(), url.host_str()), ("http" | "https", Some("tauri.localhost")) | ("tauri", Some("localhost"))),
    }
}

/// The id of the pop-out an address asks for; `None` for anything but our own blank page.
fn requested(url: &Url, dev: Option<&Url>) -> Option<String> {
    if !own_site(url, dev) || url.path() != PAGE {
        return None;
    }
    url.query_pairs().find(|(key, _)| key == "id").map(|(_, id)| id.into_owned())
}

/// Answers `window.open` from the main window: a window of our own for a pop-out, a refusal for anything else.
pub fn handler(app: AppHandle) -> impl Fn(Url, NewWindowFeatures) -> NewWindowResponse<Wry> + Send + 'static {
    let dev = if tauri::is_dev() { app.config().build.dev_url.clone() } else { None };
    move |url, features| {
        let Some((id, label)) = requested(&url, dev.as_ref()).and_then(|id| label(&id).map(|label| (id, label))) else {
            return NewWindowResponse::Deny;
        };
        let abandoned = app.state::<Abandoned>();
        if abandoned.take(&id) || app.get_webview_window(&label).is_some() {
            return NewWindowResponse::Deny;
        }
        let_closing_finish();
        // While other messages ran, the page may have let go of this one too
        if abandoned.take(&id) {
            return NewWindowResponse::Deny;
        }
        let making = Making::start(&app);
        let built = WebviewWindowBuilder::new(&app, label.clone(), WebviewUrl::External("about:blank".parse().expect("a valid address")))
            // Size, position and, on Windows, the web view environment of the window that asked: without
            // them the page couldn't reach into the new window
            .window_features(features)
            // Tauri's handler for dropped files swallows the drags that move tabs between windows
            .disable_drag_drop_handler()
            .title("Path of Building 2 (fork)")
            .min_inner_size(320.0, 240.0)
            .background_color(Color(9, 9, 10, 255))
            .on_document_title_changed(|window, title| {
                let _ = window.set_title(&title);
            })
            .build();
        // Let go of while it was being made: it is the page's to fill all the same, then it goes
        if built.is_ok() && abandoned.take(&id) {
            PUT_OFF.with_borrow_mut(|labels| labels.push(label));
        }
        drop(making);
        match built {
            Ok(window) => NewWindowResponse::Create { window },
            Err(error) => {
                eprintln!("pob-app: the pop-out window couldn't be opened: {error}");
                NewWindowResponse::Deny
            }
        }
    }
}

/// Closes a pop-out's window, or refuses it if it isn't made yet. The page's own `window.close()` only takes the
/// web view away and leaves the frame, so the page leaves the closing to this.
pub fn close(app: &AppHandle, id: &str) {
    let Some(label) = label(id) else { return };
    let abandoned = app.state::<Abandoned>();
    // Looked at and noted at once, so the handler sees either the window or the note
    let mut ids = abandoned.ids();
    match app.get_webview_window(&label) {
        Some(window) => {
            let _ = window.close();
        }
        None => Abandoned::note(&mut ids, id),
    }
}

/// Closes every pop-out: the page whose panes they hold is gone, because it is loading again or elsewhere.
pub fn close_all(app: &AppHandle) {
    app.state::<Abandoned>().ids().clear();
    for (label, window) in app.webview_windows() {
        if label.starts_with(PREFIX) {
            let _ = window.close();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn url(text: &str) -> Url {
        text.parse().unwrap()
    }

    #[test]
    fn a_popout_counts_as_closing_until_it_is_gone() {
        assert!(!put_off_close("main"));
        assert!(!put_off_close("popout-a1"));
        assert!(CLOSING.with_borrow(|labels| labels.contains("popout-a1") && labels.len() == 1));
        gone("popout-a1");
        assert!(CLOSING.with_borrow(|labels| labels.is_empty()));
    }

    #[test]
    fn a_close_waits_while_a_window_is_made() {
        MAKING.set(1);
        assert!(put_off_close("popout-b2"));
        assert!(!put_off_close("main"));
        MAKING.set(0);
        assert_eq!(PUT_OFF.take(), vec!["popout-b2".to_string()]);
        assert!(CLOSING.with_borrow(|labels| labels.is_empty()));
    }

    #[test]
    fn an_abandoned_popout_is_refused_once() {
        let abandoned = Abandoned::default();
        Abandoned::note(&mut abandoned.ids(), "k3");
        assert!(abandoned.take("k3"));
        assert!(!abandoned.take("k3"));
        assert!(!abandoned.take("other"));
    }

    #[test]
    fn abandoned_ids_are_forgotten_past_the_limit() {
        let abandoned = Abandoned::default();
        for n in 0..Abandoned::LIMIT {
            Abandoned::note(&mut abandoned.ids(), &format!("old{n}"));
        }
        Abandoned::note(&mut abandoned.ids(), "new");
        assert_eq!(abandoned.ids().len(), 1);
        assert!(abandoned.take("new"));
    }

    #[test]
    fn labels_only_plain_ids() {
        assert_eq!(label("a1B2").as_deref(), Some("popout-a1B2"));
        assert_eq!(label(""), None);
        assert_eq!(label("main"), Some("popout-main".to_string()));
        assert_eq!(label("a-b"), None);
        assert_eq!(label("../x"), None);
        assert_eq!(label(&"a".repeat(33)), None);
    }

    #[test]
    fn dev_server_page_is_allowed() {
        let dev = url("http://localhost:1420/");
        assert_eq!(requested(&url("http://localhost:1420/popout.html?id=k3"), Some(&dev)).as_deref(), Some("k3"));
        // Another port, another host, another page, no id
        assert_eq!(requested(&url("http://localhost:1421/popout.html?id=k3"), Some(&dev)), None);
        assert_eq!(requested(&url("http://example.com/popout.html?id=k3"), Some(&dev)), None);
        assert_eq!(requested(&url("http://localhost:1420/index.html?id=k3"), Some(&dev)), None);
        assert_eq!(requested(&url("http://localhost:1420/popout.html"), Some(&dev)), None);
    }

    #[test]
    fn built_app_page_is_allowed() {
        assert_eq!(requested(&url("http://tauri.localhost/popout.html?id=k3"), None).as_deref(), Some("k3"));
        assert_eq!(requested(&url("tauri://localhost/popout.html?id=k3"), None).as_deref(), Some("k3"));
        // The dev server's address means nothing to a built app
        assert_eq!(requested(&url("http://localhost:1420/popout.html?id=k3"), None), None);
        assert_eq!(requested(&url("https://example.com/popout.html?id=k3"), None), None);
        assert_eq!(requested(&url("about:blank"), None), None);
    }
}
