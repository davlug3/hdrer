const rawExtensions = {'dng', 'nef', 'arw', 'cr2', 'cr3', 'raf', 'nrw', 'crw', 'sr2', 'srf', 'rw2', 'orf', 'pef', 'ptx', 'srw', 'rwl', 'raw', '3fr', 'fff', 'iiq', 'mos', 'mrw', 'erf', 'kdc', 'dcr', 'mef', 'x3f', 'gpr'};

/// Picker hint only. LibRaw verifies each copied original before processing.
bool supportedRawName(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 && rawExtensions.contains(name.substring(dot + 1).toLowerCase());
}
