import 'package:flutter/material.dart';
import 'package:nexgen_command/branding.dart';

/// The square brand tile shown on the centre navigation button.
///
/// The artwork ([kBrandButtonAsset]) is a rounded glass tile drawn inside a
/// black square with a soft outer glow. At nav-button size that black margin
/// would read as a dark box on the button's own background, so the image is
/// zoomed to the tile's rim and clipped to the rim's corner radius: only the
/// tile itself is painted.
class BrandButtonTile extends StatelessWidget {
  const BrandButtonTile({
    super.key,
    this.size = 32,
    this.fallbackColor = Colors.white,
  });

  /// Edge length of the painted tile, in logical pixels.
  final double size;

  /// Colour of the fallback glyph if the asset cannot be decoded.
  final Color fallbackColor;

  /// Image width / tile-rim width, measured from the artwork (192 / 162).
  static const double _rimZoom = 1.185;

  /// Rim corner radius as a fraction of the tile's own width.
  static const double _rimRadius = 0.30;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * _rimRadius),
      child: SizedBox(
        width: size,
        height: size,
        child: Transform.scale(
          scale: _rimZoom,
          child: Image.asset(
            kBrandButtonAsset,
            width: size,
            height: size,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            errorBuilder: (_, __, ___) => Icon(
              Icons.auto_awesome_rounded,
              color: fallbackColor,
              size: size,
            ),
          ),
        ),
      ),
    );
  }
}
