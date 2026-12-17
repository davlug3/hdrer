import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/video_plan.dart';

Map<Object?, Object?> profile({String codec='h264'}) => {
  'id':'0:1920:1080:30', 'camera':'0','label':'Main',
  'width':1920,'height':1080,'fps':30,'container':'mp4','codec':codec,
  'bitrate':12000000,'audio':true,'stabilization':false,
};
void main() {
  test('native profile is validated as one combination', () {
    final p = VideoProfile.fromMap(profile());
    expect(p.outputName(),'video.mp4');
    p.validate(codec:'h264',useAudio:true,stabilize:false);
    expect(() => p.validate(codec:'hevc',useAudio:false,stabilize:false),throwsArgumentError);
    expect(() => p.validate(codec:'h264',useAudio:false,stabilize:true),throwsArgumentError);
    expect(p.matchesOpened(VideoProfile.fromMap({...profile(), 'fps':60})),isFalse);
    expect(p.matchesOpened(VideoProfile.fromMap(profile(codec:'hevc'))),isFalse);
    expect(() => VideoProfile.fromMap({...profile(),'width':0}),throwsFormatException);
  });
  test('iOS discovers codecs only after opening exact format', () {
    final native = {...profile()}..remove('codec');
    final before = VideoProfile.fromMap(native);
    final opened = VideoProfile.fromMap({...native,'codecs':['avc1','hvc1']});
    expect(before.matchesOpened(opened),isTrue);
    expect(() => before.validate(codec:'avc1',useAudio:false,stabilize:false),throwsArgumentError);
    opened.validate(codec:'hvc1',useAudio:true,stabilize:false);
  });
  test('completion rejects wrong or empty and unverified originals', () async {
    final dir = await Directory.systemTemp.createTemp('hdrer-video-test');
    try {
      final file = File('${dir.path}/video.mp4');
      await file.writeAsBytes([1,2,3]);
      final other = File('${dir.path}/other.mp4');
      await other.writeAsBytes([1]);
      await expectLater(verifyClipPath(file.path,other.path),throwsStateError);
      await expectLater(verifyClipPath(file.path,file.path),throwsStateError);
      await File('${dir.path}/video.json').writeAsString('{}');
      expect((await verifyClipPath(file.path,file.path)).path,file.path);
      await file.writeAsBytes([]);
      await expectLater(verifyClipPath(file.path,file.path),throwsStateError);
    } finally { await dir.delete(recursive:true); }
  });
}
