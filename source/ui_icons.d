module ui_icons;

import dew.display_list : ColorRgba;
import dew.icon;

/// Video camera / clapper mark for League Recorder brand header & empty state.
static immutable IconGlyph iconVideoCamera = IconGlyph("video-camera", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.rect(3f, 6f, 13f, 12f, 2.2f),
        IconPrim.moveTo(16f, 10f),
        IconPrim.lineTo(21f, 7.2f),
        IconPrim.lineTo(21f, 16.8f),
        IconPrim.lineTo(16f, 14f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(6.8f, 10.2f, 1.4f),
    ]),
]);

/// 2x2 Grid view toggle icon.
static immutable IconGlyph iconGrid = IconGlyph("grid-view", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(3.5f, 3.5f, 7f, 7f, 1.5f),
        IconPrim.rect(13.5f, 3.5f, 7f, 7f, 1.5f),
        IconPrim.rect(3.5f, 13.5f, 7f, 7f, 1.5f),
        IconPrim.rect(13.5f, 13.5f, 7f, 7f, 1.5f),
    ]),
]);

/// List view toggle icon.
static immutable IconGlyph iconList = IconGlyph("list-view", 24f, [
    IconLayer(IconColorSlot.fg, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(4.5f, 6.5f, 1.3f),
        IconPrim.circle(4.5f, 12f, 1.3f),
        IconPrim.circle(4.5f, 17.5f, 1.3f),
    ]),
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.line(8.5f, 6.5f, 20.5f, 6.5f),
        IconPrim.line(8.5f, 12f, 20.5f, 12f),
        IconPrim.line(8.5f, 17.5f, 20.5f, 17.5f),
    ]),
]);

/// Play triangle icon for recording cards.
static immutable IconGlyph iconPlay = IconGlyph("play", 24f, [
    IconLayer(IconColorSlot.fg, true, 0f, true, ColorRgba.init, [
        IconPrim.moveTo(7f, 5f),
        IconPrim.lineTo(19f, 12f),
        IconPrim.lineTo(7f, 19f),
        IconPrim.close(),
    ]),
]);

/// Trash / delete icon for recording cards.
static immutable IconGlyph iconTrash = IconGlyph("trash", 24f, [
    IconLayer(IconColorSlot.danger, false, 1.75f, true, ColorRgba.init, [
        IconPrim.line(4.5f, 6.5f, 19.5f, 6.5f),
        IconPrim.moveTo(9f, 6.5f),
        IconPrim.lineTo(9.8f, 4f),
        IconPrim.lineTo(14.2f, 4f),
        IconPrim.lineTo(15f, 6.5f),
        IconPrim.moveTo(6.5f, 6.5f),
        IconPrim.lineTo(7.5f, 20f),
        IconPrim.lineTo(16.5f, 20f),
        IconPrim.lineTo(17.5f, 6.5f),
        IconPrim.line(10.2f, 10.2f, 10.2f, 16.5f),
        IconPrim.line(13.8f, 10.2f, 13.8f, 16.5f),
    ]),
]);

/// Filled semantic status dots for the top-bar status composite control.
static immutable IconGlyph iconDotSuccess = IconGlyph("dot-success", 24f, [
    IconLayer(IconColorSlot.success, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 7f),
    ]),
]);

static immutable IconGlyph iconDotWarning = IconGlyph("dot-warning", 24f, [
    IconLayer(IconColorSlot.warning, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 7f),
    ]),
]);

static immutable IconGlyph iconDotDanger = IconGlyph("dot-danger", 24f, [
    IconLayer(IconColorSlot.danger, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 7f),
    ]),
]);

static immutable IconGlyph iconDotMuted = IconGlyph("dot-muted", 24f, [
    IconLayer(IconColorSlot.muted, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 7f),
    ]),
]);
