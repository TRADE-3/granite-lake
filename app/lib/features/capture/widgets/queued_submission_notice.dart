import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';

/// Shown in place of the "verified" banner while a record is still queued, so
/// the crew knows it was saved but has not been submitted yet.
class QueuedSubmissionNotice extends StatelessWidget {
  const QueuedSubmissionNotice({
    super.key,
    required this.itemLabel,
    required this.hasTrade3Target,
  });

  /// "photo" or "file".
  final String itemLabel;
  final bool hasTrade3Target;

  @override
  Widget build(BuildContext context) {
    final destination = hasTrade3Target ? ' and sent to Trade3' : '';
    return Column(
      children: [
        Container(
          width: 96,
          height: 96,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.statusEncrypt, width: 2),
            color: AppColors.statusEncrypt.withAlpha(20),
          ),
          child: Icon(
            Icons.cloud_upload_outlined,
            color: AppColors.statusEncrypt,
            size: 52,
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Saved, Waiting To Submit',
          style: AppTextStyles.headlineLarge.copyWith(
            fontWeight: FontWeight.w800,
            color: AppColors.statusEncrypt,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        Text(
          'Your $itemLabel is safe on this phone but is not verified yet. '
          'It will be submitted$destination once you have an internet '
          'connection.',
          textAlign: TextAlign.center,
          style: AppTextStyles.bodyMedium.copyWith(
            color: AppColors.textPrimary,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Open the app when you are back online and confirm your fingerprint '
          'if asked. You can check progress in History.',
          textAlign: TextAlign.center,
          style: AppTextStyles.bodySmall.copyWith(
            color: AppColors.textSecondary,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}
