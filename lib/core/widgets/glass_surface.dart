import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import 'focus_ring.dart';

/// Cristal oscuro de QvaTube. El desenfoque queda limitado al contorno.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = const BorderRadius.all(Radius.circular(AppRadii.lg)),
    this.blur = true,
    this.accented = false,
  });

  static final _filter = ImageFilter.blur(sigmaX: 14, sigmaY: 14);

  final Widget child;
  final BorderRadius radius;
  final bool blur;
  final bool accented;

  static BoxDecoration finish(BorderRadius radius, {bool accented = false}) {
    return BoxDecoration(
      borderRadius: radius,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: accented
            ? const [Color(0xD0642328), Color(0xD42F0B13), Color(0xB9431019)]
            : const [Color(0xD02A252B), Color(0xD0111014), Color(0xDB22141B)],
        stops: const [0, 0.54, 1],
      ),
      border: Border.all(
        color: accented ? const Color(0xB0FF655E) : const Color(0x4AF6BDC5),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = DecoratedBox(
      decoration: finish(radius, accented: accented),
      child: Material(type: MaterialType.transparency, child: child),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          const BoxShadow(
            color: Color(0x88000000),
            blurRadius: 12,
            offset: Offset(0, 5),
          ),
          BoxShadow(
            color: accented ? const Color(0x54FF253C) : const Color(0x22FF253C),
            blurRadius: 15,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: blur ? BackdropFilter(filter: _filter, child: content) : content,
      ),
    );
  }
}

Duration glassMotion(BuildContext context, int milliseconds) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: milliseconds);

/// Acción circular con etiqueta, foco de teclado/mando y respuesta al pulsar.
class GlassAction extends StatefulWidget {
  const GlassAction({
    super.key,
    required this.label,
    required this.onPressed,
    required this.child,
    this.focusNode,
    this.diameter = 40,
    this.accented = false,
    this.blur = false,
  });

  final String label;
  final VoidCallback onPressed;
  final Widget child;
  final FocusNode? focusNode;
  final double diameter;
  final bool accented;
  final bool blur;

  @override
  State<GlassAction> createState() => _GlassActionState();
}

class _GlassActionState extends State<GlassAction> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppRadii.pill);
    return Tooltip(
      message: widget.label,
      child: FocusRing(
        borderRadius: radius,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            focusNode: widget.focusNode,
            customBorder: const CircleBorder(),
            onTap: widget.onPressed,
            onHighlightChanged: (value) => setState(() => _pressed = value),
            child: SizedBox.square(
              dimension: widget.diameter < 48 ? 48 : widget.diameter,
              child: Center(
                child: AnimatedScale(
                  scale: _pressed ? 0.91 : 1,
                  duration: glassMotion(context, 140),
                  curve: Curves.easeOut,
                  child: SizedBox.square(
                    dimension: widget.diameter,
                    child: GlassSurface(
                      radius: radius,
                      accented: widget.accented || _pressed,
                      blur: widget.blur,
                      child: Center(child: widget.child),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Iluminación ambiental bajo las pantallas de la aplicación.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: AppColors.background,
      gradient: RadialGradient(
        center: Alignment(0.93, -0.98),
        radius: 1.15,
        colors: [Color(0xFF341017), Color(0xFF170D13), AppColors.background],
        stops: [0, 0.4, 1],
      ),
    ),
    child: child,
  );
}
