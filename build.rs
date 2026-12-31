fn main() {
    println!("cargo:rerun-if-changed=web");
    println!("cargo:rerun-if-changed=template");
    #[cfg(windows)]
    {
        let mut r = winresource::WindowsResource::new();
        r.set_icon("assets/axis.ico");
        r.set("ProductName", "Axis Host");
        r.set("FileDescription", "Axis Host");
        r.compile().unwrap();
    }
}
