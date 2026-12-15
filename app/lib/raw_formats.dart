const rawExtensions = {'dng', 'nef', 'arw', 'cr2', 'cr3', 'raf'};

/// Picker hint only. LibRaw verifies each copied original before processing.
bool supportedRawName(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 && rawExtensions.contains(name.substring(dot + 1).toLowerCase());
}
