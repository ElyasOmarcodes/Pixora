part of 'layer.dart';

/// An adjustment layer (Photoshop's Layer ▸ New Adjustment Layer): no
/// pixels of its own, it changes the colours of everything beneath it in
/// its group — or, clipped, of the layer it is clipped to — through its
/// mask and with its opacity and blend mode.
///
/// The adjustments are its [LayerProps.effects] (Curves, Levels,
/// Hue/Saturation, … — see `Adjust.types`), applied in order, so the
/// same editors work for an adjustment layer and a layer's own filter.
final class AdjustmentLayer extends Layer {
  const AdjustmentLayer(super.props);

  /// The adjustment it was made as (its first effect's type).
  String get adjustment =>
      props.effects.isEmpty ? 'levels' : props.effects.first.type;

  @override
  LayerKind get kind => LayerKind.adjust;

  @override
  AdjustmentLayer withProps(LayerProps props) => AdjustmentLayer(props);

  @override
  Json contentToJson() => const {};

  static AdjustmentLayer fromJson(LayerProps props, Json m) =>
      AdjustmentLayer(props);

  @override
  bool operator ==(Object other) =>
      other is AdjustmentLayer && other.props == props;

  @override
  int get hashCode => props.hashCode;
}
