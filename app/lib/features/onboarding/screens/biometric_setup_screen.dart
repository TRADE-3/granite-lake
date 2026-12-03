import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../app.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../widgets/hud_overlay.dart';

class BiometricSetupScreen extends StatefulWidget {
  const BiometricSetupScreen({super.key});

  @override
  State<BiometricSetupScreen> createState() => _BiometricSetupScreenState();
}

class _BiometricSetupScreenState extends State<BiometricSetupScreen> {
  bool _isBinding = false;
  String? _errorMessage;

  @override
  Widget build(BuildContext context) {
    final controller = GraniteLakeScope.of(context);
    final binding = controller.biometricBinding;

    Future<void> continueSetup() async {
      if (binding != null) {
        context.go(
          controller.mustSaveRecoveryKey
              ? AppRoutes.recoveryKey
              : AppRoutes.pair,
        );
        return;
      }

      setState(() {
        _isBinding = true;
        _errorMessage = null;
      });

      final result = await controller.bindBiometrics();
      if (!context.mounted) {
        return;
      }

      if (!result.isSuccess) {
        setState(() {
          _isBinding = false;
          _errorMessage = result.message;
        });
        return;
      }

      setState(() => _isBinding = false);
      context.go(
        controller.mustSaveRecoveryKey ? AppRoutes.recoveryKey : AppRoutes.pair,
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Stack(
        children: [
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      // Less the vertical padding, so the button stays on screen.
                      minHeight: constraints.maxHeight - 40,
                    ),
                    child: IntrinsicHeight(
                      child: ClipRect(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TopHudOverlay(
                              title: AppConstants.onboardingStepBiometric,
                              trailing: const ShieldBadge(size: 48),
                            ),

                            const SizedBox(height: 18),

                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'SECURITY',
                                    style: AppTextStyles.labelSmall.copyWith(
                                      color: AppColors.textMuted,
                                      letterSpacing: 0.9,
                                    ),
                                  ),
                                ),
                                Text(
                                  binding?.modalitiesLabel ??
                                      'DEVICE BIOMETRICS',
                                  style: AppTextStyles.labelSmall.copyWith(
                                    color: AppColors.textSecondary,
                                    letterSpacing: 0.9,
                                  ),
                                ),
                              ],
                            ),

                            const Spacer(),

                            Center(
                              child: SizedBox(
                                width: 234,
                                height: 162,
                                child: FittedBox(
                                  child: const _ProtectedIdArt(),
                                ),
                              ),
                            ),

                            const SizedBox(height: 22),

                            Text(
                              'Protect Your Secure ID',
                              style: AppTextStyles.displayMedium.copyWith(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                height: 1.15,
                              ),
                            ),

                            const SizedBox(height: 10),

                            Text(
                              binding == null
                                  ? 'Lock your secure ID so only you can use it.'
                                  : 'Biometric protection is on. The app will ask for it whenever it needs to unlock your secure ID.',
                              style: AppTextStyles.bodyMedium.copyWith(
                                color: AppColors.textSecondary,
                                height: 1.6,
                              ),
                            ),

                            const SizedBox(height: 18),

                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: AppColors.border),
                              ),
                              child: const Column(
                                children: [
                                  _Benefit(
                                    icon: Icons.person_outline_rounded,
                                    title: 'Only you can open it',
                                    detail:
                                        'Your fingerprint or face unlocks the ID',
                                  ),
                                  _Benefit(
                                    icon: Icons.smartphone_rounded,
                                    title: 'Stays on this phone',
                                    detail: 'Your biometric data is never sent',
                                  ),
                                  _Benefit(
                                    icon: Icons.timer_outlined,
                                    title: 'Takes a few seconds',
                                    detail:
                                        'Your phone will ask you to confirm',
                                  ),
                                ],
                              ),
                            ),

                            const Spacer(),

                            if (_errorMessage != null) ...[
                              Text(
                                _errorMessage!,
                                style: AppTextStyles.bodySmall.copyWith(
                                  color: AppColors.statusError,
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],

                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: _isBinding ? null : continueSetup,
                                style: ElevatedButton.styleFrom(
                                  iconColor: AppTextStyles.buttonText.color,
                                  foregroundColor: AppColors.textPrimary,
                                ),
                                icon: _isBinding
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : Icon(
                                        binding == null
                                            ? Icons.fingerprint_rounded
                                            : Icons.arrow_forward_rounded,
                                      ),
                                label: Text(
                                  _isBinding
                                      ? 'SETTING UP PROTECTION'
                                      : binding == null
                                      ? 'TURN ON BIOMETRICS'
                                      : 'CONTINUE',
                                  style: AppTextStyles.buttonText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Benefit extends StatelessWidget {
  const _Benefit({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: AppColors.secondary),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTextStyles.labelLarge.copyWith(
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: AppTextStyles.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// An ID card that a shield slides onto, once. Deliberately has no
/// fingerprint, lock or loop, so it doesn't read as something to press.
class _ProtectedIdArt extends StatelessWidget {
  const _ProtectedIdArt();

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        // Shown finished when the phone has animations turned off.
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 1100),
        builder: (context, value, _) {
          final card = const Interval(
            0,
            0.45,
            curve: Curves.easeOut,
          ).transform(value);
          final shield = const Interval(
            0.4,
            1,
            curve: Curves.easeOutCubic,
          ).transform(value);

          return SizedBox(
            width: 156,
            height: 108,
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  top: 8,
                  child: Opacity(opacity: card, child: const _IdCard()),
                ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Opacity(
                    opacity: shield,
                    child: Transform.translate(
                      offset: Offset(18 * (1 - shield), 18 * (1 - shield)),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Icon(
                            Icons.shield_rounded,
                            size: 60,
                            color: AppColors.primary,
                          ),
                          const Icon(
                            Icons.check_rounded,
                            size: 32,
                            color: Colors.white,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _IdCard extends StatelessWidget {
  const _IdCard();

  @override
  Widget build(BuildContext context) {
    Widget line(double width) => Container(
      width: width,
      height: 6,
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.textMuted.withAlpha(110),
        borderRadius: BorderRadius.circular(3),
      ),
    );

    return Container(
      width: 128,
      height: 82,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.borderActive),
      ),
      child: Row(
        children: [
          Icon(
            Icons.account_circle_rounded,
            size: 34,
            color: AppColors.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [line(56), line(38), line(48)],
            ),
          ),
        ],
      ),
    );
  }
}
