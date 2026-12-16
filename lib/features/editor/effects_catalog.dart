import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../document/effects/effect_registry.dart';
import '../../document/model/effect.dart';
import '../../document/model/layer.dart';
import '../../l10n/app_localizations.dart';
import 'editor_scope.dart';
import 'panels/adjustment_editors.dart';
import 'panels/effect_panels.dart';
import 'panels/panel_common.dart';
import 'panels/tone_panels.dart';

/// Sections of the Layer effects page.
/// Photoshop's Filter menu sections, then layer styles and colour.
enum FxGroup {
  blur,
  sharpen,
  noise,
  distort,
  stylize,
  glitch,
  pixelate,
  other,
  style,
  color,
}

/// One entry of the Layer effects page.
class FxEntry {
  const FxEntry(this.key, this.group, this.icon, {this.panel, this.inner});

  /// The effect type it adds (or, for stroke / adjust / filters, a name).
  final String key;
  final FxGroup group;
  final IconData icon;

  /// The panel that edits it; null for pixel filters (edited by id).
  final ToolPanel? panel;

  /// Opens [panel] on its Inner tab (shadow, glow).
  final bool? inner;

  bool get isFilter => panel == null;
}

const fxCatalog = <FxEntry>[
  FxEntry('gaussianBlur', FxGroup.blur, Icons.blur_on_rounded),
  FxEntry('boxBlur', FxGroup.blur, Icons.crop_square_rounded),
  FxEntry('motionBlur', FxGroup.blur, Icons.fast_forward_rounded),
  FxEntry('radialBlur', FxGroup.blur, Icons.cyclone_rounded),
  FxEntry('tiltShift', FxGroup.blur, Icons.vertical_align_center_rounded),
  FxEntry('sharpen', FxGroup.sharpen, Icons.details_rounded),
  FxEntry('unsharpMask', FxGroup.sharpen, Icons.center_focus_strong_rounded),
  FxEntry('addNoise', FxGroup.noise, Icons.grain_rounded),
  FxEntry('filmGrain', FxGroup.noise, Icons.movie_filter_rounded),
  FxEntry('saltPepper', FxGroup.noise, Icons.scatter_plot_rounded),
  FxEntry('twirl', FxGroup.distort, Icons.cyclone_rounded),
  FxEntry('pinch', FxGroup.distort, Icons.compress_rounded),
  FxEntry('spherize', FxGroup.distort, Icons.circle_outlined),
  FxEntry('ripple', FxGroup.distort, Icons.waves_rounded),
  FxEntry('dispersion', FxGroup.stylize, Icons.grain_rounded),
  FxEntry('glitch', FxGroup.glitch, Icons.broken_image_outlined),
  FxEntry('rgbSplit', FxGroup.glitch, Icons.blur_linear_rounded),
  FxEntry('vhsGlitch', FxGroup.glitch, Icons.tv_rounded),
  FxEntry('dataMosh', FxGroup.glitch, Icons.grid_on_rounded),
  FxEntry('emboss', FxGroup.stylize, Icons.texture_rounded),
  FxEntry('vignette', FxGroup.stylize, Icons.vignette_rounded),
  FxEntry('mosaic', FxGroup.pixelate, Icons.grid_view_rounded),
  FxEntry('highPass', FxGroup.other, Icons.filter_b_and_w_rounded),
  FxEntry('maximum', FxGroup.other, Icons.add_circle_outline_rounded),
  FxEntry('minimum', FxGroup.other, Icons.remove_circle_outline_rounded),
  FxEntry('offset', FxGroup.other, Icons.open_with_rounded),
  FxEntry(
    'shadow',
    FxGroup.style,
    Icons.blur_circular_rounded,
    panel: ToolPanel.shadow,
    inner: false,
  ),
  FxEntry(
    'innerShadow',
    FxGroup.style,
    Icons.brightness_3_rounded,
    panel: ToolPanel.shadow,
    inner: true,
  ),
  FxEntry(
    'glow',
    FxGroup.style,
    Icons.flare_rounded,
    panel: ToolPanel.glow,
    inner: false,
  ),
  FxEntry(
    'innerGlow',
    FxGroup.style,
    Icons.wb_iridescent_rounded,
    panel: ToolPanel.glow,
    inner: true,
  ),
  FxEntry('satin', FxGroup.style, Icons.waves_rounded, panel: ToolPanel.satin),
  FxEntry(
    'bevel',
    FxGroup.style,
    Icons.view_in_ar_rounded,
    panel: ToolPanel.bevel,
  ),
  FxEntry(
    'stroke',
    FxGroup.style,
    Icons.border_style_rounded,
    panel: ToolPanel.stroke,
  ),
  FxEntry(
    'colorFill',
    FxGroup.style,
    Icons.format_color_fill_rounded,
    panel: ToolPanel.colorFill,
  ),
  FxEntry(
    'extrude',
    FxGroup.style,
    Icons.layers_rounded,
    panel: ToolPanel.extrude,
  ),
  FxEntry('curves', FxGroup.color, Icons.show_chart_rounded),
  FxEntry('levels', FxGroup.color, Icons.equalizer_rounded),
  FxEntry('brightnessContrast', FxGroup.color, Icons.brightness_6_rounded),
  FxEntry('hueSaturation', FxGroup.color, Icons.palette_rounded),
  FxEntry('exposure', FxGroup.color, Icons.exposure_rounded),
  FxEntry('gradientMap', FxGroup.color, Icons.gradient_rounded),
  FxEntry('posterize', FxGroup.color, Icons.filter_b_and_w_rounded),
  FxEntry('threshold', FxGroup.color, Icons.contrast_rounded),
  FxEntry('adjust', FxGroup.color, Icons.tune_rounded, panel: ToolPanel.adjust),
  FxEntry(
    'filters',
    FxGroup.color,
    Icons.auto_awesome_rounded,
    panel: ToolPanel.filters,
  ),
];

String fxGroupLabel(AppLocalizations l, FxGroup g) => switch (g) {
  FxGroup.blur => l.blur,
  FxGroup.sharpen => l.fxSharpen,
  FxGroup.noise => l.noise,
  FxGroup.distort => l.fxDistort,
  FxGroup.stylize => l.fxStylize,
  FxGroup.glitch => l.fxGlitchGroup,
  FxGroup.pixelate => l.fxPixelate,
  FxGroup.other => l.fxOther,
  FxGroup.style => l.layerStyles,
  FxGroup.color => l.color,
};

/// Display name of an effect type (or catalogue key).
String fxLabel(AppLocalizations l, String key) => switch (key) {
  'gaussianBlur' => l.gaussianBlur,
  'boxBlur' => l.boxBlur,
  'motionBlur' => l.motionBlur,
  'radialBlur' => l.radialBlur,
  'tiltShift' => l.tiltShift,
  'addNoise' => l.addNoise,
  'filmGrain' => l.filmGrain,
  'saltPepper' => l.saltPepper,
  'sharpen' => l.fxSharpen,
  'unsharpMask' => l.fxUnsharpMask,
  'highPass' => l.fxHighPass,
  'emboss' => l.fxEmboss,
  'mosaic' => l.fxMosaic,
  'vignette' => l.fxVignette,
  'dispersion' => l.fxDispersion,
  'glitch' => l.fxGlitch,
  'rgbSplit' => l.fxRgbSplit,
  'vhsGlitch' => l.fxVhsGlitch,
  'dataMosh' => l.fxDataMosh,
  'curves' => l.fxCurves,
  'levels' => l.fxLevels,
  'brightnessContrast' => l.fxBrightnessContrast,
  'hueSaturation' => l.fxHueSaturation,
  'exposure' => l.fxExposure,
  'gradientMap' => l.fxGradientMap,
  'posterize' => l.fxPosterize,
  'threshold' => l.fxThreshold,
  'maximum' => l.fxMaximum,
  'minimum' => l.fxMinimum,
  'offset' => l.fxOffset,
  'twirl' => l.fxTwirl,
  'pinch' => l.fxPinch,
  'spherize' => l.fxSpherize,
  'ripple' => l.fxRipple,
  'shadow' => l.dropShadow,
  'innerShadow' => l.innerShadow,
  'glow' => l.outerGlow,
  'innerGlow' => l.innerGlow,
  'satin' => l.satin,
  'bevel' => l.bevelEmboss,
  'stroke' => l.stroke,
  'colorFill' => l.colorFill,
  'extrude' => l.extrude3d,
  'adjust' => l.adjust,
  'filters' => l.filters,
  'warp' => l.warp,
  _ => effectLabel(l, key),
};

IconData fxIcon(String type) {
  if (type == 'warp') return Icons.gesture_rounded;
  for (final e in fxCatalog) {
    if (e.key == type) return e.icon;
  }
  final cat = EffectRegistry.instance[type]?.category;
  return switch (cat) {
    EffectCategory.adjust => Icons.tune_rounded,
    EffectCategory.filter => Icons.auto_awesome_rounded,
    _ => Icons.auto_fix_high_rounded,
  };
}

/// Where an existing effect of [type] is edited (null: by id, in the
/// pixel-filter panel), and on which tab.
(ToolPanel?, bool) panelForEffect(String type) {
  if (type == 'warp') return (ToolPanel.warp, false);
  for (final e in fxCatalog) {
    if (e.key == type) return (e.panel, e.inner ?? false);
  }
  // Pixel filters are edited by id in the filter panel.
  if (EffectRegistry.instance[type]?.filter != null) return (null, false);
  return switch (EffectRegistry.instance[type]?.category) {
    EffectCategory.adjust => (ToolPanel.adjust, false),
    EffectCategory.filter => (ToolPanel.filters, false),
    _ => (null, false),
  };
}

/// Starting values sized to the layer, so the first look is clear on
/// big photos and small stickers alike (distances in layer pixels).
Map<String, Object> suggestedParams(String type, Layer layer, Size size) {
  final side = math.max(1.0, math.max(size.width, size.height));
  // Filters measure in document pixels (Photoshop's smart filters), so
  // they follow the layer's on-canvas size.
  final t = layer.props.transform;
  final docSide = side * math.max(t.scaleX.abs(), t.scaleY.abs());
  double px(double f, double min, double max) =>
      (side * f).clamp(min, max).roundToDouble();
  double doc(double f, double min, double max) =>
      (docSide * f).clamp(min, max).roundToDouble();
  return switch (type) {
    'gaussianBlur' => {'radius': doc(0.012, 2, 250)},
    'boxBlur' => {'radius': doc(0.012, 2, 500)},
    'motionBlur' => {'distance': doc(0.06, 8, 1000)},
    'tiltShift' => {'blur': doc(0.015, 3, 100)},
    'filmGrain' => {'size': (docSide / 900).clamp(1.0, 8.0)},
    'glitch' => {
      'split': doc(0.006, 2, 200),
      'sliceShift': doc(0.04, 6, 1000),
      'sliceHeight': doc(0.012, 2, 400),
      'blockSize': doc(0.04, 4, 600),
      'scanSpacing': doc(0.003, 2, 40),
    },
    'rgbSplit' => {'split': doc(0.01, 2, 200)},
    'vhsGlitch' => {
      'split': doc(0.004, 2, 200),
      'sliceShift': doc(0.012, 4, 1000),
      'sliceHeight': doc(0.004, 2, 400),
      'scanSpacing': doc(0.0025, 2, 40),
    },
    'dataMosh' => {
      'split': doc(0.005, 2, 200),
      'sliceShift': doc(0.06, 6, 1000),
      'sliceHeight': doc(0.018, 2, 400),
      'blockSize': doc(0.06, 4, 600),
    },
    'dispersion' => {
      'distance': doc(0.3, 20, 3000),
      'size': doc(0.012, 2, 200),
    },
    'saltPepper' => {'size': (docSide / 900).clamp(1.0, 8.0).roundToDouble()},
    'glow' || 'innerGlow' => {'size': px(0.03, 5, 250)},
    'extrude' => {'depth': px(0.08, 10, 500)},
    _ => const {},
  };
}

/// Stronger settings for the thumbnails on the Layer effects page.
Map<String, Object> previewParams(String type, Size size) {
  final side = math.max(1.0, math.max(size.width, size.height));
  return switch (type) {
    'gaussianBlur' => {'radius': side * 0.03},
    'boxBlur' => {'radius': side * 0.03},
    'motionBlur' => {'distance': side * 0.16, 'angle': 20},
    'radialBlur' => {'amount': 30},
    'tiltShift' => {'blur': side * 0.03, 'focus': 0.08},
    'addNoise' => {'amount': 80},
    'filmGrain' => {'amount': 90, 'size': side / 60},
    'saltPepper' => {'density': 16, 'size': side / 60},
    'unsharpMask' => {'amount': 300, 'radius': side * 0.02},
    'sharpen' => {'amount': 400},
    'highPass' => {'radius': side * 0.03},
    'emboss' => {'height': side * 0.03, 'amount': 200},
    'mosaic' => {'cell': side / 10},
    'vignette' => {'amount': -90, 'midpoint': 20},
    'glitch' || 'dataMosh' => {
      'sliceShift': side * 0.08,
      'sliceHeight': side * 0.03,
      'split': side * 0.02,
      'blockSize': side * 0.08,
    },
    'rgbSplit' => {'split': side * 0.03},
    'vhsGlitch' => {
      'split': side * 0.012,
      'sliceShift': side * 0.03,
      'scanSpacing': side * 0.02,
    },
    'dispersion' => {
      'distance': side * 0.35,
      'size': side / 22,
      'start': 25,
      'density': 80,
    },
    'maximum' || 'minimum' => {'radius': side * 0.04},
    'offset' => {'dx': side * 0.3, 'dy': side * 0.2},
    'shadow' => {'dx': side * 0.05, 'dy': side * 0.05, 'blur': side * 0.05},
    'innerShadow' => {'distance': side * 0.05, 'blur': side * 0.06},
    // Photoshop's pale Screen glow vanishes on light thumbnails.
    'glow' => {
      'size': side * 0.1,
      'color': 0xFFFFB300,
      'blend': 0,
      'opacity': 1,
    },
    'innerGlow' => {
      'size': side * 0.12,
      'color': 0xFFFFF59D,
      'blend': 0,
      'opacity': 1,
    },
    'satin' => {'distance': side * 0.1, 'size': side * 0.08},
    'bevel' => {'size': side * 0.05},
    'extrude' => {'depth': side * 0.06},
    _ => const {},
  };
}

/// Controls of a pixel filter's panel.
List<FxControl> filterControls(AppLocalizations l, String type) => [
  ..._filterControls(l, type),
  // Photoshop's filter Blending Options.
  FxBlend(l.blendMode),
  FxSlider('opacity', l.opacity),
];

List<FxControl> _filterControls(AppLocalizations l, String type) {
  String px(double v) => '${v.toStringAsFixed(v < 10 ? 1 : 0)} px';
  String pct(double v) => '${v.round()}%';
  String fxInt(double v) => '${v.round()}';
  String frac(double v) => '${(v * 100).round()}%';
  return switch (type) {
    'gaussianBlur' => [FxSlider('radius', l.radius, format: px)],
    'boxBlur' => [FxSlider('radius', l.radius, format: px)],
    'motionBlur' => [
      FxSlider('angle', l.angle, format: fxDegrees),
      FxSlider('distance', l.distance, format: px),
    ],
    'radialBlur' => [
      FxChoice(
        'method',
        [l.spin, l.zoom],
        icons: const [Icons.rotate_right_rounded, Icons.zoom_out_map_rounded],
      ),
      FxSlider('amount', l.amount, format: (v) => '${v.round()}'),
      FxSlider('cx', l.centerX, format: frac),
      FxSlider('cy', l.centerY, format: frac),
    ],
    'tiltShift' => [
      FxSlider('blur', l.blur, format: px),
      FxSlider('cy', l.position, format: frac),
      FxSlider('angle', l.angle, format: fxDegrees),
      FxSlider('focus', l.focusArea, format: frac),
      FxSlider('transition', l.transition, format: frac),
    ],
    'addNoise' => [
      FxSlider('amount', l.amount, format: pct),
      FxChoice('distribution', [l.uniform, l.gaussian]),
      FxToggle('mono', l.monochromatic),
      FxSeed(l.randomize),
    ],
    'filmGrain' => [
      FxSlider('amount', l.amount, format: pct),
      FxSlider('size', l.size, format: px),
      FxSlider('roughness', l.roughness, format: pct),
      FxSeed(l.randomize),
    ],
    'saltPepper' => [
      FxSlider('density', l.density, format: pct),
      FxSlider('size', l.size, format: px),
      FxSeed(l.randomize),
    ],
    'sharpen' => [FxSlider('amount', l.amount, format: pct)],
    'unsharpMask' => [
      FxSlider('amount', l.amount, format: pct),
      FxSlider('radius', l.radius, format: px),
    ],
    'highPass' => [FxSlider('radius', l.radius, format: px)],
    'emboss' => [
      FxSlider('angle', l.angle, format: fxDegrees),
      FxSlider('height', l.height, format: px),
      FxSlider('amount', l.amount, format: pct),
    ],
    'mosaic' => [FxSlider('cell', l.fxCellSize, format: px)],
    'vignette' => [
      FxSlider('amount', l.amount, format: pct),
      FxSlider('midpoint', l.fxMidpoint, format: pct),
    ],
    'curves' => [FxEffectCustom((c) => CurvesEditor(ctx: c))],
    'levels' => [FxEffectCustom((c) => LevelsEditor(ctx: c))],
    'brightnessContrast' => [
      FxSlider('brightness', l.brightness, format: fxInt),
      FxSlider('contrast', l.contrast, format: fxInt),
      FxToggle('legacy', l.fxUseLegacy),
    ],
    'hueSaturation' => [FxEffectCustom((c) => HueSatEditor(ctx: c))],
    'exposure' => [
      FxSlider('exposure', l.fxExposure, format: (v) => v.toStringAsFixed(2)),
      FxSlider('offset', l.fxOffset, format: (v) => v.toStringAsFixed(4)),
      FxSlider('gamma', l.fxGamma, format: (v) => v.toStringAsFixed(2)),
    ],
    'gradientMap' => [
      FxEffectCustom((c) => GradientMapEditor(ctx: c)),
      FxToggle('reverse', l.reverse),
    ],
    'posterize' => [FxSlider('levels', l.fxLevels, format: fxInt)],
    'threshold' => [FxSlider('level', l.fxThresholdLevel, format: fxInt)],
    'glitch' || 'rgbSplit' || 'vhsGlitch' || 'dataMosh' => [
      FxLabel(l.fxRgbSplit),
      FxSlider('split', l.distance, format: px),
      FxSlider('splitAngle', l.angle, format: fxDegrees),
      FxChoice('splitMode', [l.fxRedCyan, l.fxMagentaGreen, l.fxBlueYellow]),
      FxLabel(l.fxSlices),
      FxSlider('slices', l.fxCount),
      FxSlider('sliceShift', l.fxShift, format: px),
      FxSlider('sliceHeight', l.fxThickness, format: px),
      FxSlider('sliceColor', l.fxRecolor, format: pct),
      FxToggle('vertical', l.fxVerticalSlices),
      FxToggle('wrap', l.fxWrapAround),
      FxLabel(l.fxBlocks),
      FxSlider('blocks', l.fxCount),
      FxSlider('blockSize', l.size, format: px),
      FxLabel(l.fxScanlines),
      FxSlider('scanlines', l.strength, format: pct),
      FxSlider('scanSpacing', l.spacing, format: px),
      FxSlider('noise', l.fxNoise, format: pct),
      FxSeed(l.randomize),
    ],
    'dispersion' => [
      FxLabel(l.direction),
      FxSlider('angle', l.angle, format: fxDegrees),
      FxSlider('distance', l.distance, format: px),
      FxSlider('spread', l.spread, format: fxDegrees),
      FxLabel(l.fxBreakArea),
      FxSlider('start', l.fxStart, format: pct),
      FxSlider('transition', l.transition, format: pct),
      FxSlider('erode', l.fxErode, format: pct),
      FxLabel(l.fxParticles),
      FxChoice(
        'shape',
        [l.fxSquare, l.fxCircle, l.fxShard, l.fxSplatter],
        icons: const [
          Icons.crop_square_rounded,
          Icons.circle_outlined,
          Icons.change_history_rounded,
          Icons.bubble_chart_rounded,
        ],
      ),
      FxSlider('density', l.density, format: pct),
      FxSlider('size', l.size, format: px),
      FxSlider('sizeJitter', l.fxSizeJitter, format: pct),
      FxSlider('stretch', l.fxStretch, format: pct),
      FxSlider('spin', l.spin, format: pct),
      FxSlider('turbulence', l.fxTurbulence, format: pct),
      FxSlider('fade', l.fxFadeOut, format: pct),
      FxSeed(l.randomize),
    ],
    'maximum' || 'minimum' => [FxSlider('radius', l.radius, format: px)],
    'offset' => [
      FxSlider('dx', l.fxHorizontal, format: px),
      FxSlider('dy', l.fxVertical, format: px),
    ],
    'twirl' => [FxSlider('angle', l.angle, format: fxDegrees)],
    'pinch' || 'spherize' => [FxSlider('amount', l.amount, format: pct)],
    'ripple' => [
      FxSlider('amount', l.amount, format: pct),
      FxSlider('size', l.size, format: pct),
    ],
    _ => const [],
  };
}

/// Every effect on [layer] the user can switch or edit, in Photoshop's
/// order for the layers list: filters (smart filters), then styles.
/// An adjustment layer's effects are its adjustment: none are listed.
List<LayerEffect> listedEffects(Layer layer) => [
  if (layer is! AdjustmentLayer)
    for (final e in layer.props.effects)
      if (EffectRegistry.instance[e.type] != null) e,
];
