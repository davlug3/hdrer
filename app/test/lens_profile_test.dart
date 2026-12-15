import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/lens_profile.dart';
void main(){
  test('valid measured profile',(){expect(parseLensProfile('4000, 3000, 2800, 2800, 2000, 1500, -.12, .025, .002, -.003, 0'),hasLength(11));});
  test('reject invalid size and nonfinite values',(){
    expect(()=>parseLensProfile('4000.5 3000 2800 2800 2000 1500 0 0 0 0 0'),throwsFormatException);
    expect(()=>parseLensProfile('4000 3000 NaN 2800 2000 1500 0 0 0 0 0'),throwsFormatException);
    expect(()=>parseLensProfile('4000 3000 2800 2800 2000 1500 4 0 0 0 0'),throwsFormatException);
  });
}
