//! Veci jen pro Windows: okno programu a hlidani, aby po padu nezustal viset server.
#[cfg(not(windows))]
pub fn guard(_: &tokio::process::Child) {}

/// Server i databaze konci spolu s programem, i kdyz spadne.
#[cfg(windows)]
pub fn guard(c: &tokio::process::Child) {
    use std::sync::OnceLock;
    use windows_sys::Win32::System::JobObjects::*;
    static JOB: OnceLock<usize> = OnceLock::new();
    unsafe {
        let job = *JOB.get_or_init(|| {
            let j = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            let mut i: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            i.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(j, JobObjectExtendedLimitInformation, &i as *const _ as *const _, std::mem::size_of_val(&i) as u32);
            j as usize
        });
        if let Some(h) = c.raw_handle() { AssignProcessToJobObject(job as _, h as _); }
    }
}

#[cfg(windows)]
pub fn window(rt: tokio::runtime::Runtime) {
    use tao::{dpi::LogicalSize, event::{Event, WindowEvent}, event_loop::{ControlFlow, EventLoopBuilder}, platform::windows::WindowBuilderExtWindows, window::{Icon, ResizeDirection, UserAttentionType, WindowBuilder}};
    use wry::{WebContext, WebViewBuilder};

    let el = EventLoopBuilder::<String>::with_user_event().build();
    let proxy = std::sync::Mutex::new(el.create_proxy());
    let booted = rt.block_on(crate::boot(Box::new(move |e| { let _ = proxy.lock().unwrap().send_event(e.into()); })));
    let (app, home) = match booted { Ok(x) => x, Err(_) => return };

    let icon = { let png = include_bytes!("../web/icon.rgba"); Icon::from_rgba(png.to_vec(), 64, 64).ok() };
    let win = WindowBuilder::new().with_title("Axis Host").with_inner_size(LogicalSize::new(1320.0, 840.0)).with_min_inner_size(LogicalSize::new(960.0, 620.0))
        .with_decorations(false).with_undecorated_shadow(true).with_window_icon(icon).with_visible(false).with_background_color((11, 11, 11, 255)).build(&el).unwrap();
    // na malem monitoru se okno zmensi
    if let Some(m) = win.current_monitor() {
        let (a, b) = (m.size(), win.outer_size());
        let (w, h) = (b.width.min(a.width * 94 / 100), b.height.min(a.height * 88 / 100));
        if (w, h) != (b.width, b.height) { win.set_inner_size(tao::dpi::PhysicalSize::new(w, h)); }
    }
    if let Some(m) = win.current_monitor() { let (a, b) = (m.size(), win.outer_size()); win.set_outer_position(tao::dpi::PhysicalPosition::new(m.position().x + (a.width.saturating_sub(b.width) / 2) as i32, m.position().y + (a.height.saturating_sub(b.height) / 2) as i32)); }
    let start = home.clone();
    let home = home.trim_end_matches("panel").to_string();
    let (p, a, h) = (el.create_proxy(), app.clone(), home.clone());
    let mut ctx = WebContext::new(Some(app.dir.join("webview")));
    let view = WebViewBuilder::new_with_web_context(&mut ctx).with_url(&start).with_background_color((11, 11, 11, 255)).with_devtools(false)
        .with_initialization_script(include_str!("../web/window.js"))
        .with_ipc_handler(move |r| { let _ = p.send_event(r.body().clone()); })
        // okno ukazuje jen Axis Host, tady nebo u kamarada
        .with_navigation_handler(move |u| u.starts_with(&h) || u.starts_with("about:") || u.starts_with("blob:") || a.client.lock().unwrap().as_ref().is_some_and(|c| u.starts_with(&c.url)))
        .with_new_window_req_handler(|_, _| wry::NewWindowResponse::Deny)
        .build(&win);
    let view = match view { Ok(v) => { win.set_visible(true); Some(v) } Err(_) => { let _ = open::that_detached(&home); None } };

    let handle = rt.handle().clone();
    let mut rt = Some(rt);
    el.run(move |ev, _, flow| {
        *flow = ControlFlow::Wait;
        let mut msg = match ev {
            Event::UserEvent(m) => m,
            Event::WindowEvent { event: WindowEvent::CloseRequested, .. } => "close".into(),
            _ => return,
        };
        if msg == "close" {
            if app.host.is_running() || app.setup.lock().unwrap().running {
                if let Some(v) = &view { let _ = v.evaluate_script("(window.axisClose||(()=>{if(confirm('Server běží. Vypnout ho a zavřít Axis Host?'))window.ipc.postMessage('quit')}))()"); return }
            }
            msg = "quit".into();
        }
        match msg.as_str() {
            "min" => win.set_minimized(true),
            "max" => win.set_maximized(!win.is_maximized()),
            "drag" => { let _ = win.drag_window(); }
            "focus" => { win.set_minimized(false); win.set_visible(view.is_some()); win.set_focus(); }
            "attention" => if !win.is_focused() { win.request_user_attention(Some(UserAttentionType::Informational)); },
            "home" => {
                let a = app.clone();
                handle.spawn(async move { let c = a.client.lock().unwrap().take(); if let Some(c) = c { c.close().await; } });
                if let Some(v) = &view { let _ = v.load_url(&home); }
            }
            "play" => { let _ = open::that_detached(app.game_url()); }
            "quit" | "update" => {
                win.set_visible(false);
                // pri zavreni se pripravena aktualizace vymeni taky, jen se nic znovu neotevira
                if let Some(rt) = rt.take() { rt.block_on(app.shutdown()); let _ = crate::update::apply(&app, msg == "update"); std::process::exit(0); }
            }
            m if m.starts_with("copy:") && m.len() < 500_000 => { let _ = arboard::Clipboard::new().and_then(|mut c| c.set_text(m[5..].to_string())); }
            m => if let Some(d) = m.strip_prefix("size:") {
                let d = match d { "n" => ResizeDirection::North, "s" => ResizeDirection::South, "e" => ResizeDirection::East, "w" => ResizeDirection::West, "ne" => ResizeDirection::NorthEast, "nw" => ResizeDirection::NorthWest, "se" => ResizeDirection::SouthEast, _ => ResizeDirection::SouthWest };
                let _ = win.drag_resize_window(d);
            }
        }
    });
}
