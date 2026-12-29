// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Tells whether Mission Control, Exposé or Stage Manager's overview is up,
//! which the island asks several times a second.
//!
//! `CGWindowListCopyWindowInfo` describes every window on screen each time.
//! Listing only their numbers costs a fraction of that, and a window never
//! changes owner, so a description is needed only for windows not seen in the
//! last list and for the few the Dock and the window manager own.

use std::ffi::c_void;
use std::ptr;
use std::sync::Mutex;

type CFRef = *const c_void;

const ON_SCREEN_ONLY: u32 = 1;
const NUMBER_SINT64: isize = 4;
const UTF8: u32 = 0x0800_0100;
/// The Dock's overview, and the window manager's full-screen backdrop.
const DOCK_LAYER: i64 = 18;
const MANAGER_LAYER: i64 = 19;

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct Rect {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(cf: CFRef);
    fn CFArrayCreate(allocator: CFRef, values: *const CFRef, count: isize, callbacks: CFRef) -> CFRef;
    fn CFArrayGetCount(array: CFRef) -> isize;
    fn CFArrayGetValueAtIndex(array: CFRef, index: isize) -> CFRef;
    fn CFDictionaryGetValue(dictionary: CFRef, key: CFRef) -> CFRef;
    fn CFNumberGetValue(number: CFRef, kind: isize, value: *mut c_void) -> u8;
    fn CFStringGetCString(string: CFRef, buffer: *mut u8, size: isize, encoding: u32) -> u8;
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    static kCGWindowOwnerName: CFRef;
    static kCGWindowLayer: CFRef;
    static kCGWindowBounds: CFRef;
    static kCGWindowNumber: CFRef;
    fn CGWindowListCreate(option: u32, relative_to: u32) -> CFRef;
    fn CGWindowListCreateDescriptionFromArray(windows: CFRef) -> CFRef;
    fn CGRectMakeWithDictionaryRepresentation(dictionary: CFRef, rect: *mut Rect) -> u8;
}

/// Releases what a Create or Copy function returned.
struct Owned(CFRef);

impl Owned {
    fn new(reference: CFRef) -> Option<Owned> {
        (!reference.is_null()).then_some(Owned(reference))
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.0) }
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Owner {
    Dock,
    Manager,
    Other,
}

#[derive(Clone, Copy)]
struct Window {
    number: u32,
    owner: Owner,
    layer: i64,
    bounds: Rect,
}

impl Window {
    fn shows_overview(&self, width: f64, height: f64) -> bool {
        match self.owner {
            Owner::Dock => self.layer == DOCK_LAYER,
            Owner::Manager => {
                self.layer == MANAGER_LAYER && self.bounds.width >= width - 1.0 && self.bounds.height >= height - 1.0
            }
            Owner::Other => false,
        }
    }
}

unsafe fn integer(dictionary: CFRef, key: CFRef) -> Option<i64> {
    let number = CFDictionaryGetValue(dictionary, key);
    let mut value = 0i64;
    (!number.is_null() && CFNumberGetValue(number, NUMBER_SINT64, &mut value as *mut i64 as *mut c_void) != 0).then_some(value)
}

unsafe fn describe(numbers: &[u32]) -> Vec<Window> {
    if numbers.is_empty() {
        return Vec::new();
    }
    // The list holds the numbers themselves in place of pointers.
    let values: Vec<CFRef> = numbers.iter().map(|n| *n as usize as CFRef).collect();
    let Some(list) = Owned::new(CFArrayCreate(ptr::null(), values.as_ptr(), values.len() as isize, ptr::null())) else {
        return Vec::new();
    };
    let Some(details) = Owned::new(CGWindowListCreateDescriptionFromArray(list.0)) else { return Vec::new() };
    (0..CFArrayGetCount(details.0))
        .filter_map(|index| {
            let window = CFArrayGetValueAtIndex(details.0, index);
            let number = integer(window, kCGWindowNumber)? as u32;
            let name = CFDictionaryGetValue(window, kCGWindowOwnerName);
            let mut text = [0u8; 32];
            let read = !name.is_null() && CFStringGetCString(name, text.as_mut_ptr(), text.len() as isize, UTF8) != 0;
            let owner = match text.split(|b| *b == 0).next() {
                Some(b"Dock") if read => Owner::Dock,
                Some(b"WindowManager") if read => Owner::Manager,
                _ => Owner::Other,
            };
            let mut bounds = Rect::default();
            let frame = CFDictionaryGetValue(window, kCGWindowBounds);
            if !frame.is_null() {
                CGRectMakeWithDictionaryRepresentation(frame, &mut bounds);
            }
            Some(Window { number, owner, layer: integer(window, kCGWindowLayer).unwrap_or(0), bounds })
        })
        .collect()
}

/// Windows of the last list that belong to neither, in ascending order.
static UNRELATED: Mutex<Vec<u32>> = Mutex::new(Vec::new());

unsafe fn overview_visible(width: f64, height: f64) -> Option<bool> {
    let list = Owned::new(CGWindowListCreate(ON_SCREEN_ONLY, 0))?;
    let mut numbers: Vec<u32> =
        (0..CFArrayGetCount(list.0)).map(|index| CFArrayGetValueAtIndex(list.0, index) as usize as u32).collect();
    numbers.sort_unstable();
    let mut unrelated = UNRELATED.lock().ok()?;
    let (mut known, asked): (Vec<u32>, Vec<u32>) =
        numbers.into_iter().partition(|number| unrelated.binary_search(number).is_ok());
    let windows = describe(&asked);
    known.extend(windows.iter().filter(|w| w.owner == Owner::Other).map(|w| w.number));
    known.sort_unstable();
    *unrelated = known;
    Some(windows.iter().any(|window| window.shows_overview(width, height)))
}

/// Whether an overview covers a display of `width` by `height` points; 0 when
/// the windows cannot be listed.
#[no_mangle]
pub extern "C" fn vrs_overview_visible(width: f64, height: f64) -> u8 {
    unsafe { overview_visible(width, height) }.unwrap_or(false).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn window(owner: Owner, layer: i64, width: f64) -> Window {
        Window { number: 1, owner, layer, bounds: Rect { x: 0.0, y: 0.0, width, height: 900.0 } }
    }

    #[test]
    fn knows_an_overview_from_ordinary_windows() {
        let shows = |w: Window| w.shows_overview(1440.0, 900.0);
        assert!(shows(window(Owner::Dock, 18, 10.0)));
        assert!(!shows(window(Owner::Dock, 20, 1440.0)));
        assert!(shows(window(Owner::Manager, 19, 1439.0)));
        assert!(!shows(window(Owner::Manager, 19, 1438.0)));
        assert!(!shows(window(Owner::Other, 18, 1440.0)));
    }

    /// The remembered windows must never hide one that matters: after any
    /// number of calls the answer equals a fresh description of everything.
    #[test]
    fn remembering_windows_changes_nothing() {
        for _ in 0..3 {
            let answer = vrs_overview_visible(1440.0, 900.0) == 1;
            unsafe {
                let Some(list) = Owned::new(CGWindowListCreate(ON_SCREEN_ONLY, 0)) else { return };
                let all: Vec<u32> = (0..CFArrayGetCount(list.0))
                    .map(|index| CFArrayGetValueAtIndex(list.0, index) as usize as u32)
                    .collect();
                let windows = describe(&all);
                assert_eq!(answer, windows.iter().any(|w| w.shows_overview(1440.0, 900.0)));
                let unrelated = UNRELATED.lock().unwrap();
                assert!(windows.iter().filter(|w| w.owner != Owner::Other).all(|w| !unrelated.contains(&w.number)));
            }
        }
    }
}
