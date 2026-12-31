import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

/// Preserves Flutter's normal slider semantics, keyboard control and dragging.
/// Observe the pointer rather than compete with Slider in the gesture arena.
class ResettableSlider extends StatefulWidget {
  const ResettableSlider({super.key, required this.value, required this.defaultValue,
    required this.onChanged, this.min = 0, this.max = 1, this.divisions,
    this.label, this.semanticFormatterCallback, this.onChangeStart, this.onChangeEnd,
    this.focusNode});
  final double value, defaultValue, min, max;
  final int? divisions;
  final String? label;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final ValueChanged<double>? onChanged, onChangeStart, onChangeEnd;
  final FocusNode? focusNode;

  @override
  State<ResettableSlider> createState() => _ResettableSliderState();
}

class _ResettableSliderState extends State<ResettableSlider> {
  static const interval = Duration(milliseconds: 300);
  int? pointer;
  Offset? down, lastTap;
  Duration? downTime, lastTime;
  bool moved = false;
  bool resetting = false;
  Timer? endTimer;

  void clearTap() {
    lastTap = null;
    lastTime = null;
  }

  void onDown(PointerDownEvent e) {
    if (widget.onChanged == null || e.buttons != kPrimaryButton || pointer != null) {
      moved = true;
      clearTap();
      return;
    }
    pointer = e.pointer;
    down = e.position;
    downTime = e.timeStamp;
    moved = false;
  }

  void onMove(PointerMoveEvent e) {
    if (pointer == e.pointer && (e.position - down!).distance > 18) {
      moved = true;
      clearTap();
    }
  }

  void onUp(PointerUpEvent e) {
    if (pointer != e.pointer) return;
    pointer = null;
    final tap = !moved && (e.position - down!).distance <= 18 &&
        e.timeStamp - downTime! <= interval;
    if (!tap || widget.onChanged == null) {
      clearTap();
      return;
    }
    if (lastTime != null && e.timeStamp - lastTime! <= interval &&
        (e.position - lastTap!).distance <= 32) {
      clearTap();
      resetting = true;
      endTimer?.cancel();
      // Complete the Slider's own pointer dispatch before applying the default.
      scheduleMicrotask(() {
        resetting = false;
        reset();
      });
    } else {
      lastTap = e.position;
      lastTime = e.timeStamp;
    }
  }

  void onCancel(PointerCancelEvent e) {
    if (pointer == e.pointer) {
      pointer = null;
      clearTap();
    }
  }

  void finish(double value) {
    if (resetting) return;
    endTimer?.cancel();
    // A tap may be the first half of a double tap. Avoid starting expensive
    // rendering/seeking until the second tap had a chance to reset the value.
    if (moved) {
      widget.onChangeEnd?.call(value);
    } else {
      endTimer = Timer(interval, () {
        if (mounted) widget.onChangeEnd?.call(value);
      });
    }
  }

  @override
  void dispose() {
    endTimer?.cancel();
    super.dispose();
  }

  void reset() {
    if (!mounted || widget.onChanged == null) return;
    endTimer?.cancel();
    final value = widget.defaultValue.clamp(widget.min, widget.max).toDouble();
    widget.onChangeStart?.call(widget.value);
    widget.onChanged!(value);
    widget.onChangeEnd?.call(value);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    customSemanticsActions: widget.onChanged == null ? null : {
      const CustomSemanticsAction(label: 'Reset slider to default'): reset,
    },
    child: Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: onDown, onPointerMove: onMove,
    onPointerUp: onUp, onPointerCancel: onCancel,
    // Claim vertical drags starting on an enabled slider before an ancestor
    // Scrollable can move the controls. Horizontal dragging and taps still
    // belong to Flutter's Slider; scrolling elsewhere stays unchanged.
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onVerticalDragUpdate: widget.onChanged == null ? null : (_) {},
      child: SizedBox(
        height: 44,
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 20),
            trackHeight: 3,
          ),
          child: Slider(
      value: widget.value, min: widget.min, max: widget.max, divisions: widget.divisions,
      label: widget.label, semanticFormatterCallback: widget.semanticFormatterCallback,
      focusNode: widget.focusNode, onChangeStart: widget.onChangeStart,
      onChanged: widget.onChanged,
      onChangeEnd: widget.onChangeEnd == null ? null : finish,
        ),
        ),
      ),
    ),
  ));
}
