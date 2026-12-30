import 'dart:async';

import 'package:flutter/material.dart';

/// El doble toque se confirma antes de saltar, para no activar el gesto
/// si la segunda pulsación acaba siendo un arrastre.
class PlayerGestures extends StatefulWidget {
  const PlayerGestures({
    super.key,
    required this.child,
    required this.onTap,
    required this.onSeek,
    this.onFullscreen,
  });
  final Widget child;
  final VoidCallback onTap;
  final ValueChanged<int>? onSeek;
  final VoidCallback? onFullscreen;

  @override
  State<PlayerGestures> createState() => _PlayerGesturesState();
}

class _PlayerGesturesState extends State<PlayerGestures> {
  Timer? _feedback;
  int _direction = 0;
  int _shown = 0;

  @override
  void dispose() {
    _feedback?.cancel();
    super.dispose();
  }

  void _jump() {
    if (_direction == 0) return;
    widget.onSeek?.call(_direction);
    setState(() => _shown = _direction);
    _feedback?.cancel();
    _feedback = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _shown = 0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onFullscreen == null && widget.onSeek != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: enabled
          ? (details) {
              _direction = details.localPosition.dx < context.size!.width / 2
                  ? -10
                  : 10;
            }
          : null,
      onDoubleTap: widget.onFullscreen ?? (enabled ? _jump : null),
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_shown != 0)
            IgnorePointer(
              child: Align(
                alignment: Alignment(_shown < 0 ? -0.7 : 0.7, 0),
                child: CircleAvatar(
                  radius: 32,
                  backgroundColor: Colors.black87,
                  child: Icon(
                    _shown < 0 ? Icons.replay_10 : Icons.forward_10,
                    size: 34,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
