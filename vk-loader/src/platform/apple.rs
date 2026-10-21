use core::ffi::{c_char, c_void};
use std::os::unix::ffi::OsStringExt as _;

type CFBundleRef = *const c_void;
type CFTypeRef = *const c_void;
type CFURLRef = *const c_void;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFBundleGetMainBundle() -> CFBundleRef;
    fn CFBundleCopyResourcesDirectoryURL(bundle: CFBundleRef) -> CFURLRef;
    fn CFRelease(value: CFTypeRef);
    fn CFURLGetFileSystemRepresentation(
        url: CFURLRef,
        resolve_against_base: u8,
        buffer: *mut c_char,
        max_buffer_length: isize,
    ) -> u8;
}

pub(super) fn resource_directory() -> Option<std::path::PathBuf> {
    // Upstream starts at MAXPATHLEN and retries with progressively larger
    // storage. Keep the same bounded retry contract without putting the
    // scratch buffer on a Vulkan entry point's stack.
    let bundle = unsafe { CFBundleGetMainBundle() };
    if bundle.is_null() {
        return None;
    }
    let url = unsafe { CFBundleCopyResourcesDirectoryURL(bundle) };
    if url.is_null() {
        return None;
    }

    let result = (|| -> Result<_, vk::VkResult> {
        let mut bytes = Vec::<u8>::new();
        for attempt in 0..4 {
            let capacity = 1024_usize << attempt;
            bytes.clear();
            // Length stays zero until success, so this reserves the full
            // next extent while retaining storage from earlier attempts.
            bytes
                .try_reserve_exact(capacity)
                .map_err(|_| vk::VkResult::ERROR_OUT_OF_HOST_MEMORY)?;
            // Upstream clears the scratch buffer before querying the bundle.
            // This also bounds the scan when an interposed query omits a NUL.
            bytes.resize(capacity, 0);
            // SAFETY: `bytes` provides `capacity` writable bytes. Core
            // Foundation writes a NUL-terminated file-system representation
            // on success and does not retain the buffer.
            let success = unsafe {
                CFURLGetFileSystemRepresentation(
                    url,
                    1,
                    bytes.as_mut_ptr().cast(),
                    capacity as isize,
                )
            };
            if success == 0 {
                continue;
            }
            let Some(length) = bytes.iter().position(|byte| *byte == 0) else {
                continue;
            };
            bytes.truncate(length);
            return Ok(Some(std::path::PathBuf::from(
                std::ffi::OsString::from_vec(bytes),
            )));
        }
        Ok(None)
    })();

    // SAFETY: The Copy function returned an owned Core Foundation object.
    unsafe { CFRelease(url) };
    result.unwrap_or_else(|_| {
        crate::pending::mark_json_allocation_failed();
        None
    })
}
