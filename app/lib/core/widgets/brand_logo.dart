import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../state/granite_lake_controller.dart';

/// The Trade3 logo. Picks the light- or dark-background SVG variant to
/// match the active theme, per Work/T3/design.md section 7.8 — the logo
/// must always render from its source SVG, never recreated as text.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, this.height = 48}) : _asset = 'logo';

  /// The compact T3 mark, without the full wordmark.
  const BrandLogo.mark({super.key, this.height = 48}) : _asset = 'icon';

  final double height;
  final String _asset;

  @override
  Widget build(BuildContext context) {
    final isDark = GraniteLakeController.current?.isDarkMode ?? false;
    return SvgPicture.asset(
      'assets/logos/trade3/trade3_${_asset}_on_${isDark ? 'dark' : 'light'}.svg',
      height: height,
    );
  }
}
