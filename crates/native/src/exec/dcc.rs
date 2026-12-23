//! `DS_NATIVE_DCC=1`: the GPU's colour images made with the list of the formats their views take
//! (`VkImageFormatListCreateInfo`), instead of any format of their size. AMD's drivers for cards
//! before RDNA 3 keep a MUTABLE_FORMAT image without a list uncompressed (PAL's
//! `ComputeDccFormatEncoding`: `AllCompatibleFormats` is `Incompatible`), and with one whose
//! formats share channels, number class (float or not) and order may compress it (DCC): less
//! memory traffic for the same texels. Off by default: not measured.
//!
//! A view of a format outside its image's list is not valid. The runtime asks `NImage::takes`
//! before a view, and makes the image again without a list, its content copied, where the answer
//! is no (`Images::take_format`); `opened` then keeps later images of that description without one.

use super::ImageDesc;
use ash::vk;
use std::collections::HashSet;
use std::sync::{Mutex, OnceLock};

/// Smaller images stay as they are: little traffic to save.
const MIN_TEXELS: u64 = 128 * 128;

pub fn dcc_on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    // (Not with `DS_NATIVE_LANES=1`: an image made again is copied on one lane alone.)
    let is1 = |n: &str| std::env::var(n).ok().as_deref() == Some("1");
    *ON.get_or_init(|| is1("DS_NATIVE_DCC") && !is1("DS_NATIVE_LANES"))
}

/// The formats views of an image of `f` may take with the image still compressed: those of its
/// channels, order and number class. None for a format left without a list (block-compressed,
/// depth, under 32 bits a texel: the driver compresses none of those as colour by default).
pub fn dcc_formats(f: vk::Format) -> Option<&'static [vk::Format]> {
    use vk::Format as F;
    // (Each family unsigned only: with a signed format in the list the driver gives up part of
    // the compression, the constant encoding.)
    const FAMILIES: &[&[vk::Format]] = &[
        &[F::R8G8B8A8_UNORM, F::R8G8B8A8_SRGB, F::R8G8B8A8_UINT],
        &[F::B8G8R8A8_UNORM, F::B8G8R8A8_SRGB],
        &[F::A2B10G10R10_UNORM_PACK32, F::A2B10G10R10_UINT_PACK32],
        &[F::B10G11R11_UFLOAT_PACK32],
        &[F::R16G16_UNORM, F::R16G16_UINT],
        &[F::R16G16_SFLOAT],
        &[F::R16G16B16A16_UNORM, F::R16G16B16A16_UINT],
        &[F::R16G16B16A16_SFLOAT],
        &[F::R32_SFLOAT],
        &[F::R32_UINT],
        &[F::R32G32_SFLOAT],
        &[F::R32G32_UINT],
        &[F::R32G32B32A32_SFLOAT],
        &[F::R32G32B32A32_UINT],
    ];
    FAMILIES.iter().copied().find(|v| v.contains(&f))
}

static OPENED: Mutex<Option<HashSet<ImageDesc>>> = Mutex::new(None);

/// Images of this description are made without a list from now on.
pub fn open(d: &ImageDesc) {
    OPENED.lock().unwrap_or_else(|e| e.into_inner()).get_or_insert_with(HashSet::new).insert(*d);
}

fn opened(d: &ImageDesc) -> bool {
    OPENED.lock().unwrap_or_else(|e| e.into_inner()).as_ref().is_some_and(|s| s.contains(d))
}

/// The list an image of `d` the GPU writes is made with; None: made without one.
pub fn list_for(d: &ImageDesc) -> Option<&'static [vk::Format]> {
    if !dcc_on() || d.width as u64 * (d.height as u64) < MIN_TEXELS || opened(d) {
        return None;
    }
    dcc_formats(d.format)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn families_hold_one_number_class() {
        use vk::Format as F;
        assert_eq!(dcc_formats(F::R8G8B8A8_SRGB), dcc_formats(F::R8G8B8A8_UNORM));
        // (A float and an integer format of one size never share a list: the driver compresses
        // no such image.)
        assert!(!dcc_formats(F::R32_SFLOAT).unwrap().contains(&F::R32_UINT));
        assert!(!dcc_formats(F::R16G16B16A16_SFLOAT).unwrap().contains(&F::R16G16B16A16_UNORM));
        assert_eq!(dcc_formats(F::BC7_UNORM_BLOCK), None);
        assert_eq!(dcc_formats(F::D32_SFLOAT), None);
        assert_eq!(dcc_formats(F::R8_UNORM), None);
    }

    #[test]
    fn an_opened_description_stays_open() {
        let d = ImageDesc { format: vk::Format::R32_SFLOAT, width: 777, height: 333, layers: 1, levels: 1, ty3d: false, cube: false };
        assert!(!opened(&d));
        open(&d);
        assert!(opened(&d));
        assert!(!opened(&ImageDesc { width: 778, ..d }));
    }
}
