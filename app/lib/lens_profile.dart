List<double> parseLensProfile(String text) {
  final values=text.trim().split(RegExp(r'[,\s]+')).map(double.tryParse).toList();
  if(values.length!=11||values.any((v)=>v==null||!v.isFinite))throw const FormatException('Enter 11 finite lens values.');
  final p=values.cast<double>();
  if(p.take(2).any((v)=>v<1||v>32766||v!=v.truncateToDouble())||p[2]<=0||p[3]<=0||p.skip(6).any((v)=>v.abs()>3))throw const FormatException('Invalid image dimensions, focal lengths or distortion.');
  return p;
}
