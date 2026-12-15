part of 'layer.dart';

/// A Smart Object: a layer whose content is a whole embedded document,
/// placed with a transform like an image.
///
/// * The content is never modified by transforming the layer — scaling,
///   rotating, effects and masks are applied on top, so it can be scaled up
///   and down again without loss (non-destructive).
/// * Layers sharing a [contentId] are *instances*: editing the contents of
///   one updates them all (Photoshop's "Duplicate" of a smart object).
///   "New Smart Object via Copy" gives a fresh [contentId] instead.
/// * The content may contain smart objects itself (nesting).
/// * [sourceAssetId] keeps the original file the object was made from (a
///   PNG, JPEG or PSD) so it can be exported again unchanged.
final class SmartObjectLayer extends Layer {
  const SmartObjectLayer(
    super.props, {
    required this.contentId,
    required this.content,
    this.sourceAssetId,
    this.sourceName,
  });

  final String contentId;
  final PixDocument content;
  final String? sourceAssetId;

  /// File name of the source ("logo.png", "card.psb"), for the UI.
  final String? sourceName;

  double get width => content.width;
  double get height => content.height;

  @override
  LayerKind get kind => LayerKind.smart;

  @override
  SmartObjectLayer withProps(LayerProps props) => SmartObjectLayer(
    props,
    contentId: contentId,
    content: content,
    sourceAssetId: sourceAssetId,
    sourceName: sourceName,
  );

  SmartObjectLayer copyWith({
    String? contentId,
    PixDocument? content,
    String? sourceAssetId,
    String? sourceName,
    bool clearSource = false,
  }) => SmartObjectLayer(
    props,
    contentId: contentId ?? this.contentId,
    content: content ?? this.content,
    sourceAssetId: clearSource ? null : (sourceAssetId ?? this.sourceAssetId),
    sourceName: clearSource ? null : (sourceName ?? this.sourceName),
  );

  /// Serialisation context: while a document is written, contents are
  /// collected into its `smartObjects` map and layers only reference them;
  /// while one is read, references are resolved from that map. Outside a
  /// document (a single layer on the clipboard) the content is inlined.
  static Map<String, Json>? _writing;
  static PixDocument? Function(String id)? _reading;

  @override
  Json contentToJson() {
    final w = _writing;
    if (w != null && !w.containsKey(contentId)) {
      w[contentId] = const {}; // placeholder: guards against cycles
      w[contentId] = content.toJson(nested: true);
    }
    return {
      'content': contentId,
      if (w == null) 'doc': content.toJson(),
      'source': ?sourceAssetId,
      'sourceName': ?sourceName,
    };
  }

  static SmartObjectLayer? fromJson(LayerProps props, Json m) {
    final id = readString(m['content']);
    PixDocument? doc;
    if (m['doc'] is Map) doc = PixDocument.fromJson(readMap(m['doc']));
    doc ??= _reading?.call(id);
    if (doc == null) return null;
    return SmartObjectLayer(
      props,
      contentId: id,
      content: doc,
      sourceAssetId: m['source'] is String ? m['source'] as String : null,
      sourceName: m['sourceName'] is String ? m['sourceName'] as String : null,
    );
  }

  /// Runs [write] collecting every smart-object content it serialises.
  static (T, Map<String, Json>) collectContents<T>(T Function() write) {
    final outer = _writing;
    final map = outer ?? <String, Json>{};
    _writing = map;
    try {
      return (write(), map);
    } finally {
      _writing = outer;
    }
  }

  /// Runs [read] with smart-object references resolved from [contents].
  static T withContents<T>(Map<String, Object?> contents, T Function() read) {
    final outer = _reading;
    final cache = <String, PixDocument?>{};
    final busy = <String>{};
    PixDocument? resolve(String id) {
      if (cache.containsKey(id)) return cache[id];
      final raw = contents[id];
      if (raw is! Map || busy.contains(id)) return outer?.call(id);
      busy.add(id);
      final doc = PixDocument.fromJson(readMap(raw));
      busy.remove(id);
      return cache[id] = doc;
    }

    _reading = resolve;
    try {
      return read();
    } finally {
      _reading = outer;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SmartObjectLayer &&
      other.props == props &&
      other.contentId == contentId &&
      (identical(other.content, content) || other.content == content) &&
      other.sourceAssetId == sourceAssetId &&
      other.sourceName == sourceName;

  @override
  int get hashCode =>
      Object.hash(props, contentId, sourceAssetId, sourceName, content.id);
}
