import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../core/state/granite_lake_controller.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/brand_logo.dart';

class BootScreen extends StatelessWidget {
  const BootScreen({super.key, required this.controller});

  final GraniteLakeController controller;

  @override
  Widget build(BuildContext context) {
    // While loading, look exactly like the native splash (same colour, mark and
    // size) so startup reads as one screen.
    if (controller.initializationError == null) {
      return Scaffold(
        backgroundColor: AppColorsLight.background,
        body: Center(
          child: SvgPicture.asset(
            'assets/logos/trade3/trade3_icon_on_light.svg',
            width: 144,
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const BrandLogo.mark(height: 72),
                const SizedBox(height: 32),
                Text(
                  'COULD NOT START',
                  style: AppTextStyles.displayMedium.copyWith(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  controller.initializationError!,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.bodyMedium.copyWith(
                    color: AppColors.textSecondary,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: controller.initialize,
                  child: Text('TRY AGAIN', style: AppTextStyles.buttonText),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
