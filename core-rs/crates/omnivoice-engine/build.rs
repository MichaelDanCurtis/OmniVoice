fn main() {
    #[cfg(target_os = "macos")]
    {
        // ort-sys's CoreML static archive references `___isPlatformVersionAtLeast`, which
        // lives in Apple's clang runtime (`libclang_rt.osx.a`). With release LTO enabled,
        // rustc does not always pull in clang_rt.osx automatically, so link it explicitly.
        if let Ok(output) = std::process::Command::new("xcrun")
            .args(["clang", "--print-resource-dir"])
            .output()
        {
            if output.status.success() {
                let resource_dir = String::from_utf8_lossy(&output.stdout).trim().to_string();
                if !resource_dir.is_empty() {
                    println!("cargo:rustc-link-search=native={resource_dir}/lib/darwin");
                    println!("cargo:rustc-link-lib=static=clang_rt.osx");
                }
            }
        }
    }
}
