//! Three savings for modest GPUs, each off unless its line is in the diagnostics file, so
//! that what each one gains can be measured apart:
//!
//! - `DS_TRIM_EFFECTS=1`: contact shadows, screen-space reflections, surface displacement and the
//!   wind simulation off, by the title's own console variables.
//! - `DS_TRIM_DISTANCE=1`: the shadow casters' meshes at their LOD 3, distant models faded out
//!   sooner, and the spot lights' shadows ended at a larger size on screen (`titlefix`).
//! - `DS_INDEX_CULLING=0`: the title's per-item index-buffer compaction off; the same picture.
//!
//! All are the Linux port's (pull request 12), which measured them on an AMD card: the first two
//! are its Low preset's, rows of its Graphics & Display list, the last its default there (1080p
//! lowest 50.5 to 53.0 fps). On NVIDIA cards the last gained in some places and lost in others.

use super::convar;

/// The model fade-out's start (the title's own is 35; a larger one fades out more models).
const FADE_START: f32 = 200.0;

/// The spot lights' shadows end at this many times the title's size on screen.
const SPOT_SCALE: f32 = 4.0;

fn on(name: &str) -> bool {
    std::env::var(name).ok().as_deref() == Some("1")
}

/// Sets the title's variables as the two switches ask (`super::apply`).
pub fn apply() {
    static SET: std::sync::OnceLock<(bool, bool)> = std::sync::OnceLock::new();
    let &(effects, distance) = SET.get_or_init(|| {
        let v = (on("DS_TRIM_EFFECTS"), on("DS_TRIM_DISTANCE"));
        if v.0 || v.1 {
            crate::info!("pc settings: trims: effects {}, distance {}", if v.0 { "off" } else { "the title's" }, if v.1 { "short" } else { "the title's" });
        }
        v
    });
    if std::env::var("DS_INDEX_CULLING").ok().as_deref() == Some("0") {
        convar::want("doIndexBufferCulling", Some(0));
    }
    if effects {
        convar::want("r_contactShadowsEnabled", Some(0));
        convar::want("r_ssrMaxIterations", Some(0));
        convar::want("r_virtualGeometryDisplacement_Enable", Some(0));
        convar::want("r_windSimEnable", Some(0));
    }
    if distance {
        // (The shadows' LOD alone: a forced view LOD broke models whose LODs are not simplified
        // copies, the Dragon God's among them, says the Linux port. LOD 3 at most: 4 replaced
        // floors with coarser ones.)
        convar::want("r_forceShadowLOD", Some(3));
        convar::want("r_ModelFadeOutOverrideEnable", Some(1));
        convar::want("r_ModelFadeOutStartOverride", Some(convar::float(FADE_START)));
        crate::titlefix::set_spot_shadow_scale(SPOT_SCALE);
    }
}
