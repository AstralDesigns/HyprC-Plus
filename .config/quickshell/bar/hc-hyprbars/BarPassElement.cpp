#include "BarPassElement.hpp"
#include <hyprland/src/render/OpenGL.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include "barDeco.hpp"

using namespace Render::GL;

CBarPassElement::CBarPassElement(const CBarPassElement::SBarData& data_) : data(data_) {
    ;
}

std::vector<UP<IPassElement>> CBarPassElement::draw(Render::CRenderContext& ctx) {
    data.deco->renderPass(ctx, ctx.m_data.pMonitor.lock(), data.a);
    return {};
}

bool CBarPassElement::needsLiveBlur(Render::CRenderContext&) {
    static auto PENABLEBLURGLOBAL = CConfigValue<Config::BOOL>("decoration:blur:enabled");

    CHyprColor  color = data.deco->m_bForcedBarColor.value_or(CHyprColor{static_cast<uint64_t>(g_pGlobalState->config.barColor->value())});
    // hc-hyprbars fork: must mirror renderPass(), which skips the window alpha when
    // bar_opaque is on. An opaque band has nothing to blur through, so asking for live
    // blur here would cost a pass and change nothing.
    if (!g_pGlobalState->config.barOpaque->value())
        color.a *= data.a;
    const bool SHOULDBLUR = g_pGlobalState->config.barBlur->value() && *PENABLEBLURGLOBAL && color.a < 1.F;

    return SHOULDBLUR;
}

std::optional<CBox> CBarPassElement::boundingBox(Render::CRenderContext& ctx) {
    // Temporary fix: expand the bar bb a bit, otherwise occlusion gets too aggressive.
    return data.deco->assignedBoxGlobal().translate(-ctx.m_data.pMonitor->m_position).expand(10);
}

// hc-hyprbars fork: keep this element in the render plan whatever the simplifier thinks.
//
// CRenderPass::simplify() discards an element whose per-frame elementDamage is covered by
// the opaqueRegion() of an element drawn after it, and with bar_part_of_window the window's
// own SurfacePassElement claims a region that reaches up into the band. A discarded band
// would show whatever is below the window in the shape of the damage -- which looks exactly
// like a "see-through header".
//
// Honest note: this was added as the fix for the reported header bleed and it was NOT the
// cause. The session running this code still bled, and the bleed survived a forced full
// repaint of the band, so the band was being drawn and then over-drawn. The real cause is
// config-side: a blurred background layer (layer-rule-21, namespace quickshell:desktop) is
// composited after the window decorations, so the desktop icons land on top of the header.
// See layer-rules.lua and gate I21. This override is kept because the hazard it guards is
// real and upstream's own boundingBox comment ("otherwise occlusion gets too aggressive")
// concedes the area is fragile; TransformedWindowPassElement and PreBlurElement opt out the
// same way. It costs the band one redundant draw.
bool CBarPassElement::disableSimplification(Render::CRenderContext&) {
    return true;
}

bool CBarPassElement::needsPrecomputeBlur(Render::CRenderContext&) {
    return false;
}
