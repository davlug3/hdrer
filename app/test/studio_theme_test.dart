import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/studio_theme.dart';

void main() {
  test('classifies breakpoints across mobile, tablet, and desktop widths', () {
    expect(studioBreakpointForWidth(412), StudioBreakpoint.mobile);
    expect(studioBreakpointForWidth(767), StudioBreakpoint.mobile);
    expect(studioBreakpointForWidth(768), StudioBreakpoint.tablet);
    expect(studioBreakpointForWidth(1023), StudioBreakpoint.tablet);
    expect(studioBreakpointForWidth(1024), StudioBreakpoint.desktop);
    expect(studioBreakpointForWidth(1440), StudioBreakpoint.desktop);
  });

  test('builds dark theme matching nocturnal slate and signal amber palette', () {
    final theme = buildStudioTheme(brightness: Brightness.dark);
    expect(theme.scaffoldBackgroundColor, StudioColors.surfaceBgDeep);
    expect(theme.colorScheme.primary, StudioColors.accentPrimary);
    expect(theme.colorScheme.secondary, StudioColors.accentSecondary);
    expect(theme.textSelectionTheme.cursorColor, StudioColors.accentPrimary);
  });
}
