//! What only macOS has: notifications, the menu bar item and opening at login.

use std::sync::Mutex;

/// What was pressed outside the window, for the window to act on.
#[derive(Clone, Debug)]
pub enum Press {
    Open(String),
    /// The menu bar icon was pressed: its left edge and width, in pixels.
    Panel(f64, f64),
}

static PRESSED: Mutex<Vec<Press>> = Mutex::new(Vec::new());

pub fn pressed() -> Vec<Press> {
    std::mem::take(&mut PRESSED.lock().unwrap())
}

pub fn press(press: Press) {
    PRESSED.lock().unwrap().push(press);
}

/// Notifications belong to an app bundle; a bare binary from `cargo run` has none.
fn bundled() -> bool {
    std::env::current_exe().is_ok_and(|p| p.to_string_lossy().contains(".app/Contents/MacOS/"))
}

mod notifications {
    use super::{press, Press};
    use block2::{Block, RcBlock};
    use objc2::rc::Retained;
    use objc2::runtime::{Bool, ProtocolObject};
    use objc2::{define_class, msg_send, AnyThread};
    use objc2_foundation::{NSDictionary, NSError, NSObject, NSObjectProtocol, NSString};
    use objc2_user_notifications::*;

    define_class!(
        #[unsafe(super(NSObject))]
        #[name = "PRimeNotificationDelegate"]
        struct Delegate;

        unsafe impl NSObjectProtocol for Delegate {}

        unsafe impl UNUserNotificationCenterDelegate for Delegate {
            #[unsafe(method(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:))]
            fn clicked(
                &self,
                _: &UNUserNotificationCenter,
                response: &UNNotificationResponse,
                done: &Block<dyn Fn()>,
            ) {
                let info = response.notification().request().content().userInfo();
                let key = NSString::from_str("url");
                if let Some(url) = info
                    .objectForKey(&key)
                    .and_then(|v| v.downcast::<NSString>().ok())
                {
                    press(Press::Open(url.to_string()));
                }
                done.call(());
            }

            #[unsafe(method(userNotificationCenter:willPresentNotification:withCompletionHandler:))]
            fn presented(
                &self,
                _: &UNUserNotificationCenter,
                _: &UNNotification,
                done: &Block<dyn Fn(UNNotificationPresentationOptions)>,
            ) {
                done.call((UNNotificationPresentationOptions::Banner
                    | UNNotificationPresentationOptions::Sound,));
            }
        }
    );

    pub fn start() {
        let delegate: Retained<Delegate> = unsafe { msg_send![Delegate::alloc(), init] };
        let center = UNUserNotificationCenter::currentNotificationCenter();
        center.setDelegate(Some(ProtocolObject::from_ref(&*delegate)));
        // The centre keeps only a weak reference, and it is needed as long as the app runs.
        std::mem::forget(delegate);
        let answered = RcBlock::new(|_: Bool, _: *mut NSError| {});
        center.requestAuthorizationWithOptions_completionHandler(
            UNAuthorizationOptions::Alert | UNAuthorizationOptions::Sound,
            &answered,
        );
    }

    pub fn send(title: &str, subtitle: &str, body: &str, url: &str) {
        let content = UNMutableNotificationContent::new();
        content.setTitle(&NSString::from_str(title));
        content.setSubtitle(&NSString::from_str(subtitle));
        content.setBody(&NSString::from_str(body));
        let info =
            NSDictionary::from_slices(&[&*NSString::from_str("url")], &[&*NSString::from_str(url)]);
        // A dictionary of strings is a property list, which is what user info takes.
        let info: &NSDictionary = unsafe { &*(Retained::as_ptr(&info).cast()) };
        unsafe { content.setUserInfo(info) };
        let request = UNNotificationRequest::requestWithIdentifier_content_trigger(
            &NSString::from_str(subtitle),
            &content,
            None,
        );
        UNUserNotificationCenter::currentNotificationCenter()
            .addNotificationRequest_withCompletionHandler(&request, None);
    }
}

pub fn start_notifications() {
    if bundled() {
        notifications::start();
    }
}

pub fn notify(title: &str, subtitle: &str, body: &str, url: &str) {
    if bundled() {
        notifications::send(title, subtitle, body, url);
    }
}

pub struct MenuBar {
    icon: tray_icon::TrayIcon,
}

fn glyph() -> Option<tray_icon::Icon> {
    let image = image::load_from_memory(include_bytes!("../assets/menu-bar-glyph.png"))
        .ok()?
        .into_rgba8();
    let (width, height) = image.dimensions();
    tray_icon::Icon::from_rgba(image.into_raw(), width, height).ok()
}

impl MenuBar {
    /// Must be made on the main thread, after the app has started.
    pub fn new() -> Option<Self> {
        use tray_icon::{MouseButton, MouseButtonState, TrayIconEvent};
        TrayIconEvent::set_event_handler(Some(|event: TrayIconEvent| {
            if let TrayIconEvent::Click {
                rect,
                button_state: MouseButtonState::Down,
                button: MouseButton::Left | MouseButton::Right,
                ..
            } = event
            {
                press(Press::Panel(rect.position.x, f64::from(rect.size.width)));
            }
        }));
        let icon = tray_icon::TrayIconBuilder::new()
            .with_icon(glyph()?)
            .with_icon_as_template(true)
            .with_tooltip("PRimeRust")
            .build()
            .ok()?;
        Some(Self { icon })
    }

    /// The counts beside the icon.
    pub fn update(&self, title: &str) {
        self.icon.set_title(Some(title));
    }
}

/// Lets a window be shown while the app is hidden.
pub fn stays_when_hidden(window: &gpui_kit::Window) {
    use objc2::msg_send;
    use objc2::runtime::AnyObject;
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    let Ok(handle) = HasWindowHandle::window_handle(window) else {
        return;
    };
    let RawWindowHandle::AppKit(handle) = handle.as_raw() else {
        return;
    };
    // The handle is the window's view, which is on the main thread with us.
    unsafe {
        let view: &AnyObject = handle.ns_view.cast().as_ref();
        let native: *mut AnyObject = msg_send![view, window];
        if let Some(native) = native.as_ref() {
            let _: () = msg_send![native, setCanHide: false];
        }
    }
}

// Opening at login. macOS holds the answer, so it is read rather than remembered.

mod login {
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::{class, msg_send};
    use objc2_foundation::NSError;

    #[link(name = "ServiceManagement", kind = "framework")]
    extern "C" {}

    fn service() -> Retained<AnyObject> {
        unsafe { msg_send![class!(SMAppService), mainAppService] }
    }

    /// Registered, though macOS may still be waiting for the user to allow it.
    pub fn status() -> (bool, bool) {
        // SMAppServiceStatus: 1 is enabled, 2 requires approval.
        let status: isize = unsafe { msg_send![&*service(), status] };
        (status == 1 || status == 2, status == 2)
    }

    pub fn set(open: bool) -> Result<(), String> {
        let service = service();
        let result: Result<(), Retained<NSError>> = unsafe {
            if open {
                msg_send![&*service, registerAndReturnError: _]
            } else {
                msg_send![&*service, unregisterAndReturnError: _]
            }
        };
        result.map_err(|e| format!("macOS refused: {}", e.localizedDescription()))
    }
}

pub fn opens_at_login() -> bool {
    bundled() && login::status().0
}

/// What the Settings row says under its name.
pub fn login_note() -> &'static str {
    if bundled() && login::status().1 {
        "Waiting for you to allow PRimeRust in System Settings → General → Login Items."
    } else {
        "Starts PRimeRust, with its menu bar item, when you log in."
    }
}

pub fn set_open_at_login(open: bool) -> Result<(), String> {
    if !bundled() {
        return Err("Only the packaged app can open at login.".into());
    }
    login::set(open)
}
