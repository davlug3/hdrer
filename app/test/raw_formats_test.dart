import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/raw_formats.dart';

void main() {
  test('supports camera originals with case-insensitive extensions', () {
    for (final suffix in ['DNG', 'NEF', 'ARW', 'CR2', 'Cr3', 'raf', 'RW2', 'ORF', 'PEF', 'IIQ', 'NRW', 'SRW', '3FR', 'RAW']) {
      expect(supportedRawName('angle.001.$suffix'), isTrue);
    }
  });

  test('rejects previews, sidecars and extensionless names', () {
    for (final name in ['raw', '.arw', 'arw', 'shot.cr3.jpg', 'shot.raf.xmp']) {
      expect(supportedRawName(name), isFalse);
    }
  });
}
